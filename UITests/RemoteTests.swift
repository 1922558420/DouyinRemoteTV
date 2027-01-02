import XCTest

@MainActor
final class RemoteTests: XCTestCase {
  private func launchGuest(_ app: XCUIApplication) {
    app.launchArguments.append("-UITestDiagnostics")
    app.launch()
    XCTAssertTrue(app.buttons["游客观看"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["添加账号"].exists)
    // Use this test only on a fresh QA simulator.
    XCUIRemote.shared.press(.right)
    XCUIRemote.shared.press(.select)
  }

  private func capture(_ name: String) {
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testPlaybackAndNavigation() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
    launchGuest(app)
    let remote = XCUIRemote.shared
    let clip = app.staticTexts["testClip"]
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
    // A paused seek should not unpause playback.
    remote.press(.select)
    XCTAssertTrue(app.images["paused"].waitForExistence(timeout: 3))
    capture("normal")
    let paused = app.images["paused"]
    func progress() -> Double {
      Double(paused.value as? String ?? "") ?? -1
    }
    remote.press(.left, forDuration: 0.75)
    usleep(350000)
    XCTAssertTrue(paused.exists)
    let start = progress()
    XCTAssertGreaterThanOrEqual(start, 0)
    remote.press(.right, forDuration: 0.75)
    usleep(350000)
    XCTAssertTrue(paused.exists)
    XCTAssertGreaterThan(progress(), start)
    remote.press(.left, forDuration: 0.75)
    usleep(350000)
    XCTAssertEqual(progress(), start, accuracy: 0.06)
    remote.press(.select, forDuration: 0.85)
    XCTAssertTrue(app.buttons["快进 10 秒"].waitForExistence(timeout: 4))
    remote.press(.select)
    XCTAssertTrue(app.staticTexts["播放速度"].waitForExistence(timeout: 4))
    capture("speed")
    for _ in 0..<3 { remote.press(.down) }
    remote.press(.select)
    XCTAssertTrue(paused.waitForExistence(timeout: 4))
    remote.press(.select)
    XCTAssertTrue(play.waitForExistence(timeout: 25))
    XCTAssertEqual(play.value as? String, "1.25")
    print("Seek and actual playback rate passed")
    remote.press(.select)
    remote.press(.select, forDuration: 0.85)
    XCTAssertTrue(app.buttons["音量均衡  ·  开"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["清屏"].exists)
    capture("menu")
    for expected in ["关", "开"] {
      for _ in 0..<3 { remote.press(.down) }
      remote.press(.select)
      XCTAssertTrue(paused.waitForExistence(timeout: 4))
      remote.press(.select, forDuration: 0.85)
      XCTAssertTrue(app.buttons["音量均衡  ·  " + expected].waitForExistence(timeout: 4))
    }
    remote.press(.menu)
    let metadata = app.staticTexts["clip"]
    XCTAssertTrue(metadata.waitForExistence(timeout: 2))
    sleep(5)
    XCTAssertFalse(metadata.exists)
    XCTAssertFalse(paused.exists)
    capture("clean-paused")
    remote.press(.select)
    XCTAssertTrue(metadata.waitForExistence(timeout: 2))
    XCTAssertTrue(play.waitForExistence(timeout: 5))
    sleep(5)
    XCTAssertFalse(metadata.exists)
    capture("clean-playing")
    remote.press(.down)
    XCTAssertTrue(metadata.waitForExistence(timeout: 2))
    XCTAssertNotEqual(first, clip.value as? String)
    XCTAssertTrue(play.waitForExistence(timeout: 25))
    XCTAssertEqual(play.value as? String, "1.25")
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
    remote.press(.right)
    XCTAssertTrue(app.buttons["浏览作者作品"].waitForExistence(timeout: 4))
    XCTAssertTrue(play.waitForExistence(timeout: 12))
    XCTAssertEqual(play.value as? String, "1.25")
    remote.press(.select)
    XCTAssertTrue(app.staticTexts["作者作品"].waitForExistence(timeout: 4))
    XCTAssertTrue(play.waitForExistence(timeout: 12))
    XCTAssertEqual(play.value as? String, "1.25")
    remote.press(.menu)
    XCTAssertTrue(app.buttons["浏览作者作品"].waitForExistence(timeout: 4))
    remote.press(.menu)
    sleep(1)
    remote.press(.left)
    XCTAssertTrue(app.buttons["返回视频"].waitForExistence(timeout: 4))
    XCTAssertTrue(play.waitForExistence(timeout: 12))
    XCTAssertEqual(play.value as? String, "1.25")
    remote.press(.menu)
    sleep(1)
    remote.press(.menu)
    XCTAssertTrue(app.buttons["刷新推荐"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["未登录 · 扫码登录"].exists)
    for label in ["网页登录 · 推荐", "网页推荐 · 管理", "游客推荐", "切回原生推荐"] {
      XCTAssertFalse(app.buttons[label].exists)
    }
    remote.press(.menu)
    sleep(1)
    // While another page is loading the outgoing clip can still be playing.
    // Require a different ID and actual playback, then check the full seen set.
    func nextPlayingClip() -> String? {
      guard let old = clip.value as? String else { return nil }
      remote.press(.down)
      let deadline = Date().addingTimeInterval(30)
      let began = Date()
      var selected: TimeInterval?
      while Date() < deadline {
        usleep(400000)
        if clip.exists, let id = clip.value as? String, !id.isEmpty, id != old {
          if selected == nil { selected = Date().timeIntervalSince(began) }
          if play.exists, clip.value as? String == id {
            print(String(format: "Selection observed %.2fs", selected ?? 0))
            return id
          }
        }
      }
      return nil
    }
    // Cross a typical page boundary and check actual playback, not just feed metadata.
    var ids = Set([first ?? ""])
    for i in 1...34 {
      let began = Date()
      guard let current = nextPlayingClip() else {
        XCTFail("Playback did not start at index \(i)")
        break
      }
      XCTAssertTrue(ids.insert(current).inserted, "Repeated clip at index \(i)")
      print(
        "Playback advanced to item \(i+1)"
          + String(format: " %.2fs", Date().timeIntervalSince(began)))
    }
    // Change direction while new players and their covers are still loading.
    let beforeBurst = clip.value as? String
    for _ in 0..<5 {
      remote.press(.down)
      remote.press(.up)
    }
    remote.press(.down)
    XCTAssertTrue(play.waitForExistence(timeout: 15))
    XCTAssertNotEqual(beforeBurst, clip.value as? String)
    XCTAssertEqual(play.value as? String, "1.25")
    print("Rapid reversals passed")
    app.terminate()
    launchGuest(app)
    XCTAssertTrue(play.waitForExistence(timeout: 60))
    guard let fresh = clip.value as? String else { return XCTFail("No clip on relaunch") }
    XCTAssertEqual(play.value as? String, "1.25")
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

  func testPlaybackModes() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-UITestShortItems"]
    let remote = XCUIRemote.shared
    let clip = app.staticTexts["testClip"]
    let playing = app.staticTexts["position"]
    let paused = app.images["paused"]
    func openModes(current: String) {
      remote.press(.select, forDuration: 0.85)
      XCTAssertTrue(app.buttons["播放模式  ·  " + current].waitForExistence(timeout: 5))
      remote.press(.down)
      remote.press(.select)
      XCTAssertTrue(app.staticTexts["播放模式"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["单条循环"].exists)
      XCTAssertTrue(app.buttons["自动连播"].exists)
    }
    func waitForNext() {
      let old = clip.value as? String
      XCTAssertNotNil(old)
      let deadline = Date().addingTimeInterval(25)
      while Date() < deadline {
        if let id = clip.value as? String, id != old, playing.exists { return }
        usleep(200000)
      }
      XCTFail("No automatic advance after playback ended")
    }
    func checkLoop() {
      let first = clip.value as? String
      let looped = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "已循环"))
        .firstMatch
      XCTAssertTrue(looped.waitForExistence(timeout: 20))
      XCTAssertEqual(first, clip.value as? String)
    }

    launchGuest(app)
    XCTAssertTrue(playing.waitForExistence(timeout: 75))
    checkLoop()
    remote.press(.select)
    XCTAssertTrue(paused.waitForExistence(timeout: 4))
    openModes(current: "单条循环")
    capture("playback-modes")
    remote.press(.down)
    remote.press(.select)
    XCTAssertTrue(paused.waitForExistence(timeout: 4))
    let held = clip.value as? String
    sleep(5)
    XCTAssertFalse(paused.exists)
    XCTAssertEqual(held, clip.value as? String)
    remote.press(.select)
    waitForNext()
    waitForNext()
    print("Loop, pause and two automatic advances passed")
    app.terminate()
    launchGuest(app)
    XCTAssertTrue(playing.waitForExistence(timeout: 75))
    waitForNext()
    openModes(current: "自动连播")
    remote.press(.select)
    checkLoop()
    print("Autoplay after relaunch and switching back to repeat passed")
  }
}
