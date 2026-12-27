import XCTest

@MainActor
final class RemoteTests: XCTestCase {
  private func capture(_ name: String) {
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testPlaybackAndNavigation() {
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-recommendations.useWeb", "NO"]
    app.launch()
    let remote = XCUIRemote.shared
    let clip = app.staticTexts["clip"]
    guard clip.waitForExistence(timeout: 55) else {
      XCTFail(
        "Feed did not load: "
          + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))
      return
    }
    let play = app.staticTexts["position"]
    XCTAssertTrue(play.waitForExistence(timeout: 45))
    let first = clip.value as? String
    XCTAssertNotNil(first)
    XCTAssertNotEqual(first, "7720861201596452137")
    print("First video path: " + play.label)
    // Compare the same paused frame before and after selecting the first menu item.
    remote.press(.select)
    XCTAssertTrue(app.images["paused"].waitForExistence(timeout: 3))
    capture("normal")
    remote.press(.select, forDuration: 0.85)
    XCTAssertTrue(app.buttons["清屏"].waitForExistence(timeout: 4))
    capture("menu")
    remote.press(.select)
    sleep(1)
    XCTAssertFalse(app.images["paused"].exists)
    XCTAssertEqual(app.staticTexts.count, 0)
    capture("clean-paused")
    remote.press(.select)
    sleep(1)
    XCTAssertEqual(app.staticTexts.count, 0)
    capture("clean-playing")
    remote.press(.down)
    sleep(2)
    XCTAssertEqual(app.staticTexts.count, 0)
    remote.press(.select, forDuration: 0.85)
    XCTAssertTrue(app.buttons["退出清屏"].waitForExistence(timeout: 4))
    remote.press(.select)
    XCTAssertTrue(clip.waitForExistence(timeout: 4))
    XCTAssertNotEqual(first, clip.value as? String)
    remote.press(.up)
    sleep(1)
    XCTAssertEqual(first, clip.value as? String)
    remote.press(.down)
    sleep(1)
    XCTAssertNotEqual(first, clip.value as? String)
    remote.press(.up)
    sleep(1)
    XCTAssertEqual(first, clip.value as? String)
    remote.press(.select)
    XCTAssertTrue(app.images["paused"].waitForExistence(timeout: 3))
    remote.press(.select)
    sleep(1)
    XCTAssertFalse(app.images["paused"].exists)
    remote.press(.select, forDuration: 0.85)
    XCTAssertTrue(app.buttons["返回播放"].waitForExistence(timeout: 4))
    remote.press(.menu)
    sleep(1)
    remote.press(.left)
    XCTAssertTrue(app.buttons["浏览作者作品"].waitForExistence(timeout: 4))
    remote.press(.menu)
    sleep(1)
    remote.press(.right)
    XCTAssertTrue(app.buttons["返回视频"].waitForExistence(timeout: 4))
    remote.press(.menu)
    sleep(1)
    remote.press(.menu)
    XCTAssertTrue(app.buttons["刷新推荐"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["未登录 · 扫码登录"].exists)
    remote.press(.menu)
    sleep(1)
    // While another page is loading the outgoing clip can still be playing.
    // Require a different ID and actual playback, then check the full seen set.
    func nextPlayingClip() -> String? {
      guard let old = clip.value as? String else { return nil }
      remote.press(.down)
      let deadline = Date().addingTimeInterval(30)
      while Date() < deadline {
        usleep(400000)
        if clip.exists, let id = clip.value as? String, !id.isEmpty, id != old,
          play.exists, clip.value as? String == id
        {
          return id
        }
      }
      return nil
    }
    // Cross a typical page boundary and check actual playback, not just feed metadata.
    var ids = Set([first ?? ""])
    for i in 1...17 {
      guard let current = nextPlayingClip() else {
        XCTFail("Playback did not start at index \(i)")
        break
      }
      XCTAssertTrue(ids.insert(current).inserted, "Repeated clip at index \(i)")
      print("Playback advanced to item \(i+1) " + play.label)
    }
    app.terminate()
    app.launch()
    XCTAssertTrue(play.waitForExistence(timeout: 60))
    guard let fresh = clip.value as? String else { return XCTFail("No clip on relaunch") }
    XCTAssertFalse(ids.contains(fresh), "First clip was already watched")
    print("Relaunch showed an unseen video")
    ids.insert(fresh)
    for i in 1...4 {
      guard let current = nextPlayingClip() else {
        return XCTFail("No new playback after relaunch")
      }
      XCTAssertTrue(ids.insert(current).inserted, "Repeated after relaunch")
      print("Playback after relaunch", i + 1)
    }
  }
}

@MainActor
final class WebFeedTests: XCTestCase {
  func testNativeWebRecommendations() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-recommendations.useWeb", "YES"]
    app.launch()
    let remote = XCUIRemote.shared
    let clip = app.staticTexts["clip"]
    let position = app.staticTexts["position"]
    var seen = Set<String>()
    for i in 0..<10 {
      if i > 0 { remote.press(.down) }
      let end = Date().addingTimeInterval(i == 0 ? 96 : 39)
      var advanced = false
      while Date() < end {
        if clip.exists, position.exists, let id = clip.value as? String, !seen.contains(id) {
          XCTAssertTrue(app.staticTexts["网页推荐"].exists, "Guest fallback is not a web feed")
          seen.insert(id)
          print("Web source, native playback", i + 1)
          advanced = true
          break
        }
        usleep(650000)
      }
      XCTAssertTrue(advanced, "No new playable web recommendation")
      if i == 0 {
        remote.press(.select)
        XCTAssertTrue(app.images["paused"].waitForExistence(timeout: 4))
        remote.press(.select)
      }
    }
    remote.press(.up)
    XCTAssertTrue(position.waitForExistence(timeout: 18))
    remote.press(.menu)
    XCTAssertTrue(app.buttons["网页推荐 · 管理"].waitForExistence(timeout: 5))
    app.terminate()
  }
}
