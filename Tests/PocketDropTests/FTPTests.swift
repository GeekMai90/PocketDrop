import Foundation
import Testing

@testable import PocketDrop

@Test func paths() {
  #expect(FTP.normalized("/3DS/test/") == "/3DS/test")
  #expect(Entry.parse("Type=file;Size=42; 中文 1.txt")?.size == 42)
  #expect(Entry.parse("Type=cdir; /") == nil)
  #expect(Entry.parse("Type=file; ../outside") == nil)
  #expect(!Entry.valid("X\r\nDELE file"))
  #expect(Entry.junk("._abc"))
  #expect(!Entry.junk("abc.sav"))
}

@Test func roundtrip() async throws {
  guard let host = ProcessInfo.processInfo.environment["PD_TEST_HOST"] else { return }
  let device = Device(host: host, port: host == "127.0.0.1" ? 21395 : 5000)
  let ftp = try await FTP(device, "")
  let name = "PocketDropTest-" + UUID().uuidString.prefix(8)
  let dir = "/3DS/" + name
  print("test:", dir)
  let local = FileManager.default.temporaryDirectory.appendingPathComponent(name)
  try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: local) }
  let file = local.appendingPathComponent("source")
  let dst = local.appendingPathComponent("download")
  let data = Data((0..<180000).map { UInt8(truncatingIfNeeded: $0) })
  try data.write(to: file)
  try await ftp.mkdir(dir + "/")
  do {
    try await ftp.mkdir(dir + "/测试 1/")
    let path = dir + "/测试 1/测试.txt"
    try await ftp.put(file, path) { _ in }
    try await ftp.rename(path, dir + "/data.bin")
    let entries = try await ftp.list(dir)
    #expect(entries.count == 2)
    try await ftp.get(dir + "/data.bin", dst, Int64(data.count)) { _ in }
    #expect(try Data(contentsOf: dst) == data)
    try Data().write(to: file)
    try await ftp.put(file, dir + "/empty") { _ in }
    try await ftp.remove(dir, true)
    let after = try await ftp.list("/3DS")
    #expect(!after.contains { $0.name == name })
  } catch {
    if let cleanup = try? await FTP(device, "") { try? await cleanup.remove(dir, true) }
    throw error
  }
}

@MainActor @Test func sessionReuseAndReconnect() async throws {
  guard ProcessInfo.processInfo.environment["PD_TEST_HOST"] == "127.0.0.1" else { return }
  let device = Device(host: "127.0.0.1", port: 21395)
  let store = Store()
  store.active = device

  let firstID: ObjectIdentifier = try await store.withSession(for: device) { ftp in
    _ = try await ftp.list("/")
    return ObjectIdentifier(ftp)
  }
  let secondID: ObjectIdentifier = try await store.withSession(for: device) { ftp in
    _ = try await ftp.list("/3DS")
    return ObjectIdentifier(ftp)
  }
  #expect(firstID == secondID)

  // 550 路径不存在不应破坏现有控制连接
  await #expect(throws: Failure.self) {
    _ = try await store.withSession(for: device) { ftp in
      try await ftp.list("/nonexistent-" + UUID().uuidString)
    }
  }
  let thirdID: ObjectIdentifier = try await store.withSession(for: device) { ftp in
    _ = try await ftp.list("/")
    return ObjectIdentifier(ftp)
  }
  #expect(thirdID == firstID)

  // 模拟服务端空闲断线后，下一次请求自动重建连接
  let stale: FTP = try await store.withSession(for: device) { $0 }
  await stale.close()
  let reconnectedID: ObjectIdentifier = try await store.withSession(for: device) { ftp in
    _ = try await ftp.list("/3DS")
    return ObjectIdentifier(ftp)
  }
  #expect(reconnectedID != firstID)

  // 主动断开连接会关闭当前会话
  let current: FTP = try await store.withSession(for: device) { $0 }
  store.disconnect()
  for _ in 0..<50 where await current.isUsable {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(await !current.isUsable)
}

@MainActor @Test func fileDrop() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
    "PD test 中文 " + UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let child = folder.appendingPathComponent("file.bin")
  try Data([3]).write(to: child)
  let providers = [folder, child].map { NSItemProvider(object: $0 as NSURL) }
  let result = await DropReader.read(providers)
  #expect(result.map(\.path) == [folder.path, child.path])
}
