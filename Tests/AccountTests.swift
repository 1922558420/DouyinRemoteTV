import AVFoundation
import Security
import UIKit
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

@MainActor
final class PlaybackTests: XCTestCase {
  func testMissingFramesWhileAudioAdvances() {
    var frames = FrameWatchdog()
    XCTAssertFalse(frames.frozen(at: 0, received: false))
    XCTAssertFalse(frames.frozen(at: 1, received: true))
    XCTAssertFalse(frames.frozen(at: 3.9, received: false))
    XCTAssertTrue(frames.frozen(at: 4, received: false))
    XCTAssertFalse(frames.frozen(at: 4.1, received: true))
    frames.reset()
    XCTAssertFalse(frames.frozen(at: 40, received: false))
  }

  func testTouchpadAxisAndIntent() {
    let input = RemoteView.Receiver(frame: .zero)
    var actions: [String] = []
    input.send = {
      switch $0 {
      case .scrub(let seconds): actions.append(String(Int(seconds)))
      case .right: actions.append("author")
      case .down: actions.append("next")
      default: XCTFail("Unexpected input")
      }
    }
    input.canScrub = true
    input.handleDrag(CGPoint(x: 180, y: 3), .began)
    input.canScrub = false
    input.handleDrag(CGPoint(x: 90, y: 3), .ended)
    input.handleDrag(.zero, .began)
    input.handleDrag(CGPoint(x: 100, y: 1), .ended)
    XCTAssertEqual(actions, ["10", "-5", "author"])
    let vertical = RemoteView.Receiver(frame: .zero)
    vertical.send = input.send
    vertical.canScrub = true
    vertical.handleDrag(CGPoint(x: 5, y: 75), .began)
    vertical.handleDrag(CGPoint(x: 40, y: 160), .ended)
    XCTAssertEqual(actions.last, "next")
  }

  // Generate a local two-minute timeline without a login, a CDN or a bundled video.
  private func movie(_ url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 128,
      ])
    let source = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let deadline = Date().addingTimeInterval(10)
    for i in 0...120 {
      while !input.isReadyForMoreMediaData {
        guard Date() < deadline else { throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(5))
      }
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, 128, 128, kCVPixelFormatType_32BGRA, nil, &buffer)
      let frame = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(frame, [])
      memset(CVPixelBufferGetBaseAddress(frame), Int32(i * 2), CVPixelBufferGetDataSize(frame))
      CVPixelBufferUnlockBaseAddress(frame, [])
      XCTAssertTrue(
        source.append(frame, withPresentationTime: CMTime(value: Int64(i), timescale: 1)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
  }

  func testResumeAndWorkSelection() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    try await movie(url)
    func item(_ id: String) -> Clip {
      Clip(
        id: id, Title: id, Author: "test", UID: "", Sec: "test", Cover: "", Avatar: "",
        URLs: [url.absoluteString], Likes: 0, Comments: 0, Duration: 120000, Liked: false,
        Saved: false, Followed: false)
    }
    let store = Store()
    defer { store.video.clear() }
    store.clips = [item("previous"), item("root"), item("next")]
    store.index = 1
    store.video.update(store.clips, 1, resumeAt: 65, paused: true)
    func checkPosition(_ target: Double) async throws {
      for _ in 0..<100 {
        if let player = store.video.screen?.player, player.currentItem?.status == .readyToPlay,
          abs(player.currentTime().seconds - target) < 0.3
        {
          return
        }
        try await Task.sleep(for: .milliseconds(50))
      }
      XCTFail("Position did not reach \(target), got \(store.video.position)")
    }
    try await checkPosition(65)
    _ = store.video.seek(by: 10)
    _ = store.video.seek(by: 15)
    _ = store.video.seek(by: -5)
    try await checkPosition(85)
    for source in ["search", "following", "followingPosts"] {
      store.reset(source)
      store.returnToFeed()
      XCTAssertTrue(store.video.paused)
      XCTAssertEqual(store.clip?.id, "root")
      XCTAssertEqual(store.clips.map(\.id), ["previous", "root", "next"])
      try await checkPosition(85)
    }
    store.panel = .works
    store.appendWorks([item("1"), item("2")], next: "page2", hasMore: true)
    XCTAssertTrue(store.worksMore)
    store.appendWorks([item("2")], next: "page2", hasMore: true)
    XCTAssertFalse(store.worksMore)
    XCTAssertEqual(store.works.count, 2)
    store.playWork("2")
    XCTAssertEqual(store.clip?.id, "2")
    XCTAssertEqual(store.mode, "author")
    store.open(.works)
    XCTAssertEqual(store.works.map(\.id), ["1", "2"])
    store.open(nil)
    store.returnToFeed()
    try await checkPosition(85)
    XCTAssertTrue(store.video.paused)
    store.open(.actions)
    XCTAssertTrue(store.video.paused)
    store.open(nil)
    store.video.toggle()
    store.open(.speeds)
    try await Task.sleep(for: .seconds(1))
    XCTAssertGreaterThan(store.video.position, 85.2)
    XCTAssertFalse(Panel.comments.blocksPlayback)
    XCTAssertFalse(Panel.works.blocksPlayback)
  }
}
