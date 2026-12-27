import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SwitchPackage: Identifiable, Equatable, Sendable {
  static let formats = ["nsp", "nsz", "xci", "xcz"]
  let url: URL
  let size: Int64
  var id: URL { url }
  var name: String { url.lastPathComponent }
  init(_ input: URL) throws {
    let u = input.standardizedFileURL
    guard u.isFileURL, !u.lastPathComponent.hasPrefix("."),
      Self.formats.contains(u.pathExtension.lowercased()), u.lastPathComponent.utf16.count < 255
    else { throw Failure("请选择 NSP、NSZ、XCI 或 XCZ 文件。") }
    let info = try u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true, let n = info.fileSize, n > 0
    else { throw Failure("不能使用空文件、文件夹或符号链接。") }
    url = u
    size = Int64(n)
  }
}
struct InstallVolume: Identifiable, Equatable, Sendable {
  let id: Int
  let free: Int64
  let capacity: Int64
  var name: String { id == 5 ? "SD 卡" : "机身存储（NAND）" }
  var label: String { id == 5 ? "5: SD Card install" : "6: NAND install" }
}
enum DBIEvent: Equatable, Sendable {
  case target(InstallVolume)
  case start(Int)
  case progress(UInt64, UInt64)
  case sent(Int)
  init?(_ line: String) {
    let p = line.split(separator: " ")
    guard p.count >= 3, p[0] == "PD" else { return nil }
    switch p[1] {
    case "target":
      guard p.count == 5, let id = Int(p[2]), [5, 6].contains(id), let free = Int64(p[3]),
        let capacity = Int64(p[4]), free >= 0, capacity >= free
      else { return nil }
      self = .target(InstallVolume(id: id, free: free, capacity: capacity))
    case "start", "sent":
      guard let index = Int(p[2]), index >= 0 else { return nil }
      self = p[1] == "start" ? .start(index) : .sent(index)
    case "bytes":
      guard p.count == 4, let sent = UInt64(p[2]), let total = UInt64(p[3]), total > 0 else {
        return nil
      }
      self = .progress(min(sent, total), total)
    default: return nil
    }
  }
}

