import Foundation
import Security

enum Vault {
  static let base: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "tv.livingroom.douyin.private",
    kSecAttrAccount as String: "current",
  ]
  static func read() -> String {
    var q = base
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
      let data = value as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  static func save(_ text: String) -> Bool {
    if text.isEmpty {
      let status = SecItemDelete(base as CFDictionary)
      return status == errSecSuccess || status == errSecItemNotFound
    }
    let values: [String: Any] = [
      kSecValueData as String: Data(text.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let s = SecItemUpdate(base as CFDictionary, values as CFDictionary)
    if s == errSecItemNotFound {
      return SecItemAdd(base.merging(values) { _, v in v } as CFDictionary, nil) == errSecSuccess
    }
    return s == errSecSuccess
  }
}

// Serialise account changes with requests. No session data crosses into the UI.
actor Client {
  var restored = false
  var last = ""
  func call(_ op: String, _ args: [String: Any] = [:]) throws -> Response {
    try Task.checkCancellation()
    if !restored {
      restored = true
      last = Vault.read()
      _ = try call("restore", ["Session": last])
    }
    var params = args
    params["Op"] = op
    let raw = try JSONSerialization.data(withJSONObject: params)
    var input = String(decoding: raw, as: UTF8.self).utf8CString
    let result = try input.withUnsafeMutableBufferPointer { bytes -> Data in
      guard let output = RemoteTVCall(bytes.baseAddress) else {
        throw CoreError.transport("无法读取抖音数据")
      }
      defer { RemoteTVRelease(output) }
      return Data(bytes: output, count: strlen(output))
    }
    var reply = try JSONDecoder().decode(Response.self, from: result)
    if op == "logout" || (op == "account" && !reply.logged)
      || (reply.logged && reply.session != last)
    {
      let text = reply.session ?? ""
      if Vault.save(text) {
        last = text
      } else if op == "logout" {
        throw CoreError.transport("钥匙串清除失败，请重试")
      }
    }
    reply.saved = reply.logged && !last.isEmpty && last == reply.session
    reply.session = nil
    if let message = reply.error { throw CoreError.transport(message) }
    return reply
  }
}
