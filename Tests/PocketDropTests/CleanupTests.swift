import Foundation
import Testing

@testable import PocketDrop

@Test func cleanupRules() {
  func file(_ name: String) -> Entry { Entry(name: name, directory: false, size: 42) }
  for name in [".DS_Store", "._游戏.cia", "._a.sav"] { #expect(Cleaner.metadata(file(name))) }
  for name in ["save.sav", ".config", "._", "game.cia", "._a/b", ".Trashes", ".qspace-temp"] {
    #expect(!Cleaner.metadata(file(name)))
  }
  #expect(!Cleaner.metadata(Entry(name: "._folder", directory: true, size: 0)))
  #expect(!Cleaner.allowed("/Nintendo 3DS/a"))
  #expect(!Cleaner.allowed("/.Trashes/501"))
  #expect(!Cleaner.allowed("/3DS/../"))
  #expect(Cleaner.allowed("/3DS/Apotris"))
}
@Test func isolatedCleanup() async throws {
  guard ProcessInfo.processInfo.environment["PD_TEST_HOST"] == "127.0.0.1" else { return }
  let ftp = try await FTP(Device(host: "127.0.0.1", port: 21395), "")
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  try Data([1, 2, 3]).write(to: file)
  let root = "/Check-" + UUID().uuidString
  let cache = "/.Spotlight-V100"
  let nested = root + "/Game"
  try await ftp.mkdir(root)
  try await ftp.mkdir(nested)
  try await ftp.mkdir(root + "/.qspace-temp")
  try await ftp.mkdir(cache)
  for path in [
    root + "/.DS_Store", nested + "/._游戏.cia", nested + "/游戏.cia", nested + "/game.sav",
    root + "/.qspace-temp/._keep", cache + "/index",
  ] {
    try await ftp.put(file, path) { _ in }
  }
  let quick = try await Cleaner.scan(ftp, root: root, deep: false, caches: false) { _ in }
  #expect(quick.map(\.path) == [root + "/.DS_Store"])
  let deep = try await Cleaner.scan(ftp, root: root, deep: true, caches: false) { _ in }
  #expect(deep.count == 2)
  let count = try await Cleaner.clean(ftp, items: [deep.first { $0.path.hasSuffix(".cia") }!]) {
    _ in
  }
  #expect(count == 1)
  let left = try await ftp.list(nested)
  #expect(Set(left.map(\.name)) == ["游戏.cia", "game.sav"])
  _ = try await ftp.size(root + "/.qspace-temp/._keep")
  try Data([1, 2, 3, 4]).write(to: file)
  try await ftp.put(file, root + "/.DS_Store") { _ in }
  await #expect(throws: Failure.self) { _ = try await Cleaner.clean(ftp, items: quick) { _ in } }
  let before = try await Cleaner.scan(ftp, root: "/", deep: false, caches: true) { _ in }
  try await ftp.put(file, cache + "/new") { _ in }
  await #expect(throws: Failure.self) {
    _ = try await Cleaner.clean(ftp, items: before.filter { $0.path == cache }) { _ in }
  }
  _ = try await ftp.size(cache + "/index")
  let after = try await Cleaner.scan(ftp, root: "/", deep: false, caches: true) { _ in }
  let removed = try await Cleaner.clean(ftp, items: after.filter { $0.path == cache }) { _ in }
  #expect(removed == 1)
  let listing = try await ftp.list("/")
  #expect(!listing.contains { $0.name == ".Spotlight-V100" })
  try await ftp.remove(root, true)
}
