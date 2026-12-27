import Foundation
import Testing

@testable import PocketDrop

@Test func dbiEvents() {
  #expect(DBIEvent("PD target 1 10 20") == nil)
  #expect(DBIEvent("PD target 3 100 200") == nil)
  #expect(
    DBIEvent("PD target 5 142237040640 224646922240")
      == .target(InstallVolume(id: 5, free: 142_237_040_640, capacity: 224_646_922_240)))
  #expect(DBIEvent("PD bytes 5400000000 6400000000") == .progress(5_400_000_000, 6_400_000_000))
  #expect(DBIEvent("PD bytes 12 0") == nil)
  #expect(DBIEvent("PD sent -1") == nil)
}
#if DEBUG
  @MainActor @Test func switchBatch() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = ["本体 1.nsp", "patch.nsz", "test.XCI", "second.XCZ", "._only.nsp", "other.zip"].map {
      folder.appendingPathComponent($0)
    }
    for file in files { try Data([1, 2, 3]).write(to: file) }
    let mock = folder.appendingPathComponent("fixture")
    let script = """
      #!/bin/sh
      echo "PD target 5 100000 100001"
      echo "PD target 6 20000 30000"
      if test "$1" = list; then exit 0; fi
      test "$1" = send && test "$2" = 5 || exit 14
      shift 2
      i=0
      while [ "$#" -gt 1 ]; do
        test "$1" = 3 && test -f "$2" || exit 15
        echo "PD start $i"
        echo "PD bytes 3 3"
        echo "PD sent $i"
        shift 2
        i=$((i+1))
      done
      """
    try script.write(to: mock, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mock.path)
    let store = Store()
    store.page = .switchInstall
    let model = store.switchInstall
    model.testBridge = mock
    model.add(files + files)
    store.page = .jobs
    store.choose(Device())
    #expect(store.page == .files)
    store.page = .switchInstall
    #expect(store.switchInstall.pending.count == 4)
    #expect(!model.canSend)
    model.scan()
    for _ in 0..<150 where model.busy { try await Task.sleep(for: .milliseconds(30)) }
    #expect(model.volumes.count == 2)
    #expect(model.canSend)
    model.install()
    for _ in 0..<150 where model.busy { try await Task.sleep(for: .milliseconds(30)) }
    #expect(model.completed.count == 4)
    #expect(!model.canSend)
    #expect(model.error.isEmpty)
  }
#endif
