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
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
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
    remote.press(.down)
    sleep(1)
    XCTAssertNotEqual(first, clip.value as? String)
    // Cross a typical page boundary and check actual playback, not just feed metadata.
    var ids = Set([first ?? ""])
    for i in 1...17 {
      if i != 1 {
        remote.press(.down)
        sleep(1)
      }
      guard play.waitForExistence(timeout: 30), let current = clip.value as? String else {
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
    for _ in 0..<4 {
      ids.insert(clip.value as? String ?? "")
      remote.press(.down)
      sleep(1)
      XCTAssertTrue(play.waitForExistence(timeout: 30))
      XCTAssertFalse(ids.contains(clip.value as? String ?? ""), "Repeated after relaunch")
    }
  }
}
