import SwiftUI

struct CleanupItem: Identifiable, Sendable, Equatable {
  let path: String
  let entry: Entry
  var contents: [String: Entry] = [:]
  var id: String { path }
  var size: Int64 {
    entry.directory
      ? contents.values.filter { !$0.directory }.reduce(0) { $0 + max($1.size, 0) }
      : max(0, entry.size)
  }
}
enum Cleaner {
  static let caches: Set<String> = ["/.Spotlight-V100", "/.fseventsd"]
  static func metadata(_ entry: Entry) -> Bool {
    guard !entry.directory, Entry.safe(entry.name) else { return false }
    let n = entry.name.lowercased()
    return n == ".ds_store" || (n.hasPrefix("._") && n.count > 2)
  }
  static func allowed(_ path: String) -> Bool {
    path.hasPrefix("/") && FTP.normalized(path) == path
      && path.split(separator: "/").allSatisfy { part in
        let name = String(part)
        return Entry.safe(name) && !name.hasPrefix(".") && name.lowercased() != "nintendo 3ds"
      }
  }
  private static func snapshot(
    _ ftp: FTP, _ root: String, _ progress: @Sendable (String) async -> Void
  ) async throws -> [String: Entry] {
    var result = [String: Entry]()
    var pending = [root]
    while let dir = pending.popLast() {
      try Task.checkCancellation()
      await progress(dir)
      for child in try await ftp.list(dir) {
        let path = joined(dir, child.name)
        result[path] = child
        if child.directory { pending.append(path) }
      }
    }
    return result
  }
  static func scan(
    _ ftp: FTP, root: String, deep: Bool, caches include: Bool,
    progress: @Sendable (String) async -> Void
  ) async throws -> [CleanupItem] {
    guard allowed(root) else { throw Failure("此目录受保护，请选择其他范围。") }
    var results = [CleanupItem]()
    var pending = [root]
    while let dir = pending.popLast() {
      try Task.checkCancellation()
      await progress(dir)
      for item in try await ftp.list(dir) {
        let path = joined(dir, item.name)
        if metadata(item) {
          results.append(CleanupItem(path: path, entry: item))
        } else if item.directory {
          if include && caches.contains(path) {
            let children = try await snapshot(ftp, path, progress)
            results.append(CleanupItem(path: path, entry: item, contents: children))
          } else if deep && allowed(path) {
            pending.append(path)
          }
        }
      }
    }
    return results.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
  }
  // 复查预览记录，缓存也只按快照逐项移除，不调用普通文件管理器的递归删除。
  static func clean(_ ftp: FTP, items: [CleanupItem], progress: @Sendable (String) async -> Void)
    async throws -> Int
  {
    var done = 0
    for folder in Set(items.map { parent($0.path) }).sorted() {
      guard allowed(folder) else { throw Failure("受保护路径") }
      let current = try await ftp.list(folder)
      for item in items where parent(item.path) == folder {
        try Task.checkCancellation()
        let path = item.path
        guard joined(folder, item.entry.name) == path, current.contains(item.entry) else {
          throw Failure("项目已变动，请重新扫描：\(path)")
        }
        if item.entry.directory {
          guard caches.contains(path), try await snapshot(ftp, path, progress) == item.contents
          else { throw Failure("缓存已变动，请重新扫描：\(path)") }
          for key in item.contents.keys.sorted(by: { $0.count > $1.count }) {
            await progress(key)
            try await ftp.removeSingle(key, item.contents[key]?.directory == true)
          }
        } else if !metadata(item.entry) {
          throw Failure("不允许清理此文件")
        }
        await progress(path)
        try await ftp.removeSingle(path, item.entry.directory)
        done += 1
      }
    }
    return done
  }
}

