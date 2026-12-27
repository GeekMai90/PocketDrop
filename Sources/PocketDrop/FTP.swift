import Foundation
import Network
import Synchronization

private final class Channel: Sendable {
  let connection: NWConnection
  private let ended = Mutex(false)
  private let denied = Mutex(false)
  init(_ host: String, _ port: Int) throws {
    guard let p = UInt16(exactly: port), p > 0, let endpoint = NWEndpoint.Port(rawValue: p) else {
      throw Failure("端口无效")
    }
    let options = NWProtocolTCP.Options()
    options.noDelay = true
    options.connectionTimeout = 9
    connection = NWConnection(
      host: NWEndpoint.Host(host), port: endpoint, using: NWParameters(tls: nil, tcp: options))
    connection.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      if case .waiting = state,
        self.connection.currentPath?.unsatisfiedReason == .localNetworkDenied
      {
        self.denied.withLock { $0 = true }
      }
      if case .ready = state { self.denied.withLock { $0 = false } }
    }
    connection.start(queue: .global(qos: .userInitiated))
  }
  var isEnded: Bool { ended.withLock { $0 } }
  var isDenied: Bool { denied.withLock { $0 } }
  func cancel() {
    ended.withLock { $0 = true }
    connection.cancel()
  }
  deinit { connection.cancel() }
  func timed<T: Sendable>(_ seconds: Int = 25, _ run: @Sendable () async throws -> T) async throws
    -> T
  {
    try Task.checkCancellation()
    let timer = DispatchWorkItem { [connection] in connection.cancel() }
    DispatchQueue.global().asyncAfter(deadline: .now() + Double(seconds), execute: timer)
    defer { timer.cancel() }
    do {
      return try await withTaskCancellationHandler(
        operation: run, onCancel: { self.connection.cancel() })
    } catch {
      try Task.checkCancellation()
      if denied.withLock({ $0 }) {
        throw Failure("请允许 PocketDrop 访问本地网络，然后重新连接。可在“系统设置 → 隐私与安全性 → 本地网络”中开启。")
      }
      throw Failure("连接中断或超时，请确认掌机和 Mac 在同一网络，且 FTPD 正在运行。")
    }
  }
  func read(_ timeout: Int = 25) async throws -> Data {
    if ended.withLock({ $0 }) { return Data() }
    return try await timed(timeout) {
      try await withCheckedThrowingContinuation { c in
        self.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
          data, _, complete, error in
          if complete { self.ended.withLock { $0 = true } }
          if let error { c.resume(throwing: error) } else { c.resume(returning: data ?? Data()) }
        }
      }
    }
  }
  func send(_ data: Data?, final: Bool = false, timeout: Int = 25) async throws {
    try await timed(timeout) {
      try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        self.connection.send(
          content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: true,
          completion: .contentProcessed { err in
            if let err { c.resume(throwing: err) } else { c.resume() }
          })
      }
    }
  }
}

