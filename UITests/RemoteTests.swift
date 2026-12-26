import XCTest

@MainActor
final class RemoteTests: XCTestCase {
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
    let first = clip.value as? String
    XCTAssertNotNil(first)
    XCTAssertNotEqual(first, "7720861201596452137")
    let play = app.staticTexts["position"]
    XCTAssertTrue(play.waitForExistence(timeout: 45))
    print("First video path: " + play.label)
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
    remote.press(.menu)
    sleep(1)
    remote.press(.down)
    sleep(1)
    XCTAssertNotEqual(first, clip.value as? String)
    // Cross a typical page boundary and check actual playback, not just feed metadata.
    var ids = Set([first ?? ""])
    for i in 1...8 {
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
  }
}
