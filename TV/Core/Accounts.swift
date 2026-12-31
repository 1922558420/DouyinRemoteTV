import Foundation
import Security

struct Viewer: Codable, Identifiable, Equatable {
  let id: String
  var name: String
  var avatars: [String]
  var expired: Bool
  var title: String { name.isEmpty ? "抖音账号" : name }
}

// Keep the account identity and the session in the same atomic Keychain item.
// Neither is published to views. Only the local slot and the display fields leave Client.
struct SavedLogin: Codable {
  var viewer: Viewer
  var identities: [String]
  var session: String

  static func decode(slot: String, data: Data) throws -> SavedLogin {
    if let item = try? JSONDecoder().decode(Self.self, from: data), item.viewer.id == slot {
      return item
    }
    // Versions through 1.0.9 stored one unwrapped session under "current".
    guard slot == "current", let old = try? JSONDecoder().decode([String: String].self, from: data),
      old["sessionid"] != nil || old["sessionid_ss"] != nil
    else {
      throw CoreError.transport("已保存的账号无法读取，请稍后重试")
    }
    return Self(
      viewer: Viewer(id: slot, name: "原有账号", avatars: [], expired: false),
      identities: [], session: String(decoding: data, as: UTF8.self))
  }

  static func verified(
    in entries: [String: SavedLogin], selected: String?, ids: [String],
    name: String?, avatars: [String]?, session: String
  ) throws -> SavedLogin {
    guard !ids.isEmpty, !session.isEmpty else { throw CoreError.transport("无法确认账号身份") }
    let matches = entries.values.first { !Set($0.identities).isDisjoint(with: ids) }
    if let selected, let old = entries[selected], !old.identities.isEmpty,
      Set(old.identities).isDisjoint(with: ids)
    {
      throw CoreError.transport("账号身份不匹配，请重新扫码")
    }
    let slot = matches?.viewer.id ?? selected ?? UUID().uuidString
    let old = entries[slot]
    let nickname = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let pictures = avatars ?? []
    let viewer = Viewer(
      id: slot, name: nickname.isEmpty ? old?.viewer.name ?? "" : nickname,
      avatars: pictures.isEmpty ? old?.viewer.avatars ?? [] : pictures, expired: false)
    return SavedLogin(
      viewer: viewer, identities: Array(Set(ids + (old?.identities ?? []))), session: session)
  }
}

struct Vault {
  let service: String
  init(service: String = "tv.livingroom.douyin.private") { self.service = service }
  private var base: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
  }
  func load() throws -> [String: SavedLogin] {
    var q = base
    q[kSecReturnData as String] = true
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    var value: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &value)
    if status == errSecItemNotFound { return [:] }
    guard status == errSecSuccess, let rows = value as? [[String: Any]] else {
      throw CoreError.transport("无法读取钥匙串（\(status)），请重试")
    }
    var items = [String: SavedLogin]()
    for row in rows {
      guard let slot = row[kSecAttrAccount as String] as? String,
        let data = row[kSecValueData as String] as? Data
      else { continue }
      items[slot] = try SavedLogin.decode(slot: slot, data: data)
    }
    return items
  }
  func save(_ item: SavedLogin) -> Bool {
    guard let data = try? JSONEncoder().encode(item) else { return false }
    var q = base
    q[kSecAttrAccount as String] = item.viewer.id
    let values: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let s = SecItemUpdate(q as CFDictionary, values as CFDictionary)
    if s == errSecItemNotFound {
      return SecItemAdd(q.merging(values) { _, v in v } as CFDictionary, nil) == errSecSuccess
    }
    return s == errSecSuccess
  }
  func remove(_ id: String) throws {
    var q = base
    q[kSecAttrAccount as String] = id
    let s = SecItemDelete(q as CFDictionary)
    guard s == errSecSuccess || s == errSecItemNotFound else {
      throw CoreError.transport("无法从钥匙串移除账号，请重试")
    }
  }
}
