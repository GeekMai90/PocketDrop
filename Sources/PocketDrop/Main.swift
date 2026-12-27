import SwiftUI
import UniformTypeIdentifiers

@main struct PocketDropApp: App {
  @State private var store = Store()
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
  var body: some Scene {
    Window("PocketDrop", id: "main") {
      Browser(store: store).frame(minWidth: 800, minHeight: 530).onAppear { delegate.store = store }
    }.defaultSize(width: 980, height: 660).windowResizability(.contentMinSize)
      .commands {
        CommandGroup(after: .newItem) {
          Button("添加设备…") { store.editor = .device(Device(name: "", host: "")) }.keyboardShortcut(
            "n"
          ).disabled(store.busy)
          Button("新建文件夹…") { store.editor = .folder }.keyboardShortcut(
            "n", modifiers: [.command, .shift]
          ).disabled(store.busy || store.active == nil || store.page != .files)
        }
        CommandMenu("传输") {
          Button("Switch 游戏安装") { store.page = .switchInstall }.keyboardShortcut(
            "i", modifiers: [.command, .shift]
          ).disabled(store.busy || store.page == .switchInstall)
          Divider()
          Button("清理 Mac 隐藏文件…") { store.cleaning = true }.disabled(
            store.active == nil || store.busy || store.cleaning || store.page == .switchInstall)
          Button("上传…") { store.pickUpload() }.keyboardShortcut("u").disabled(
            store.active == nil || store.loading || store.page != .files)
          Button("下载…") { store.download(store.selection) }.keyboardShortcut("d").disabled(
            store.selection.isEmpty || store.loading || store.page != .files)
          Button("显示传输队列") { store.page = .jobs }.keyboardShortcut("j").disabled(
            store.switchInstall.busy)
        }
      }
    Settings { Preferences(store: store) }
  }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var store: Store?
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let store, store.busy else { return .terminateNow }
    if store.switchInstall.busy {
      let alert = NSAlert()
      alert.messageText = "正在与 Switch 通信"
      alert.informativeText = "请等检测完成，或先停止传输再退出。"
      alert.runModal()
      return .terminateCancel
    }
    let alert = NSAlert()
    alert.messageText = "正在处理文件"
    alert.informativeText = "请等操作完成，或先在传输队列中取消任务再退出。"
    alert.runModal()
    return .terminateCancel
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct Badge: View {
  let symbol: String
  let color: Color
  var body: some View {
    Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
      .frame(width: 25, height: 25).background(color, in: .rect(cornerRadius: 7))
  }
}
struct DeviceIcon: View {
  let name: String
  let fallback: String
  let color: Color
  private var image: NSImage? {
    let url =
      Bundle.main.url(forResource: name, withExtension: "png")
      ?? Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Resources")
    return url.flatMap(NSImage.init(contentsOf:))
  }
  var body: some View {
    if let image {
      Image(nsImage: image)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        .frame(width: 25, height: 25)
    } else {
      Badge(symbol: fallback, color: color)
    }
  }
}
private enum Destination: Hashable {
  case device(UUID)
  case place(String)
  case jobs, switchInstall
}
struct Browser: View {
  @Bindable var store: Store
  @State private var drop = false
  @State private var query = ""
  @State private var sort = [KeyPathComparator(\Entry.name, comparator: .localizedStandard)]
  private let places = [
    ("/", "SD 卡", "sdcard.fill", Color.gray), ("/3DS", "自制应用", "square.grid.2x2.fill", Color.blue),
    ("/cias", "CIA 安装包", "shippingbox.fill", Color.orange),
    ("/roms", "ROM 游戏", "gamecontroller.fill", Color.indigo),
    ("/3DS/Checkpoint/saves", "存档备份", "archivebox.fill", Color.green),
  ]
  private var choice: Binding<Destination?> {
    Binding(
      get: {
        if store.page == .switchInstall { return .switchInstall }
        if store.page == .jobs { return .jobs }
        if store.active != nil && self.places.contains(where: { $0.0 == store.path }) {
          return .place(store.path)
        }
        return store.device.map { .device($0.id) }
      },
      set: { next in
        guard !store.switchInstall.busy else { return }
        switch next {
        case .switchInstall: if !store.busy { store.page = .switchInstall }
        case .device(let id):
          if let d = store.devices.first(where: { $0.id == id }) {
            if store.active == d { store.page = .files } else { store.choose(d) }
          }
        case .place(let p): if store.active != nil { store.open(p) }
        case .jobs: store.page = .jobs
        case nil: break
        }
      })
  }
  private var title: String {
    if store.page == .switchInstall { return "Switch 游戏安装" }
    if store.page == .jobs { return "传输队列" }
    guard store.active != nil else { return store.device?.name ?? "PocketDrop" }
    return store.path == "/" ? "SD 卡" : (store.path as NSString).lastPathComponent
  }
  private var files: [Entry] {
    let filtered = store.entries.filter {
      store.search.isEmpty || $0.name.localizedCaseInsensitiveContains(store.search)
    }.sorted(using: sort)
    return filtered.filter { $0.directory } + filtered.filter { !$0.directory }
  }
  var body: some View {
    NavigationSplitView {
      sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 229, max: 290)
    } detail: {
      VStack(spacing: 0) {
        if store.page == .switchInstall {
          SwitchPanel(model: store.switchInstall)
        } else if store.page == .jobs {
          QueueView(store: store)
        } else if store.active != nil {
          table
            .onDrop(of: [UTType.fileURL], isTargeted: $drop) { providers in
              guard store.active != nil, !store.loading, store.page == .files else { return false }
              accept(providers)
              return true
            }
            .overlay {
              if drop, store.active != nil, store.page == .files {
                RoundedRectangle(cornerRadius: 18).stroke(.tint, lineWidth: 3).padding(6)
                  .allowsHitTesting(false)
              }
            }
        } else {
          landing
        }
        if let job = store.running, store.page == .files {
          Divider()
          Button {
            store.page = .jobs
          } label: {
            ProgressRow(job: job).padding(16).contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }
      .navigationTitle(title)
      .navigationSubtitle(
        store.page == .switchInstall
          ? "DBI · USB MTP" : store.page == .jobs ? "" : (store.active?.name ?? "PocketDrop")
      )
      .toolbar { actions }
    }
    .sheet(isPresented: $store.cleaning) {
      if let device = store.active { CleanupSheet(store: store, device: device) }
    }
    .sheet(item: $store.editor) { editor in EditView(store: store, editor: editor) }
    .alert(
      "未能完成操作",
      isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })
    ) {
      Button("好") { store.error = nil }
    } message: {
      Text(store.error ?? "")
    }
  }
  @MainActor private func accept(_ providers: [NSItemProvider]) {
    let path = store.path
    let device = store.active
    Task {
      let urls = await DropReader.read(providers)
      guard urls.count == providers.count, device == store.active, store.page == .files,
        store.path == path, !store.loading
      else {
        store.error = "无法读取拖入项目或目标已改变，请重新拖入。"
        return
      }
      store.enqueue(.upload(urls, path))
    }
  }
  private var sidebar: some View {
    List(selection: choice) {
      Section("我的设备") {
        ForEach(
          store.devices.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
              || $0.host.contains(query)
          }
        ) { d in
          HStack(spacing: 9) {
            DeviceIcon(name: "icon-3ds", fallback: "gamecontroller.fill", color: .blue)
            VStack(alignment: .leading, spacing: 2) {
              Text(d.name).lineLimit(1)
              Text(d.address).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if store.active == d {
              let ok = store.status == "已连接" || store.status == "正在读取…"
              Image(
                systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
              ).foregroundStyle(ok ? Color.green : .orange).accessibilityLabel(
                store.status)
            }
          }
          .padding(.vertical, 3).tag(Destination.device(d.id))
          .disabled(store.busy && store.active != d)
          .contextMenu {
            Button(store.active == d ? "断开连接" : "连接") {
              if store.active == d { store.disconnect() } else { store.connect(d) }
            }.disabled(store.busy)
            Button("编辑设备…") { store.editor = .device(d) }.disabled(store.busy)
            Button("移除设备…", role: .destructive) { store.forget(d) }.disabled(store.busy)
          }
        }
        Button {
          store.editor = .device(Device(name: "", host: ""))
        } label: {
          Label("添加设备", systemImage: "plus.circle")
        }.buttonStyle(.plain).disabled(store.busy)
      }
      Section("USB 设备") {
        ForEach([Destination.switchInstall], id: \.self) { page in
          HStack(spacing: 9) {
            DeviceIcon(name: "icon-switch", fallback: "gamecontroller.fill", color: .red)
            Text("Switch 游戏安装")
            Spacer()
            Image(systemName: "cable.connector").foregroundStyle(.secondary)
          }.padding(.vertical, 1).contentShape(Rectangle())
            .tag(page).disabled(store.busy && store.page != .switchInstall)
        }
      }
      Section("快捷访问") {
        ForEach(
          places.filter { query.isEmpty || $0.1.localizedCaseInsensitiveContains(query) }, id: \.0
        ) { p in
          HStack(spacing: 9) {
            Badge(symbol: p.2, color: p.3)
            Text(p.1)
          }
          .padding(.vertical, 1).tag(Destination.place(p.0)).disabled(
            store.active == nil || store.busy
          ).help(p.0)
        }
      }
      Section("工具") {
        Button {
          store.cleaning = true
        } label: {
          HStack(spacing: 9) {
            Badge(symbol: "sparkles", color: .indigo)
            Text("清理隐藏文件")
            Spacer()
          }.padding(.vertical, 1).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(
          store.active == nil || store.busy || store.page == .switchInstall)

        ForEach([Destination.jobs], id: \.self) { page in
          HStack(spacing: 9) {
            Badge(symbol: "arrow.up.arrow.down", color: .teal)
            Text("传输队列")
            Spacer()
            let count = store.waiting.count + (store.running == nil ? 0 : 1)
            if count > 0 { Text(String(count)).foregroundStyle(.secondary).monospacedDigit() }
          }.padding(.vertical, 1).contentShape(Rectangle()).tag(page)
        }
      }
    }
    .listStyle(.sidebar)
    .searchable(text: $query, placement: .sidebar, prompt: "搜索设备或位置")
    .safeAreaInset(edge: .bottom) {
      HStack {
        SettingsLink { Label("设置", systemImage: "gearshape") }.buttonStyle(.plain)
        Spacer()
        if store.active != nil {
          Button {
            store.disconnect()
          } label: {
            Image(systemName: "eject.fill")
          }.buttonStyle(.plain).disabled(store.busy).help("断开连接")
        }
      }.padding(.horizontal, 18).padding(.vertical, 14)
    }
  }
  private var landing: some View {
    VStack(spacing: 16) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
        .accessibilityHidden(true)
      VStack(spacing: 7) {
        Text(store.device?.name ?? "添加第一台掌机").font(.title.bold())
        if let d = store.device {
          Text(d.address).font(.body.monospacedDigit()).foregroundStyle(.secondary)
        }
      }
      Text("在 3DS 上打开 FTPD，并让掌机与 Mac 连接同一局域网。").foregroundStyle(.secondary).multilineTextAlignment(
        .center)
      GlassEffectContainer(spacing: 10) {
        HStack(spacing: 10) {
          if let d = store.device {
            Button {
              store.editor = .device(d)
            } label: {
              Text("编辑设备").frame(minWidth: 74)
            }.buttonStyle(.glass)
            Button {
              store.connect(d)
            } label: {
              Label(store.loading ? "正在连接…" : "连接掌机", systemImage: "wifi").frame(minWidth: 94)
            }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
          } else {
            Button("添加设备") { store.editor = .device(Device(name: "", host: "")) }.buttonStyle(
              .glassProminent)
          }
        }.controlSize(.large).disabled(store.busy)
      }.padding(.top, 6)
      if store.loading { ProgressView().controlSize(.small) }
    }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  @ToolbarContentBuilder var actions: some ToolbarContent {
    if store.page == .switchInstall {
      ToolbarItemGroup {
        if store.switchInstall.scanning { ProgressView().controlSize(.small) }
        Button("重新检测", systemImage: "arrow.clockwise") { store.switchInstall.scan() }
          .labelStyle(.titleAndIcon).help("重新检测 Switch").keyboardShortcut("r").disabled(
            store.switchInstall.busy)
      }
    } else if store.page == .jobs {
      ToolbarItem { Button("返回设备", systemImage: "chevron.left") { store.page = .files } }
      ToolbarItem { Button("清除历史") { store.history = [] }.disabled(store.history.isEmpty) }
    } else if store.active != nil {
      ToolbarItemGroup(placement: .navigation) {
        Button("后退", systemImage: "chevron.left") {
          if let p = store.back.last { store.open(p, travel: -1) }
        }.disabled(store.back.isEmpty || store.busy)
        Button("前进", systemImage: "chevron.right") {
          if let p = store.forward.last { store.open(p, travel: 1) }
        }.disabled(store.forward.isEmpty || store.busy)
        Button("上一级", systemImage: "arrow.up") { store.open(parent(store.path)) }.disabled(
          store.path == "/" || store.busy)
      }
      ToolbarItemGroup {
        Button("新建文件夹", systemImage: "folder.badge.plus") { store.editor = .folder }.disabled(
          store.busy)
        Button("上传", systemImage: "arrow.up.circle") { store.pickUpload() }.disabled(store.loading)
        Button("下载", systemImage: "arrow.down.circle") { store.download(store.selection) }.disabled(
          store.selection.isEmpty || store.loading)
      }
      ToolbarSpacer(.fixed)
      ToolbarItemGroup {
        Button("清理 Mac 隐藏文件", systemImage: "sparkles") { store.cleaning = true }.help("清理 Mac 隐藏文件")
          .disabled(store.busy)
        Button("刷新", systemImage: "arrow.clockwise") { store.open(store.path) }.disabled(store.busy)
          .keyboardShortcut("r")
        Button("断开连接", systemImage: "eject") { store.disconnect() }.disabled(store.busy)
      }
    } else {
      ToolbarItem {
        Menu("设备选项", systemImage: "ellipsis") {
          Button("添加设备…") { store.editor = .device(Device(name: "", host: "")) }
          if let d = store.device {
            Button("编辑设备…") { store.editor = .device(d) }
            Button("移除设备…", role: .destructive) { store.forget(d) }
          }
        }.disabled(store.busy)
      }
    }
  }
  private var table: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "sdcard").foregroundStyle(.secondary)
        Text(store.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        Spacer()
        if store.loading { ProgressView().controlSize(.small) }
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜索当前目录", text: $store.search).textFieldStyle(.plain)
          if !store.search.isEmpty {
            Button("清除", systemImage: "xmark.circle.fill") { store.search = "" }.labelStyle(
              .iconOnly
            ).buttonStyle(.plain)
          }
        }.padding(.horizontal, 11).frame(width: 180, height: 30).glassEffect(in: .capsule)
      }.padding(.horizontal, 18).padding(.vertical, 10)
      Table(files, selection: $store.selectedNames, sortOrder: $sort) {
        TableColumn("名称", value: \.name) { e in
          HStack(spacing: 8) {
            Image(systemName: e.directory ? "folder.fill" : "doc.fill").font(.title3)
              .foregroundStyle(e.directory ? Color.cyan : .secondary).frame(width: 22)
            Text(e.name).lineLimit(1).truncationMode(.middle)
          }.padding(.vertical, 4)
        }.width(min: 160, ideal: 290)
        TableColumn("大小", value: \.size) { e in
          Text(e.directory || e.size < 0 ? "—" : bytes(e.size)).foregroundStyle(.secondary)
            .monospacedDigit()
        }.width(min: 72, ideal: 90)
        TableColumn("修改时间", value: \.modified) { e in
          Text(e.modified.isEmpty ? "—" : e.modified).foregroundStyle(.secondary).monospacedDigit()
        }.width(min: 130, ideal: 150)
      }
      .contextMenu(forSelectionType: String.self) { ids in
        let items = store.entries.filter { ids.contains($0.name) }
        if !items.isEmpty {
          if items.count == 1, let e = items.first {
            if e.directory {
              Button("打开") { store.open(joined(store.path, e.name)) }.disabled(store.busy)
            }
            Button("重命名…") { store.editor = .rename(e) }.disabled(store.busy)
          }
          Button("下载…") { store.download(items) }.disabled(store.loading)
          Divider()
          Button("删除…", role: .destructive) { store.delete(items) }.disabled(store.busy)
        } else {
          Button("上传…") { store.pickUpload() }.disabled(store.loading)
          Button("新建文件夹…") { store.editor = .folder }.disabled(store.busy)
        }
      } primaryAction: { ids in
        let items = store.entries.filter { ids.contains($0.name) }
        if items.count == 1, let e = items.first, e.directory {
          store.open(joined(store.path, e.name))
        } else if !items.isEmpty {
          store.download(items)
        }
      }
      .onDeleteCommand { store.delete(store.selection) }
      .overlay {
        if files.isEmpty && !store.loading {
          ContentUnavailableView(
            store.search.isEmpty ? "空文件夹" : "没有匹配的文件", systemImage: "folder",
            description: Text(store.search.isEmpty ? "将文件或文件夹拖到这里上传" : "请尝试其他关键词")
          ).allowsHitTesting(false)
        }
      }
      HStack {
        Text(
          store.selectedNames.isEmpty ? "\(files.count) 个项目" : "已选择 \(store.selectedNames.count) 项")
        Spacer()
        Text("拖入文件或文件夹即可上传")
      }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 10)
    }
  }
}

@MainActor enum DropReader {
  static func read(_ providers: [NSItemProvider]) async -> [URL] {
    var urls = [URL]()
    for provider in providers {
      let data: Data? = await withCheckedContinuation { cont in
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) {
          data, _ in cont.resume(returning: data)
        }
      }
      if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
        urls.append(url)
      }
    }
    return urls
  }
}
