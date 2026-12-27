import AppKit
import SwiftUI

struct Job: Identifiable {
  let id = UUID()
  let request: Request
  let device: Device
  var meter = Meter()
  var result: String?
  var failed = false
}
enum Editor: Identifiable {
  case device(Device)
  case folder
  case rename(Entry)
  var id: String {
    switch self {
    case .device: "device"
    case .folder: "folder"
    case .rename: "rename"
    }
  }
}
@MainActor @Observable final class Store {
  var devices: [Device] {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: "devices") }
  }
  var active: Device?
  private var session: FTP?
  var selected: Device.ID?
  var device: Device? { devices.first { $0.id == selected } ?? devices.first }
  var path = "/"
  var back = [String]()
  var forward = [String]()
  var entries = [Entry]()
  var selectedNames = Set<String>()
  var selection: [Entry] { entries.filter { selectedNames.contains($0.name) } }
  var search = ""
  var error: String?
  var loading = false
  var editor: Editor?
  let switchInstall = SwitchInstall()
  enum Page { case files, jobs, switchInstall }
  var cleaning = false
  var page: Page = .files
  var waiting = [Job]()
  var running: Job?
  var history = [Job]()
  var task: Task<Void, Never>?
  var busy: Bool { loading || running != nil || switchInstall.busy }
  var status = "尚未连接"
  var batchDecision: Conflict?
  init() {
    devices =
      (try? JSONDecoder().decode(
        [Device].self, from: UserDefaults.standard.data(forKey: "devices") ?? Data())) ?? [Device()]
    selected = devices.first?.id
  }
  func edit(_ d: Device, _ password: String) throws {
    guard d.valid else { throw Failure("请检查名称、主机地址、端口和用户名。") }
    try d.store(password)
    if let i = devices.firstIndex(where: { $0.id == d.id }) {
      devices[i] = d
    } else {
      devices.append(d)
    }
    if active?.id == d.id { closeSession() }
    choose(d)
  }
  func forget(_ d: Device) {
    guard !busy, confirm("移除「\(d.name)」？", "只移除本机连接配置和保存的密码。", "移除") else { return }
    do {
      try d.store("")
      if active?.id == d.id { disconnect() }
      devices.removeAll { $0.id == d.id }
      selected = devices.first?.id
    } catch { self.error = error.localizedDescription }
  }
  func choose(_ d: Device) {
    guard !busy else { return }
    if d != active { disconnect() }
    selected = d.id
    page = .files
  }
  func disconnect() {
    guard !busy else { return }
    closeSession()
    active = nil
    entries = []
    path = "/"
    back = []
    forward = []
    selectedNames = []
    search = ""
    status = "尚未连接"
  }
  private func closeSession() {
    let old = session
    session = nil
    if let old { Task { await old.close() } }
  }
  private func acquireSession(for d: Device) async throws -> (ftp: FTP, reused: Bool) {
    if let current = session, current.device == d, await current.isUsable {
      return (current, true)
    }
    closeSession()
    let fresh = try await FTP(d, d.password())
    session = fresh
    return (fresh, false)
  }
  func withSession<T: Sendable>(
    for d: Device, retryOnDisconnect: Bool = true, _ run: @Sendable (FTP) async throws -> T
  ) async throws -> T {
    let (ftp, reused) = try await acquireSession(for: d)
    do {
      return try await run(ftp)
    } catch {
      let usable = await ftp.isUsable
      let denied = await ftp.isLocalNetworkDenied
      if !usable, session === ftp { session = nil }
      if reused, retryOnDisconnect, !usable, !denied, !(error is CancellationError) {
        let fresh = try await FTP(d, d.password())
        session = fresh
        do {
          return try await run(fresh)
        } catch {
          if await !fresh.isUsable, session === fresh { session = nil }
          throw error
        }
      }
      throw error
    }
  }
  func connect(_ d: Device) {
    guard !busy else { return }
    choose(d)
    open("/", on: d)
  }
  func open(_ dest: String, on target: Device? = nil, travel: Int = 0) {
    guard !busy, let d = target ?? active else { return }
    page = .files
    loading = true
    status = active == nil ? "正在连接…" : "正在读取…"
    Task {
      defer { loading = false }
      do {
        let list = try await withSession(for: d) { ftp in try await ftp.list(dest) }
        if path != dest {
          if travel == -1 {
            _ = back.popLast()
            forward.append(path)
          } else {
            back.append(path)
            if travel == 1 { _ = forward.popLast() } else { forward = [] }
          }
        }
        active = d
        path = dest
        entries = list
        search = ""
        selectedNames = []
        status = "已连接"
      } catch {
        status =
          active == nil ? "连接失败" : (error.localizedDescription.contains("550") ? "已连接" : "读取失败")
        self.error = "\(d.address)  \(dest)\n" + error.localizedDescription
      }
    }
  }
  func change(_ run: @escaping @Sendable (FTP, String) async throws -> Void) {
    guard !busy, let d = active else { return }
    loading = true
    Task {
      let currentPath = path
      do {
        try await withSession(for: d, retryOnDisconnect: false) { ftp in
          try await run(ftp, currentPath)
        }
      } catch { self.error = error.localizedDescription }
      loading = false
      open(path)
    }
  }
  func saveName(_ name: String, _ old: String?) {
    guard Entry.valid(name), !name.trimmingCharacters(in: .whitespaces).isEmpty else {
      error = "请输入 SD 卡支持的名称。"
      return
    }
    if name == old { return }
    change { ftp, path in
      let list = try await ftp.list(path)
      guard !list.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
        throw Failure("已有同名项目，请换一个名称。")
      }
      if let old {
        try await ftp.rename(joined(path, old), joined(path, name))
      } else {
        try await ftp.mkdir(joined(path, name))
      }
    }
  }
  func confirm(_ title: String, _ info: String, _ button: String) -> Bool {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = info
    a.addButton(withTitle: "取消")
    a.addButton(withTitle: button).hasDestructiveAction = true
    return a.runModal() == .alertSecondButtonReturn
  }
  func delete(_ items: [Entry]) {
    guard !items.isEmpty, !busy else { return }
    let label = items.count == 1 ? "「\(items[0].name)」" : "这 \(items.count) 个项目"
    guard confirm("永久删除\(label)？", "将从 \(path) 删除所选项目及其所有内容。此操作无法撤销。", "删除") else { return }
    change { ftp, path in
      for item in items { try await ftp.remove(joined(path, item.name), item.directory) }
    }
  }
  func pickUpload() {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = true
    p.allowsMultipleSelection = true
    p.prompt = "上传"
    if p.runModal() == .OK { enqueue(.upload(p.urls, path)) }
  }
  func download(_ items: [Entry]) {
    guard !items.isEmpty else { return }
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.canCreateDirectories = true
    p.prompt = "下载到这里"
    if p.runModal() == .OK, let url = p.url { enqueue(.download(items, path, url)) }
  }
  func enqueue(_ request: Request) {
    guard let d = active, !loading else { return }
    waiting.append(Job(request: request, device: d))
    next()
  }
  func retry(_ job: Job) {
    guard job.device == active else {
      error = "请先连接原设备「\(job.device.name)」。"
      return
    }
    enqueue(job.request)
  }
  func decision(_ path: String) throws -> Conflict {
    if let batchDecision { return batchDecision }
    let alert = NSAlert()
    alert.messageText = "已有同名文件"
    alert.informativeText = path + "\n替换会覆盖目标文件，保留两份会为新文件添加编号。"
    alert.showsSuppressionButton = true
    alert.suppressionButton?.title = "本批次后续冲突也这样处理"
    for s in ["跳过", "保留两份", "替换", "取消传输"] { alert.addButton(withTitle: s) }
    alert.buttons[2].hasDestructiveAction = true
    alert.buttons[3].keyEquivalent = "\u{1b}"
    let index = alert.runModal().rawValue - 1000
    guard (0...2).contains(index) else { throw CancellationError() }
    let decision = [Conflict.skip, .copy, .replace][index]
    if alert.suppressionButton?.state == .on { batchDecision = decision }
    return decision
  }
  func next() {
    guard !busy, !waiting.isEmpty else { return }
    let job = waiting.removeFirst()
    running = job
    batchDecision = nil
    let filter = UserDefaults.standard.object(forKey: "filter") as? Bool ?? true
    let policy = Conflict(rawValue: UserDefaults.standard.string(forKey: "conflict") ?? "") ?? .ask
    task = Task {
      var end = job
      do {
        let password = try job.device.password()
        let meter = try await withSession(for: job.device, retryOnDisconnect: false) { ftp in
          try await Self.perform(ftp, job, password, filter, policy, self)
        }
        end.meter = meter
        end.result =
          "已完成 · \(meter.done-meter.skipped) 个文件"
          + (meter.skipped > 0 ? "，跳过 \(meter.skipped) 个" : "")
      } catch {
        end.meter = running?.meter ?? Meter()
        end.failed = true
        end.result = error is CancellationError ? "已取消" : error.localizedDescription
        if !(error is CancellationError) {
          self.error = job.request.title + "\n" + error.localizedDescription
        }
      }
      history.insert(end, at: 0)
      if history.count > 100 { history.removeLast() }
      running = nil
      task = nil
      if waiting.isEmpty {
        if page == .files {
          open(path)
        } else if let d = active {
          loading = true
          defer { loading = false }
          do {
            let currentPath = path
            entries = try await withSession(for: d) { ftp in try await ftp.list(currentPath) }
            selectedNames = []
          } catch {
            status = "读取失败"
            self.error = error.localizedDescription
          }
        }
      } else {
        next()
      }
    }
  }
  nonisolated static func perform(
    _ ftp: FTP, _ job: Job, _ password: String, _ filter: Bool, _ policy: Conflict, _ store: Store
  ) async throws -> Meter {
    let engine = Transfer(
      ftp: ftp, password: password, filter: filter, policy: policy,
      report: { m in await store.setMeter(m) }, ask: { path in try await store.decision(path) })
    return try await engine.run(job.request)
  }
  func setMeter(_ m: Meter) { running?.meter = m }
}
