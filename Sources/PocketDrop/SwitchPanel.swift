import SwiftUI
import UniformTypeIdentifiers

struct SwitchPanel: View {
  @Bindable var model: SwitchInstall
  @State private var confirm = false
  @State private var stop = false
  @State private var dragging = false
  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          if model.volumes.isEmpty {
            Label(
              model.error.isEmpty ? model.message : model.error,
              systemImage: model.scanning ? "cable.connector" : "exclamationmark.circle"
            ).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          } else {
            Picker("安装位置", selection: $model.choice) {
              ForEach(model.volumes) { v in Text(v.name).tag(v.id) }
            }.disabled(model.busy)
            if let v = model.volume {
              LabeledContent(v.label, value: "可用 \(bytes(v.free)) / \(bytes(v.capacity))")
                .font(.callout).foregroundStyle(.secondary)
            }
          }
        } header: {
          Text("安装目标")
        } footer: {
          if model.choice == 6 && model.volume != nil {
            Text("已选择机身存储，安装将占用 Switch 内部空间。").foregroundStyle(.orange)
          }
        }
        Section {
          if model.files.isEmpty {
            VStack(spacing: 9) {
              Image(systemName: "shippingbox.and.arrow.backward").font(.largeTitle).foregroundStyle(
                .secondary)
              Text("将游戏安装包拖到这里").font(.headline)
              Text("NSP、NSZ、XCI、XCZ").font(.callout).foregroundStyle(.secondary)
              Button("选择安装包…") { model.chooseFiles() }.buttonStyle(.glass).disabled(model.sending)
            }.frame(maxWidth: .infinity).padding(.vertical, 16)
          } else {
            ForEach(Array(model.files.enumerated()), id: \.element.id) { idx, file in
              HStack(spacing: 10) {
                Text("\(idx+1)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                  Text(file.name).lineLimit(1).truncationMode(.middle).help(file.url.path)
                  Text(bytes(file.size)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.completed.contains(file.id) {
                  Label("已发送", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(
                    .caption)
                } else if model.current == file.id {
                  Text(model.fraction, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                } else if !model.sending {
                  Button("上移", systemImage: "chevron.up") { model.files.swapAt(idx, idx - 1) }
                    .disabled(idx == 0).help("上移")
                  Button("下移", systemImage: "chevron.down") { model.files.swapAt(idx, idx + 1) }
                    .disabled(idx + 1 == model.files.count).help("下移")
                }
                if !model.sending {
                  Button("移除", systemImage: "xmark.circle") {
                    model.completed.remove(file.id)
                    model.files.removeAll { $0.id == file.id }
                  }.help("从队列移除")
                }
              }.buttonStyle(.borderless).labelStyle(.iconOnly)
            }
            HStack {
              Button("添加安装包…", systemImage: "plus") { model.chooseFiles() }
              Spacer()
              Button("清空队列") {
                model.files = []
                model.completed = []
                model.message = ""
              }
            }.disabled(model.sending)
          }
        } header: {
          Text("安装队列")
        } footer: {
          Text("按列表从上到下依次发送。建议先安装本体，再安装更新和 DLC。安装结果以 DBI 屏幕为准。")
        }
      }.formStyle(.grouped)
      if model.sending {
        VStack(alignment: .leading, spacing: 5) {
          HStack {
            Text(model.message)
            Spacer()
            Text(model.speed)
          }
          ProgressView(value: model.fraction)
          if let file = model.files.first(where: { $0.id == model.current }) {
            Text(file.name).font(.caption).lineLimit(1).truncationMode(.middle)
          }
        }.padding(.horizontal, 20)
      } else if !model.volumes.isEmpty && (!model.message.isEmpty || !model.error.isEmpty) {
        Text(model.error.isEmpty ? model.message : model.error).foregroundStyle(
          model.error.isEmpty ? Color.primary : Color.orange
        ).padding(.horizontal, 20).textSelection(.enabled)
      }
      HStack {
        Text("待发送 \(model.pending.count) 项 · \(model.size==0 ? "0 字节":bytes(model.size))")
          .foregroundStyle(.secondary)
        Spacer()
        if model.sending {
          Button("停止传输…", role: .destructive) { stop = true }.disabled(model.stopping)
        } else {
          Button("开始安装…") { confirm = true }.buttonStyle(.glassProminent).disabled(!model.canSend)
        }
      }.padding(20)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { if !model.busy { model.scan() } }
    .onDrop(of: [UTType.fileURL], isTargeted: $dragging) { providers in
      guard !model.sending else { return false }
      Task {
        let urls = await DropReader.read(providers)
        model.add(urls)
      }
      return true
    }
    .overlay {
      if dragging && !model.sending {
        RoundedRectangle(cornerRadius: 22).stroke(.tint, lineWidth: 3).padding(5).allowsHitTesting(
          false)
      }
    }
    .alert("安装到 Switch 的\(model.volume?.name ?? "")？", isPresented: $confirm) {
      Button("取消", role: .cancel) {}
      Button("发送并安装") { model.install() }
    } message: {
      Text(
        "将 \(model.pending.count) 个安装包（\(bytes(model.size))）发送到 \(model.volume?.label ?? "")。DBI 会直接开始安装，可能更新或替换已安装的内容。请保持连接并留意掌机提示。"
      )
    }
    .alert("停止向 DBI 发送？", isPresented: $stop) {
      Button("继续传输", role: .cancel) {}
      Button("停止", role: .destructive) { model.stop() }
    } message: {
      Text("当前文件可能只传输了一部分，已完成的安装不会回滚。")
    }
  }
}
