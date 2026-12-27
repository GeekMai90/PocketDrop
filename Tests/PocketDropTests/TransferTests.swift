import Foundation
import Testing

@testable import PocketDrop

@Test func transfers() async throws {
  guard let host = ProcessInfo.processInfo.environment["PD_TEST_HOST"] else { return }
  let d = Device(host: host, port: host == "127.0.0.1" ? 21395 : 5000)
  let ftp = try await FTP(d, "")
  let fm = FileManager.default
  let name = "PocketDropTree-" + UUID().uuidString.prefix(8)
  let dir = "/3DS/" + name
  print("tree:", dir)
  let root = fm.temporaryDirectory.appendingPathComponent(name)
  let local = root.appendingPathComponent("Assets")
  let dest = root.appendingPathComponent("received")
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(
    at: local.appendingPathComponent("empty"), withIntermediateDirectories: true)
  try fm.createDirectory(at: dest, withIntermediateDirectories: true)
  let file = local.appendingPathComponent("中文 test.bin")
  try Data([1, 2, 3]).write(to: file)
  try Data().write(to: local.appendingPathComponent("._test"))
  func engine(_ policy: Conflict) -> Transfer {
    Transfer(
      ftp: ftp, password: "", filter: true, policy: policy, report: { _ in },
      ask: { _ in throw Failure("冲突") })
  }
  try await ftp.mkdir(dir)
  do {
    let up = Request.upload([local], dir)
    let first = try await engine(.ask).run(up)
    #expect(first.count == 1)
    let skip = try await engine(.skip).run(up)
    #expect(skip.skipped == 1)
    _ = try await engine(.copy).run(up)
    try Data([4, 5]).write(to: file)
    _ = try await engine(.replace).run(up)
    let down = Request.download(try await ftp.list(dir), dir, dest)
    let result = try await engine(.ask).run(down)
    #expect(result.count == 2)
    #expect(
      try Data(contentsOf: dest.appendingPathComponent("Assets/中文 test.bin")) == Data([4, 5]))
    #expect(
      try Data(contentsOf: dest.appendingPathComponent("Assets/中文 test 2.bin")) == Data([1, 2, 3]))
    #expect(fm.fileExists(atPath: dest.appendingPathComponent("Assets/empty").path))
    _ = try await engine(.replace).run(down)
    try await ftp.remove(dir, true)
    let after = try await ftp.list("/3DS")
    #expect(!after.contains { $0.name == name })
  } catch {
    if let c = try? await FTP(d, "") { try? await c.remove(dir, true) }
    throw error
  }
}

@MainActor @Test func queueRetry() async throws {
  guard ProcessInfo.processInfo.environment["PD_TEST_HOST"] == "127.0.0.1" else { return }
  let d = Device(host: "127.0.0.1", port: 21395)
  let store = Store()
  store.active = d
  store.page = .jobs
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  let first = folder.appendingPathComponent(UUID().uuidString)
  let second = folder.appendingPathComponent(UUID().uuidString)
  try Data([1]).write(to: second)
  store.enqueue(.upload([first], "/3DS"))
  store.enqueue(.upload([second], "/3DS"))
  #expect(store.waiting.count == 1)
  for _ in 0..<300 where store.busy { try await Task.sleep(for: .milliseconds(30)) }
  #expect(store.history.count == 2)
  let failed = try #require(store.history.last)
  #expect(failed.failed)
  #expect(store.history.first?.failed == false)
  try Data([2]).write(to: first)
  store.retry(failed)
  for _ in 0..<300 where store.busy { try await Task.sleep(for: .milliseconds(30)) }
  #expect(store.history.count == 3)
  #expect(store.history.first?.failed == false)
  let client = try await FTP(d, "")
  for url in [first, second] { try await client.remove("/3DS/" + url.lastPathComponent, false) }
}