struct CleanupSheet: View {
  @Bindable var store: Store
  let device: Device
  @Environment(\.dismiss) var dismiss
  @State private var scope = 0
  @State private var scanCaches = false
  @State private var items = [CleanupItem]()
  @State private var checked = Set<String>()
  @State private var task: Task<Void, Never>?
  @State private var message = ""
  @State private var progress = ""
  @State private var deleting = false
  @State private var confirmed = false
  @State private var changed = false
  @State private var scanned = false
  @State private var problem = false
  private var selected: [CleanupItem] { items.filter { checked.contains($0.id) } }
  private var total: Int64 { selected.reduce(0) { $0 + $1.size } }
  private var root: String { scope == 1 ? store.path : "/" }
  private var sizeText: String { total == 0 ? "0 字节" : bytes(total) }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Badge(symbol: "sparkles", color: .teal)
        VStack(alignment: .leading, spacing: 3) {
          Text("清理 Mac 隐藏文件").font(.title3.bold())
          Text(device.name + " · " + device.address).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
      }.padding(20)
      Form {
        Section {
          Picker("扫描范围", selection: $scope) {
            Text("SD 卡根目录").tag(0)
            if store.path != "/" && Cleaner.allowed(store.path) { Text("当前目录及子目录").tag(1) }
            Text("整张 SD 卡").tag(2)
          }
          if scope != 1 { Toggle("同时检查 Spotlight 索引与文件系统日志", isOn: $scanCaches) }
        } footer: {
          Text(
            scope == 0
              ? "只检查根目录中的 .DS_Store 和 ._ 附加文件。可选的缓存目录需单独勾选。"
              : "从 \(root) 逐层查找 .DS_Store 和 ._ 附加文件。跳过 Nintendo 3DS 和隐藏目录，目录较多时可能需要几分钟。")
        }
        .disabled(task != nil)
        if task != nil {
          Section {
            HStack {
              ProgressView().controlSize(.small)
              Text(deleting ? "正在清理…" : "正在扫描…")
              Spacer()
              if !deleting { Button("停止扫描") { task?.cancel() } }
            }
            Text(progress).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(
              .secondary)
          }
        } else if !message.isEmpty {
          Section {
            Label(message, systemImage: problem ? "exclamationmark.triangle" : "checkmark.circle")
              .foregroundStyle(problem ? Color.orange : Color.primary).textSelection(.enabled)
          }
        }
        if !items.isEmpty {
          Section {
            ForEach(items) { item in
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Toggle(
                    isOn: Binding(
                      get: { checked.contains(item.id) },
                      set: { on in
                        if on { checked.insert(item.id) } else { checked.remove(item.id) }
                      })
                  ) {
                    Text(item.path).lineLimit(2).truncationMode(.middle).help(item.path)
                  }.toggleStyle(.checkbox)
                  Spacer()
                  Text(bytes(item.size)).foregroundStyle(.secondary).monospacedDigit()
                }
                if item.entry.directory {
                  DisclosureGroup("缓存目录，含 \(item.contents.count) 个子项") {
                    ForEach(item.contents.keys.sorted(), id: \.self) { key in
                      Text(key).font(.caption).textSelection(.enabled)
                    }
                  }.font(.callout).foregroundStyle(.secondary).padding(.leading, 19)
                }
              }
            }
          } header: {
            HStack {
              Text("找到 \(items.count) 项")
              Spacer()
              Button("仅选附加文件") { checked = Set(items.filter { !$0.entry.directory }.map(\.id)) }
                .buttonStyle(.link)
              Button("取消全选") { checked = [] }.buttonStyle(.link)
            }
          } footer: {
            Text("所选项目将永久删除。缓存可能在下次将卡插入 Mac 时重新生成。")
          }
          .disabled(task != nil)
        }
      }.formStyle(.grouped)
      HStack {
        Text(items.isEmpty ? "扫描不会修改 SD 卡" : "已选 \(selected.count) 项 · \(sizeText)").font(.callout)
          .foregroundStyle(.secondary)
        Spacer()
        Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(scanned ? "重新扫描" : "开始扫描") { run(false) }.buttonStyle(.glass)
        if !items.isEmpty {
          Button("清理所选…", role: .destructive) { confirmed = true }.disabled(checked.isEmpty)
        }
      }.padding(16).disabled(task != nil)
    }.frame(width: 620, height: 560)
      .interactiveDismissDisabled(task != nil)
      .onChange(of: scope) { reset() }
      .onChange(of: scanCaches) { reset() }
      .alert("从「\(device.name)」永久删除 \(selected.count) 项？", isPresented: $confirmed) {
        Button("取消", role: .cancel) {}
        Button("永久删除", role: .destructive) { run(true) }
      } message: {
        Text(
          "共 \(sizeText)。" + (selected.contains { $0.entry.directory } ? "包含所选缓存目录及其全部子项。" : "")
            + "不会移入废纸篓，无法撤销。")
      }
      .onDisappear { if changed && !store.busy { store.open(store.path) } }
  }
  private func reset() {
    items = []
    checked = []
    message = ""
    scanned = false
    problem = false
  }
  private func run(_ delete: Bool) {
    guard task == nil, !store.busy else { return }
    let chosen = selected
    reset()
    deleting = delete
    store.loading = true
    progress = root
    task = Task { @MainActor in
      defer {
        task = nil
        store.loading = false
      }
      do {
        let update: @Sendable (String) async -> Void = { path in
          await MainActor.run { self.progress = path }
        }
        if delete {
          changed = true
          let count = try await store.withSession(for: device, retryOnDisconnect: false) { ftp in
            try await Cleaner.clean(ftp, items: chosen, progress: update)
          }
          message = "已清理 \(count) 项。"
        } else {
          let scanRoot = root
          let deep = scope != 0
          let includeCaches = scope != 1 && scanCaches
          items = try await store.withSession(for: device) { ftp in
            try await Cleaner.scan(
              ftp, root: scanRoot, deep: deep, caches: includeCaches, progress: update)
          }
          checked = Set(items.filter { !$0.entry.directory }.map(\.id))
          if items.isEmpty { message = "这个范围内没有可清理的项目。" }
        }
        scanned = true
      } catch {
        problem = true
        message =
          Task.isCancelled
          ? "已停止扫描，未删除任何文件。"
          : (delete ? "清理中断，部分项目可能已删除。请重新扫描。" : "扫描未完成。") + error.localizedDescription
      }
    }
  }
}
