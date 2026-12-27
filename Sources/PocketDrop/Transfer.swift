import Foundation

enum Conflict: String, CaseIterable, Sendable {
  case ask = "每次询问"
  case skip = "跳过"
  case copy = "保留两份"
  case replace = "替换"
}
enum Request: Sendable {
  case upload([URL], String)
  case download([Entry], String, URL)
  var up: Bool {
    if case .upload = self { return true }
    return false
  }
  var title: String {
    let names: [String]
    switch self {
    case .upload(let urls, _): names = urls.map(\.lastPathComponent)
    case .download(let entries, _, _): names = entries.map(\.name)
    }
    return (names.first ?? "") + (names.count > 1 ? " 等 \(names.count) 项" : "")
  }
}
struct Meter: Sendable {
  var current = "正在准备…"
  var done = 0, count = 0, skipped = 0
  var amount: Int64 = 0, total: Int64 = 0, skippedBytes: Int64 = 0
  var start = Date()
  var speed: Double { Double(amount) / max(0.1, Date().timeIntervalSince(start)) }
  var fraction: Double {
    min(
      1,
      total > 0
        ? Double(amount + skippedBytes) / Double(total) : Double(done) / Double(max(1, count)))
  }
  var stats: String {
    let seconds = Int(Double(max(0, total - amount - skippedBytes)) / max(1, speed))
    return "\(done)/\(count) 项   ·   \(bytes(amount))   ·   \(bytes(Int64(speed)))/s   ·   "
      + (speed < 1 ? "估算中" : seconds > 60 ? "约 \(seconds/60) 分 \(seconds%60) 秒" : "约 \(seconds) 秒")
  }
}
private struct Node {
  let name: String
  let size: Int64
  let children: [Node]?
}
actor Transfer {
  let ftp: FTP
  let password: String
  let filter: Bool
  var policy: Conflict
  let report: @Sendable (Meter) async -> Void
  let ask: @Sendable (String) async throws -> Conflict
  var meter = Meter()
  private let fm = FileManager.default
  private var last = Date.distantPast
  init(
    ftp: FTP, password: String, filter: Bool, policy: Conflict,
    report: @escaping @Sendable (Meter) async -> Void,
    ask: @escaping @Sendable (String) async throws -> Conflict
  ) {
    self.ftp = ftp
    self.password = password
    self.filter = filter
    self.policy = policy
    self.report = report
    self.ask = ask
  }
  private func scan(_ url: URL) throws -> Node? {
    try Task.checkCancellation()
    let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
    if filter && Entry.junk(name) { return nil }
    guard Entry.valid(name) else { throw Failure("SD 卡不支持此名称：\(name)") }
    let info = try url.resourceValues(forKeys: [
      .isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey,
    ])
    if info.isSymbolicLink == true { return nil }
    if info.isDirectory == true {
      return Node(
        name: name, size: 0,
        children: try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).sorted {
          $0.path < $1.path
        }.compactMap(scan))
    }
    guard info.isRegularFile == true, let size = info.fileSize else {
      throw Failure("无法上传 \(name)")
    }
    guard size < 4_294_967_296 else { throw Failure("单文件超出 FAT32 限制：\(name)") }
    meter.total += Int64(size)
    meter.count += 1
    return Node(name: name, size: Int64(size), children: nil)
  }
  private func scan(_ entry: Entry, _ folder: String) async throws -> Node {
    try Task.checkCancellation()
    guard Entry.safe(entry.name) else { throw Failure("无效名称") }
    if entry.directory {
      let path = joined(folder, entry.name)
      var children = [Node]()
      for item in try await ftp.list(path) { children.append(try await scan(item, path)) }
      return Node(name: entry.name, size: 0, children: children)
    }
    meter.count += 1
    meter.total += max(0, entry.size)
    return Node(name: entry.name, size: entry.size, children: nil)
  }
  func run(_ request: Request) async throws -> Meter {
    switch request {
    case .upload(let urls, let folder):
      var roots = [(URL, Node)]()
      for url in urls { if let node = try scan(url) { roots.append((url, node)) } }
      guard !roots.isEmpty else { throw Failure("所选项目均为系统附加文件或符号链接，已忽略。") }
      meter.start = Date()
      try await upload(roots, folder)
    case .download(let entries, let folder, let target):
      var nodes = [Node]()
      for entry in entries { nodes.append(try await scan(entry, folder)) }
      meter.start = Date()
      try await download(nodes, folder, target)
    }
    return meter
  }
  private func update(_ offset: Int64) async {
    if Date().timeIntervalSince(last) < 0.12 { return }
    last = Date()
    var value = meter
    value.amount += offset
    await report(value)
  }
  private func finish(_ node: Node, _ skip: Bool = false) async {
    meter.done += 1
    if skip {
      meter.skipped += 1
      meter.skippedBytes += max(0, node.size)
    } else {
      meter.amount += max(0, node.size)
    }
    await report(meter)
  }
  private func choice(_ path: String) async throws -> Conflict {
    if policy != .ask { return policy }
    return try await ask(path)
  }
  nonisolated static func alternate(_ name: String, _ exists: (String) -> Bool) -> String {
    let ext = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    var i = 2
    while true {
      let next = "\(base) \(i)" + (ext.isEmpty ? "" : "." + ext)
      if !exists(next) { return next }
      i += 1
    }
  }
  private func upload(_ nodes: [(URL, Node)], _ folder: String) async throws {
    var existing = [String: Entry]()
    for e in try await ftp.list(folder) { existing[e.name.lowercased()] = e }
    for (url, node) in nodes {
      try Task.checkCancellation()
      var name = node.name
      let old = existing[name.lowercased()]
      if let children = node.children {
        if let old, !old.directory { throw Failure("文件与文件夹同名：\(name)") }
        let path = joined(folder, old?.name ?? name)
        if old == nil { try await ftp.mkdir(path) }
        existing[name.lowercased()] = Entry(name: name, directory: true, size: 0)
        try await upload(children.map { (url.appendingPathComponent($0.name), $0) }, path)
        continue
      }
      var replace = false
      if let old {
        guard !old.directory else { throw Failure("文件夹与文件同名：\(name)") }
        switch try await choice(joined(folder, name)) {
        case .skip:
          await finish(node, true)
          continue
        case .copy: name = Self.alternate(name) { existing[$0.lowercased()] != nil }
        case .replace:
          name = old.name
          replace = true
        case .ask: throw CancellationError()
        }
      }
      meter.current = name
      await report(meter)
      let dest = joined(folder, name)
      try await publish(url, dest, replace, node.size)
      existing[name.lowercased()] = Entry(name: name, directory: false, size: node.size)
      await finish(node)
    }
  }
  // 先传入独立临时文件，再替换旧文件。失败时保留原件，禁止直接 STOR 覆盖。
  private func publish(_ url: URL, _ dest: String, _ replace: Bool, _ size: Int64) async throws {
    let token = UUID().uuidString
    let temp = joined(parent(dest), "PD-\(token).part")
    let backup = joined(parent(dest), "PD-\(token).bak")
    var moved = false
    do {
      try await ftp.put(url, temp) { await self.update($0) }
      let actual = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
      guard actual == Int(size) else { throw Failure("传输期间文件大小发生变化") }
      if replace {
        try await ftp.rename(dest, backup)
        moved = true
      }
      try await ftp.rename(temp, dest)
      if moved { try await ftp.remove(backup, false) }
    } catch {
      let device = ftp.device
      let pass = password
      let restore = moved
      let warning = await Task.detached { () -> String? in
        do {
          let recovery = try await FTP(device, pass)
          let list = try await recovery.list(parent(dest))
          let names = Set(list.map { joined(parent(dest), $0.name) })
          if restore && names.contains(backup) {
            if names.contains(dest) { return "请核对原件备份 \(backup)" }
            try await recovery.rename(backup, dest)
          }
          if names.contains(temp) { try await recovery.remove(temp, false) }
          return nil
        } catch { return "重新连接后请检查 \(parent(dest)) 下的 PD-\(token) 临时文件或备份。" }
      }.value
      if let warning { throw Failure("\(error.localizedDescription) \(warning)") }
      throw error
    }
  }
  private func download(_ nodes: [Node], _ folder: String, _ target: URL) async throws {
    for node in nodes {
      try Task.checkCancellation()
      let path = joined(folder, node.name)
      var url = target.appendingPathComponent(node.name)
      let exists = fm.fileExists(atPath: url.path)
      let attr = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      if attr?.isSymbolicLink == true { throw Failure("目标是符号链接：\(url.path)") }
      if let children = node.children {
        if !exists {
          try fm.createDirectory(at: url, withIntermediateDirectories: false)
        } else if attr?.isDirectory != true {
          throw Failure("同名文件阻止创建目录：\(url.path)")
        }
        try await download(children, path, url)
        continue
      }
      var replace = false
      if exists {
        guard attr?.isDirectory == false else { throw Failure("目标是同名文件夹：\(url.path)") }
        switch try await choice(url.path) {
        case .skip:
          await finish(node, true)
          continue
        case .copy:
          url = target.appendingPathComponent(
            Self.alternate(node.name) {
              fm.fileExists(atPath: target.appendingPathComponent($0).path)
            })
        case .replace: replace = true
        case .ask: throw CancellationError()
        }
      }
      meter.current = node.name
      await report(meter)
      let temp = target.appendingPathComponent(".PD-\(UUID()).part")
      defer { try? fm.removeItem(at: temp) }
      try await ftp.get(path, temp, node.size) { await self.update($0) }
      if replace {
        _ = try fm.replaceItemAt(url, withItemAt: temp)
      } else {
        try fm.moveItem(at: temp, to: url)
      }
      await finish(node)
    }
  }
}
