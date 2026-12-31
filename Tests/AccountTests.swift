import Security
import XCTest

@testable import DouyinRemoteTV

final class AccountTests: XCTestCase {
  func testSelectGuestAndRestoreSlots() async throws {
    let vault = Vault(service: "tv.livingroom.tests." + UUID().uuidString)
    for id in ["A", "B"] {
      let card = Viewer(id: id, name: "测试" + id, avatars: [], expired: false)
      let entry = SavedLogin(
        viewer: card, identities: ["uid:" + id], session: "{\"sessionid\":\"fixture-" + id + "\"}")
      XCTAssertTrue(vault.save(entry))
    }
    defer {
      try? vault.remove("A")
      try? vault.remove("B")
    }
    let client = Client(vault: vault)
    let profiles = try await client.profiles()
    XCTAssertEqual(profiles.map(\.id), ["A", "B"])
    for slot: String? in ["B", nil, "A", nil, "B"] {
      try await client.activate(slot)
      let state = try await client.call("state")
      XCTAssertEqual(state.logged, slot != nil)
      XCTAssertNil(state.session)
    }
    try await client.remove("B")
    let loggedOut = try await client.call("state")
    XCTAssertFalse(loggedOut.logged)
    try await client.activate("A")
    let restored = try await client.call("state")
    XCTAssertTrue(restored.logged)
    try await client.activate(nil)
  }
  func testSeparateLogins() throws {
    let store = Vault(service: "tv.livingroom.tests." + UUID().uuidString)
    let old = Data(#"{"sessionid":"test-a"}"#.utf8)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: store.service, kSecAttrAccount as String: "current",
      kSecValueData as String: old,
    ]
    XCTAssertEqual(SecItemAdd(query as CFDictionary, nil), errSecSuccess)
    defer { try? store.remove("current") }
    let a = try SavedLogin.verified(
      in: store.load(), selected: "current", ids: ["uid:1"], name: "测试",
      avatars: ["https://p3.douyinpic.com/avatarA"], session: "a")
    XCTAssertEqual(a.viewer.id, "current")
    XCTAssertTrue(store.save(a))
    let b = try SavedLogin.verified(
      in: store.load(), selected: nil, ids: ["uid:2"], name: "测试",
      avatars: ["https://p3.douyinpic.com/avatarB"], session: "b")
    defer { try? store.remove(b.viewer.id) }
    XCTAssertTrue(store.save(b))
    XCTAssertNotEqual(a.viewer.id, b.viewer.id)
    XCTAssertEqual(try store.load().count, 2)
    let update = try SavedLogin.verified(
      in: store.load(), selected: nil, ids: ["uid:2"], name: "更新",
      avatars: nil, session: "b2")
    XCTAssertEqual(update.viewer.id, b.viewer.id)
    XCTAssertEqual(update.viewer.avatars, b.viewer.avatars)
    XCTAssertTrue(store.save(update))
    XCTAssertThrowsError(
      try SavedLogin.verified(
        in: store.load(), selected: a.viewer.id,
        ids: ["uid:2"], name: "错误", avatars: nil, session: "wrong"))
    let suite = "tv.livingroom.tests." + UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let h1 = FeedHistory(slot: a.viewer.id, defaults: prefs)
    let h2 = FeedHistory(slot: b.viewer.id, defaults: prefs)
    h1.remember("1")
    h2.remember("2")
    XCTAssertEqual(h1.seen, ["1"])
    XCTAssertEqual(h2.seen, ["2"])
    XCTAssertEqual(FeedHistory(slot: nil, defaults: prefs).seen, [])
    try store.remove(a.viewer.id)
    XCTAssertEqual(try store.load().count, 1)
    XCTAssertEqual(try store.load()[b.viewer.id]?.session, "b2")
  }
}
