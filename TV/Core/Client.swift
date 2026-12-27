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
  // Only cookies applicable to HTTPS requests at the API root are eligible.
  static func signInFields(_ items: [HTTPCookie]) -> [String: String]? {
    let allowed: Set<String> = [
      "sessionid", "sessionid_ss", "sid_guard", "sid_tt",
      "uid_tt", "uid_tt_ss", "passport_csrf_token", "passport_csrf_token_default",
      "ttwid", "msToken", "s_v_web_id", "UIFID", "webid", "odin_tt", "IsDouyinActive",
      "sid_ucp_v1", "ssid_ucp_v1", "passport_auth_status", "passport_auth_status_ss",
    ]
    var fields = [String: String]()
    for item in items where allowed.contains(item.name) {
      guard
        ["douyin.com", ".douyin.com", "www.douyin.com", ".www.douyin.com"].contains(
          item.domain.lowercased()),
        item.path == "/", item.expiresDate.map({ $0 > Date() }) ?? true,
        !item.value.isEmpty, item.value.utf8.count <= 4096
      else { continue }
      if fields[item.name] == nil || item.domain == "www.douyin.com" {
        fields[item.name] = item.value
      }
    }
    return fields["sessionid"] != nil || fields["sessionid_ss"] != nil ? fields : nil
  }

  func acceptLogin(_ items: [HTTPCookie]) throws -> Bool {
    guard let fields = Self.signInFields(items) else { return false }
    let data = try JSONSerialization.data(withJSONObject: fields)
    return try call("restore", ["Session": String(decoding: data, as: UTF8.self)]).logged
  }

  private var verified = false
  private var restored = false
  private var last = ""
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
    // Never persist a scan simply because it supplied a cookie. Confirm the
    // account with Douyin first. A temporary outage keeps the last verified copy.
    if op == "logout" || op == "restore" || !reply.logged { verified = false }
    if op == "account" && reply.status == "verified" && reply.logged { verified = true }
    if op == "logout" || (op == "account" && !reply.logged)
      || (verified && reply.logged && reply.session != last)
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
