import Foundation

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

  private let vault: Vault
  init(vault: Vault = Vault()) { self.vault = vault }
  private var verified = false
  private var selected: String?
  private var entries = [String: SavedLogin]()
  private var loaded = false

  func profiles() throws -> [Viewer] {
    if !loaded {
      entries = try vault.load()
      loaded = true
    }
    return entries.values.map(\.viewer).sorted { $0.id < $1.id }
  }

  func activate(_ slot: String?) throws {
    try Task.checkCancellation()
    if slot != nil { _ = try profiles() }
    let login = slot.flatMap { entries[$0] }
    if slot != nil && (login == nil || login?.session.isEmpty == true) {
      throw CoreError.transport("登录已失效，请重新扫码")
    }
    selected = slot
    verified = false
    _ = try call("restore", ["Session": login?.session ?? ""])
  }

  func remove(_ slot: String) throws {
    try Task.checkCancellation()
    try vault.remove(slot)
    entries[slot] = nil
    if selected == slot {
      selected = nil
      verified = false
      _ = try call("logout")
    }
  }

  func call(_ op: String, _ args: [String: Any] = [:]) throws -> Response {
    try Task.checkCancellation()
    var params = args
    if op == "account" {
      _ = try profiles()
      params["IncludeAvatar"] = true
    }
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
    try Task.checkCancellation()
    if op == "logout" || op == "restore" || !reply.logged { verified = false }
    if let message = reply.error {
      if reply.status == "verification" { throw CoreError.verification(message) }
      throw CoreError.transport(message)
    }
    if op == "account", reply.status == "verified", reply.logged {
      let login = try SavedLogin.verified(
        in: entries, selected: selected,
        ids: reply.accountIDs ?? [], name: reply.nickname, avatars: reply.avatars,
        session: reply.session ?? "")
      verified = true
      selected = login.viewer.id
      entries[login.viewer.id] = login
      reply.saved = vault.save(login)
      reply.viewer = login.viewer
    } else if op == "account", !reply.logged {
      if let slot = selected, var login = entries[slot] {
        login.session = ""
        login.viewer.expired = true
        entries[slot] = login
        _ = vault.save(login)
      }
      selected = nil
    } else if verified, let slot = selected, var login = entries[slot],
      let text = reply.session, !text.isEmpty, text != login.session
    {
      login.session = text
      if vault.save(login) { entries[slot] = login }
    }
    reply.session = nil
    reply.accountIDs = nil
    reply.avatars = nil
    return reply
  }
}