// 控制连接可在多次操作间复用，数据连接始终使用同一设备地址。
actor FTP {
  nonisolated let device: Device
  private let control: Channel
  private var buffer = Data()
  private var broken = false
  var isUsable: Bool { !broken && !control.isEnded }
  var isLocalNetworkDenied: Bool { control.isDenied }
  init(_ d: Device, _ password: String) async throws {
    guard d.valid else { throw Failure("设备地址或端口无效") }
    device = d
    control = try Channel(d.host, d.port)
    do {
      _ = try await reply([220], timeout: 10)
      let user = try await command("USER " + d.user, [230, 331])
      if user.hasPrefix("331") {
        _ = try await command(
          "PASS " + (password.isEmpty && d.user == "anonymous" ? "anonymous@" : password), [230])
      }
      _ = try await command("TYPE I")
    } catch {
      invalidate()
      throw error
    }
  }
  private func invalidate() {
    broken = true
    control.cancel()
  }
  func close() async {
    if isUsable {
      try? await control.send(Data("QUIT\r\n".utf8), timeout: 2)
    }
    invalidate()
  }
  private func line(_ timeout: Int) async throws -> String {
    while true {
      if let i = buffer.firstIndex(of: 10) {
        let s = String(decoding: buffer[..<i], as: UTF8.self).trimmingCharacters(in: .newlines)
        buffer.removeSubrange(...i)
        return s
      }
      let data: Data
      do {
        data = try await control.read(timeout)
      } catch {
        invalidate()
        throw error
      }
      guard !data.isEmpty, buffer.count < 65536 else {
        invalidate()
        throw Failure("设备已断开，请检查 FTPD 并重试。")
      }
      buffer.append(data)
    }
  }
  private func reply(_ codes: [Int], timeout: Int = 25) async throws -> String {
    var s = try await line(timeout)
    guard let code = Int(s.prefix(3)) else {
      invalidate()
      throw Failure("无法识别 FTP 响应")
    }
    if s.dropFirst(3).first == "-" {
      repeat { s = try await line(timeout) } while !s.hasPrefix("\(code) ")
    }
    guard codes.contains(code) else {
      let tip = code == 550 ? "路径不存在或无法访问" : code == 530 ? "用户名或密码不正确" : "FTPD 返回错误"
      throw Failure("\(tip)（\(s)）")
    }
    return s
  }
  @discardableResult private func command(_ cmd: String, _ codes: [Int] = [200, 250, 257])
    async throws -> String
  {
    guard !cmd.contains(where: { $0.isNewline || $0 == "\0" }) else {
      throw Failure("路径或登录信息含无效字符")
    }
    do {
      try await control.send(Data((cmd + "\r\n").utf8))
    } catch {
      invalidate()
      throw error
    }
    return try await reply(codes)
  }
  private func channel(_ cmd: String) async throws -> Channel {
    let response = try await command("PASV", [227])
    guard let l = response.lastIndex(of: "("), let r = response.lastIndex(of: ")"), l < r else {
      invalidate()
      throw Failure("被动模式响应无效")
    }
    let fields = response[response.index(after: l)..<r].split(separator: ",").compactMap {
      UInt8($0.trimmingCharacters(in: .whitespaces))
    }
    guard fields.count == 6 else {
      invalidate()
      throw Failure("被动模式端口无效")
    }
    let data = try Channel(device.host, Int(fields[4]) * 256 + Int(fields[5]))
    do {
      try await command(cmd, [125, 150])
    } catch {
      data.cancel()
      throw error
    }
    return data
  }
  func list(_ path: String) async throws -> [Entry] {
    let data = try await channel("MLSD " + path)
    var all = Data()
    do {
      while true {
        let part = try await data.read()
        if part.isEmpty { break }
        all.append(part)
        guard all.count < 32_000_000 else { throw Failure("目录过大，请分批整理。") }
      }
      _ = try await reply([226, 250])
    } catch {
      data.cancel()
      invalidate()
      throw error
    }
    guard let text = String(data: all, encoding: .utf8) else { throw Failure("目录包含无法识别的文件名") }
    return text.split(whereSeparator: { $0.isNewline }).compactMap { Entry.parse(String($0)) }
      .sorted {
        if $0.directory != $1.directory { return $0.directory }
        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
  }
  // FTPD 在规范化路径前就检查上级目录，末尾的 / 会导致新建目录返回 553。
  func mkdir(_ path: String) async throws {
    try await command("MKD " + Self.normalized(path))
  }
  nonisolated static func normalized(_ path: String) -> String {
    "/" + path.split(separator: "/").joined(separator: "/")
  }
  func rename(_ src: String, _ dst: String) async throws {
    try await command("RNFR " + Self.normalized(src), [350])
    try await command("RNTO " + Self.normalized(dst))
  }
  func remove(_ path: String, _ directory: Bool) async throws {
    guard Self.normalized(path) != "/" else { throw Failure("不能删除根目录") }
    if directory {
      for child in try await list(path) {
        try await remove(joined(path, child.name), child.directory)
      }
    }
    try await removeSingle(path, directory)
  }
  func removeSingle(_ path: String, _ directory: Bool) async throws {
    guard path != "/", Self.normalized(path) == path,
      path.split(separator: "/").allSatisfy({ Entry.safe(String($0)) })
    else { throw Failure("无法删除无效路径") }
    try await command((directory ? "RMD " : "DELE ") + path)
  }
  func size(_ path: String) async throws -> Int64 {
    let s = try await command("SIZE " + path, [213])
    guard let size = Int64(s.dropFirst(4)) else { throw Failure("无法获取远端文件大小") }
    return size
  }
  func put(_ url: URL, _ path: String, _ progress: @Sendable (Int64) async -> Void) async throws {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try await channel("STOR " + path)
    var total: Int64 = 0
    do {
      while let part = try handle.read(upToCount: 65536), !part.isEmpty {
        try await data.send(part)
        total += Int64(part.count)
        await progress(total)
      }
      try await data.send(nil, final: true)
      _ = try await reply([226, 250])
    } catch {
      data.cancel()
      invalidate()
      throw error
    }
    guard try await size(path) == total else { throw Failure("写入后文件大小不符") }
  }
  func get(
    _ path: String, _ url: URL, _ expected: Int64, _ progress: @Sendable (Int64) async -> Void
  ) async throws {
    try Data().write(to: url, options: .withoutOverwriting)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let data = try await channel("RETR " + path)
    var total: Int64 = 0
    do {
      while true {
        let chunk = try await data.read()
        if chunk.isEmpty { break }
        try handle.write(contentsOf: chunk)
        total += Int64(chunk.count)
        await progress(total)
      }
      _ = try await reply([226, 250])
    } catch {
      data.cancel()
      invalidate()
      throw error
    }
    guard expected < 0 || total == expected else { throw Failure("下载大小不符") }
  }
}