@MainActor @Observable final class SwitchInstall {
  var volumes = [InstallVolume]()
  var choice = 5
  var files = [SwitchPackage]()
  var completed = Set<URL>()
  var current: URL?
  var scanning = false
  var sending = false
  var stopping = false
  var message = ""
  var error = ""
  var fraction = 0.0
  var speed = ""
  private var start = Date()
  #if DEBUG
    var testBridge: URL?
  #endif
  private var process: Process?
  private var batch = [SwitchPackage]()
  var busy: Bool { scanning || sending }
  var volume: InstallVolume? { volumes.first { $0.id == choice } }
  var pending: [SwitchPackage] { files.filter { !completed.contains($0.id) } }
  var size: Int64 { pending.reduce(0) { $0 + $1.size } }
  var canSend: Bool { !busy && volume != nil && !pending.isEmpty }
  func add(_ urls: [URL]) {
    guard !busy else { return }
    var rejected = [String]()
    for url in urls {
      if let item = try? SwitchPackage(url) {
        if !files.contains(where: { $0.id == item.id }) { files.append(item) }
      } else {
        rejected.append(url.lastPathComponent)
      }
    }
    if !rejected.isEmpty { error = "已忽略 \(rejected.count) 个不支持的项目。请选择非空的 NSP、NSZ、XCI 或 XCZ 安装包。" }
  }
  func chooseFiles() {
    let p = NSOpenPanel()
    p.allowedContentTypes = SwitchPackage.formats.compactMap { UTType(filenameExtension: $0) }
    p.canChooseDirectories = false
    p.allowsMultipleSelection = true
    p.prompt = "添加到队列"
    if p.runModal() == .OK { add(p.urls) }
  }
  func scan() {
    guard !busy else { return }
    volumes = []
    scanning = true
    message = "正在读取 DBI 安装目标…"
    error = ""
    launch(["list"])
  }
  func install() {
    guard canSend else { return }
    batch = pending
    var args = ["send", String(choice)]
    do {
      for f in batch {
        guard try SwitchPackage(f.url) == f else { throw Failure("文件大小已改变，请重新添加：\(f.name)") }
        args += [String(f.size), f.url.path]
      }
    } catch {
      self.error = error.localizedDescription
      return
    }
    sending = true
    message = "正在连接 DBI…"
    fraction = 0
    speed = ""
    error = ""
    launch(args)
  }
  func stop() {
    guard sending, let process, process.isRunning else { return }
    stopping = true
    message = "正在停止传输，请保持 USB 连接…"
    process.interrupt()
  }
  private func launch(_ arguments: [String]) {
    let p = Process()
    let output = Pipe()
    p.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DBIBridge")
    #if DEBUG
      if let testBridge { p.executableURL = testBridge }
    #endif
    p.arguments = arguments
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    process = p
    do { try p.run() } catch {
      scanning = false
      sending = false
      process = nil
      self.error = "无法启动 MTP 组件，请使用完整的 PocketDrop.app。"
      message = ""
      return
    }
    Task {
      let code = await Self.read(p, output.fileHandleForReading, self)
      finish(code)
    }
  }
  nonisolated private static func read(
    _ process: Process, _ reader: FileHandle, _ owner: SwitchInstall
  ) async -> Int32 {
    do {
      for try await line in reader.bytes.lines {
        if let event = DBIEvent(line) { await owner.update(event) }
      }
    } catch { if process.isRunning { process.interrupt() } }
    process.waitUntilExit()
    return process.terminationReason == .exit ? process.terminationStatus : -1
  }
  func update(_ event: DBIEvent) {
    switch event {
    case .target(let dest):
      if scanning && !volumes.contains(where: { $0.id == dest.id }) { volumes.append(dest) }
    case .start(let index):
      guard batch.indices.contains(index) else { return }
      current = batch[index].id
      start = Date()
      fraction = 0
      speed = ""
      message = "正在传输第 \(index+1) 个，共 \(batch.count) 个"
    case .progress(let n, let total):
      fraction = Double(n) / Double(total)
      let seconds = Date().timeIntervalSince(start)
      if seconds > 0.3 {
        let rate = Double(n) / seconds
        speed = bytes(Int64(rate)) + "/s · 约 \(Int(Double(total-n)/max(rate,1))) 秒"
      }
      if n == total {
        message = "等待 DBI 响应…"
        speed = ""
      }
    case .sent(let index):
      if batch.indices.contains(index) { completed.insert(batch[index].id) }
    }
  }
  private func finish(_ status: Int32) {
    defer {
      process = nil
      scanning = false
      sending = false
      stopping = false
      current = nil
      batch = []
    }
    if status == 0 {
      if scanning {
        volumes.sort { $0.id < $1.id }
        if !volumes.contains(where: { $0.id == 5 }) { choice = 6 } else { choice = 5 }
        message = volumes.isEmpty ? "设备未提供可写的 DBI 安装目标，请检查 MTP 设置。" : ""
      } else {
        let count = batch.filter { completed.contains($0.id) }.count
        message = "已传给 DBI \(count) 个安装包，请在 Switch 上核对安装结果。"
        if count != batch.count { error = "部分文件未收到传输回执，请核对掌机。" }
      }
      return
    }
    message = ""
    switch status {
    case 10: error = "没有检测到 Switch。请连接 USB 数据线，在 DBI 中打开 Run MTP responder，然后点「重新检测」。"
    case 11: error = "检测到多台 Switch，请只连接需要安装的那一台。"
    case 13: error = "无法打开 MTP 会话。请关闭占用掌机的文件管理器，重新进入 DBI 的 MTP 模式。"
    case 14: error = "所选安装目标已不可用，请重新检测。"
    case 15: error = "文件不可读或大小已改变。请检查 U 盘，重新添加文件。"
    case 19: error = "数据已发送，DBI 未返回文件信息。请先查看掌机安装结果，避免重复安装。"
    case 20: error = "传输已停止，请在 DBI 上检查当前包的状态。"
    default: error = "MTP 通信失败。请查看 DBI 屏幕，确认连接和剩余空间后重新检测。"
    }
    volumes = []
  }
}
