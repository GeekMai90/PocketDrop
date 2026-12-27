import SwiftUI

struct Preferences: View {
  let store: Store
  @AppStorage("filter") var filter = true
  @AppStorage("conflict") var conflict = Conflict.ask.rawValue
  var body: some View {
    Form {
      Section {
        Picker("同名文件", selection: $conflict) {
          ForEach(Conflict.allCases, id: \.rawValue) { p in Text(p.rawValue).tag(p.rawValue) }
        }
        Toggle("过滤 Mac 系统附加文件", isOn: $filter)
      } header: {
        Text("文件传输")
      } footer: {
        Text("同名文件夹会合并。过滤开启后，不上传 .DS_Store、._ 开头的文件、__MACOSX 等项目。符号链接始终跳过。")
      }
      Section {
        LabeledContent("传输方式", value: "FTP 被动模式")
        LabeledContent("同时传输", value: "1 个文件")
        LabeledContent("上传校验", value: "比较文件大小")
      } header: {
        Text("3DS FTPD")
      } footer: {
        Text("FTP 以明文传输。请在可信的局域网中使用，传输完成后可关闭掌机上的 FTPD。")
      }
    }.formStyle(.grouped).frame(width: 480, height: 390)
  }
}

struct EditView: View {
  let store: Store
  let editor: Editor
  @Environment(\.dismiss) private var dismiss
  @State private var d = Device(name: "", host: "")
  @State private var port = "5000"
  @State private var password = ""
  @State private var name = ""
  @State private var issue = ""
  @State private var ready = false
  @FocusState private var focus: Bool
  private var title: String {
    switch editor {
    case .device(let device):
      store.devices.contains(where: { $0.id == device.id }) ? "编辑设备" : "添加设备"
    case .folder: "新建文件夹"
    case .rename: "重命名"
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.headline).padding([.horizontal, .top], 20)
      Form {
        switch editor {
        case .device:
          Section {
            TextField("设备名称", text: $d.name, prompt: Text("例如 新大三")).focused($focus)
            TextField("主机地址", text: $d.host, prompt: Text("192.168.1.82"))
            TextField("端口", text: $port)
          } footer: {
            Text("在掌机上打开 FTPD，分别填写屏幕显示的 IP 地址和端口。")
          }
          Section {
            TextField("用户名", text: $d.user)
            SecureField("密码", text: $password, prompt: Text("可留空"))
          } header: {
            Text("登录")
          } footer: {
            Text("匿名连接使用 anonymous。密码仅保存在这台 Mac 的钥匙串中。")
          }
        default:
          Section {
            TextField("名称", text: $name).focused($focus)
          } footer: {
            Text(store.path)
          }
        }
      }
      .formStyle(.grouped)
      if !issue.isEmpty {
        Text(issue).foregroundStyle(.red).padding(.horizontal, 20).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("确定") {
          do {
            switch editor {
            case .device:
              d.host = d.host.trimmingCharacters(in: .whitespacesAndNewlines)
              d.name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
              d.port = Int(port) ?? 0
              try store.edit(d, password)
            case .folder, .rename:
              guard Entry.valid(name), !name.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw Failure("名称不能为空或包含 SD 卡不支持的字符。")
              }
              if case .rename(let e) = editor {
                store.saveName(name, e.name)
              } else {
                store.saveName(name, nil)
              }
            }
            dismiss()
          } catch { issue = error.localizedDescription }
        }.keyboardShortcut(.defaultAction).disabled(!ready)
      }.padding(18)
    }.frame(width: 450, height: deviceEditor ? 465 : 220).onAppear {
      do {
        switch editor {
        case .device(let device):
          d = device
          port = String(device.port)
          password = try device.password()
        case .rename(let e): name = e.name
        case .folder: break
        }
        ready = true
        focus = true
      } catch { issue = error.localizedDescription }
    }
  }
  private var deviceEditor: Bool {
    if case .device = editor { return true }
    return false
  }
}

struct ProgressRow: View {
  let job: Job
  var body: some View {
    HStack(spacing: 14) {
      Badge(symbol: job.request.up ? "arrow.up" : "arrow.down", color: .blue)
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text(job.meter.current).lineLimit(1).truncationMode(.middle)
          Spacer()
          Text(job.meter.fraction, format: .percent.precision(.fractionLength(0)))
        }
        ProgressView(value: job.meter.fraction)
        Text(job.meter.stats).font(.caption).foregroundStyle(.secondary).monospacedDigit()
      }
    }
  }
}

struct QueueView: View {
  @Bindable var store: Store
  var body: some View {
    if store.running == nil && store.history.isEmpty {
      ContentUnavailableView(
        "暂无传输", systemImage: "arrow.up.arrow.down.circle", description: Text("上传和下载任务会显示在这里。"))
    } else {
      Form {
        if let job = store.running {
          Section("正在传输") {
            HStack {
              ProgressRow(job: job)
              Button("取消", systemImage: "xmark.circle") { store.task?.cancel() }.labelStyle(
                .iconOnly
              ).buttonStyle(.borderless).help("取消当前任务")
            }
          }
        }
        if !store.waiting.isEmpty {
          Section("等待中") {
            ForEach(store.waiting) { j in
              HStack {
                Text(j.request.title)
                Spacer()
                Button("移出队列") { store.waiting.removeAll { $0.id == j.id } }
              }
            }
          }
        }
        if !store.history.isEmpty {
          Section("本次会话") {
            ForEach(store.history) { j in
              HStack(spacing: 12) {
                Badge(
                  symbol: j.failed ? "exclamationmark.triangle.fill" : "checkmark",
                  color: j.failed ? .orange : .green)
                VStack(alignment: .leading, spacing: 3) {
                  Text((j.request.up ? "上传 · " : "下载 · ") + j.request.title).lineLimit(1)
                    .truncationMode(.middle)
                  Text(j.result ?? "").font(.callout).foregroundStyle(.secondary).textSelection(
                    .enabled)
                }
                Spacer()
                if j.failed {
                  Button("重试") { store.retry(j) }.disabled(store.loading)
                } else {
                  Text(bytes(j.meter.amount)).foregroundStyle(.secondary)
                }
              }
            }
          }
        }
      }.formStyle(.grouped)
    }
  }
}
