import Foundation
import Security

struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
struct Device: Identifiable, Codable, Hashable, Sendable {
  var id = UUID()
  var name = "新大三"
  var host = "192.168.1.82"
  var port = 5000
  var user = "anonymous"
  var address: String { "\(host):\(port)" }
  var valid: Bool {
    !name.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(port)
      && !host.isEmpty
      && host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }
      && !user.isEmpty && !user.contains(where: { $0.isNewline })
  }
  private var key: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.pocketdrop.ftp", kSecAttrAccount as String: id.uuidString,
    ]
  }
  func password() throws -> String {
    var q = key
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let code = SecItemCopyMatching(q as CFDictionary, &item)
    if code == errSecItemNotFound { return "" }
    guard code == 0, let data = item as? Data else { throw Failure("无法读取钥匙串（\(code)）") }
    return String(decoding: data, as: UTF8.self)
  }
  func store(_ password: String) throws {
    let v = [kSecValueData as String: Data(password.utf8)]
    var code: OSStatus
    if password.isEmpty {
      code = SecItemDelete(key as CFDictionary)
      if code == errSecItemNotFound { return }
    } else {
      code = SecItemUpdate(key as CFDictionary, v as CFDictionary)
      if code == errSecItemNotFound {
        code = SecItemAdd(key.merging(v) { _, new in new } as CFDictionary, nil)
      }
    }
    guard code == 0 else { throw Failure("无法更新钥匙串（\(code)）") }
  }
}
struct Entry: Identifiable, Hashable, Sendable {
  let name: String
  let directory: Bool
  let size: Int64
  var modified: String = ""
  var id: String { name }
  static func parse(_ line: String) -> Entry? {
    guard let split = line.firstIndex(of: " ") else { return nil }
    var facts = [String: String]()
    for pair in line[..<split].split(separator: ";") {
      let parts = pair.split(separator: "=", maxSplits: 1)
      if parts.count == 2 { facts[parts[0].lowercased()] = String(parts[1]) }
    }
    let name = String(line[line.index(after: split)...])
    let type = facts["type"]?.lowercased()
    guard ["dir", "file"].contains(type), safe(name) else { return nil }
    var date = ""
    if let raw = facts["modify"], raw.count >= 12 {
      let chars = Array(raw.prefix(12))
      date =
        "\(String(chars[0..<4]))-\(String(chars[4..<6]))-\(String(chars[6..<8]))  \(String(chars[8..<10])):\(String(chars[10..<12]))"
    }
    return Entry(
      name: name, directory: type == "dir", size: Int64(facts["size"] ?? "") ?? -1, modified: date)
  }
  static func safe(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".."
      && !name.contains(where: { $0.isNewline || $0 == "/" || $0 == "\0" || $0 == "\\" })
  }
  static func valid(_ name: String) -> Bool {
    safe(name)
      && !name.contains(where: {
        "<>:\"|?*".contains($0) || $0.isASCII && ($0.asciiValue ?? 0) < 32
      }) && !name.hasSuffix(".") && !name.hasSuffix(" ")
  }
  static func junk(_ name: String) -> Bool {
    name.hasPrefix("._")
      || [".ds_store", "__macosx", ".spotlight-v100", ".trashes", ".fseventsd", ".temporaryitems"]
        .contains(name.lowercased())
  }
}
func joined(_ folder: String, _ name: String) -> String {
  folder == "/" ? "/" + name : folder + "/" + name
}
func parent(_ path: String) -> String {
  let p = (path as NSString).deletingLastPathComponent
  return p.isEmpty ? "/" : p
}
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
