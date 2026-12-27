# PocketDrop

macOS 26 原生掌机工具，支持 Nintendo 3DS FTPD 文件管理和 Nintendo Switch DBI 游戏安装。SwiftUI 界面使用 AppKit、Network.framework 和系统钥匙串。安装包内含独立 MTP 组件及动态库，无需另装驱动或命令行工具。

## 1.2.1 Switch 游戏安装

用 USB 数据线连接 Switch，在 DBI 中选择 Run MTP responder。关闭其他占用 MTP 的客户端。在 PocketDrop 的侧边栏选择「Switch 游戏安装」或按 ⇧⌘I。右侧主区域直接显示安装目标与队列，不需要连接 3DS。重新检测按钮在主窗口工具栏。切换页面保留本次会话中已添加的文件。

- PocketDrop 识别本次验证的 057E:201D 设备。目标为 DBI 公开的 SD Card install 或 NAND install。默认优先 SD 卡，请在确认框再次检查位置。
- 拖入或选择 NSP、NSZ、XCI、XCZ 文件。单个文件或批量均可，使用箭头调整本体、更新、DLC 的顺序。队列按本地路径去重，没有自动比对掌机已安装版本。
- 点击「开始安装」并确认。DBI 接收后会执行安装，不需要预先复制整个包到卡上。传输过程中不要断开连接或移除 U 盘。
- 传输完成、停止或报错后请检查 DBI 屏幕。已发送不代表已安装。切勿仅凭未刷新的 MTP 列表重复安装。停止不会撤销已完成的安装。
- 此版本的 Switch 页面只负责安装，不提供 NAND 文件管理。连接状态与容量在打开窗口或重新检测时读取，传输前重新定位安装目标。已发送项不在当前队列中重复发送，关闭应用后不保留队列。

## 3DS 连接和传输

1. 让 Mac 与掌机使用同一可信局域网，在掌机上打开 FTPD，保持掌机唤醒。
2. 点击「编辑设备」核对 FTPD 显示的 IP 与端口。默认匿名登录，首次连接允许本地网络访问。右键设备可编辑或移除配置。
3. 双击文件夹打开，在目标目录拖入 Finder 或 QSpace 的文件和文件夹。也可以按 ⌘U。选中项目后按 ⌘D 下载，右键可以重命名或删除。删除不经过废纸篓。
4. 用 ⌘J 查看本次会话的传输记录。在这里可以取消当前任务、移除等待项、重试失败批次。重试从该批次开头开始，已有文件按冲突策略处理。若要保留已完成文件，请选择跳过。
5. 在「设置」中调整冲突处理与 Mac 附加文件过滤。同名文件夹合并，默认对同名文件逐项询问。替换会覆盖同名存档，请先备份。快捷访问仅打开既有目录。CIA 需要在掌机上安装。

FTPD 使用明文 FTP 和 PASV。客户端按操作建立连接，连接标识反映最近一次访问结果，不在后台轮询。目录使用 MLSD。一个批次内串行传输，上传后用 SIZE 比较大小，不做全文读回。新文件先写入同一目录的随机 .part 文件，完成后再改名。请保留足够空间，异常断电后如发现 PD- 开头的 .bak 文件，请先核对原件再清理。未实现断点续传、归档解包或自动备份。

## 本地构建

构建完整应用需要 Apple Silicon、macOS 26、Xcode 26、Swift 6.2 与 Homebrew libusb。Scripts/build-switch.sh 从 Homebrew 提取并校验 libmtp 1.1.23 的 arm64 Tahoe 软件包，独立编译 Switch/DBIBridge.c。Switch/NOTICE.txt 列出动态库和许可证。单独 swift build 不会打包辅助组件。可用 Xcode 打开 Package.swift，或在项目根目录运行以下命令。

```sh
Scripts/build.sh
open .build/PocketDrop.app
```

默认使用本机临时签名，可通过 SIGN_IDENTITY 指定代码签名证书。本地测试版未公证。

## 测试

`swift test` 可运行路径与拖入数据解析检查。集成测试需显式设置环境变量，避免默认连接掌机。测试服务器仅在开发时需要 pyftpdlib。

```sh
# 终端一
uv run --with pyftpdlib python Scripts/fixture.py
# 终端二
PD_TEST_HOST=127.0.0.1 swift test
```

真机测试使用匿名 FTPD 的 5000 端口。在 /3DS 下创建随机测试文件夹并在完成后移除。保持 FTPD 运行，依次执行，避免并行访问掌机。

```sh
PD_TEST_HOST=你的掌机IP swift test --filter roundtrip
PD_TEST_HOST=你的掌机IP swift test --filter transfers
```

## 1.1 清理 Mac 隐藏文件

连接后选择侧边栏「清理隐藏文件」。默认仅预览 SD 卡根目录。也可以选择整张卡，或进入普通文件夹后选择当前目录及子目录。扫描可中止，不会修改文件。

按名称匹配 .DS_Store 与 ._ 开头的附加文件。递归扫描跳过 Nintendo 3DS 和隐藏目录。根目录的 .Spotlight-V100 和 .fseventsd 需要额外打开检查开关、重新扫描并手动勾选。可展开查看缓存内的项目。不会清空 .Trashes 或 .qspace-temp。

点击「清理所选」并确认后永久删除，不经过废纸篓。删除前会复查目录记录，检测到变动会停止，已完成的删除不会回滚。重新接入 Mac 后可能再次生成元数据。
