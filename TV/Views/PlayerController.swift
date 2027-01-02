import AVFoundation
import SwiftUI
import UIKit

// Only time consecutive missing frames after the output has proven it can
// produce samples. A pause, a seek or ordinary network buffering resets it.
struct FrameWatchdog {
  private var lastFrame: Double?
  mutating func reset() { lastFrame = nil }
  mutating func frozen(at now: Double, received: Bool) -> Bool {
    if received { lastFrame = now }
    guard let lastFrame else { return false }
    return now - lastFrame >= 3
  }
}

@MainActor
final class PlayerController: ObservableObject {
  private var player: AVPlayer?
  static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
  static func label(_ rate: Float) -> String {
    String(format: "%g×", Double(rate))
  }
  @Published private(set) var speed: Float = {
    let stored = UserDefaults.standard.float(forKey: "playback.speed")
    return PlayerController.speeds.contains(stored) ? stored : 1
  }()
  private var seekTarget: Double?
  private var seekSerial = 0
  private var seeking = false
  private var repairs = 0
  var position: Double {
    let t = seekTarget ?? player?.currentTime().seconds ?? 0
    return t.isFinite ? max(0, t) : 0
  }
  func setSpeed(_ rate: Float) {
    guard Self.speeds.contains(rate) else { return }
    speed = rate
    UserDefaults.standard.set(rate, forKey: "playback.speed")
    player?.defaultRate = rate
    if !paused && !suspended && !failed { player?.rate = rate }
  }
  private func clock(_ seconds: Double) -> String {
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
  }
  func seek(by delta: Double) -> String? {
    guard !failed, let p = player, let item = p.currentItem, item.status == .readyToPlay,
      item.duration.seconds.isFinite, item.duration.seconds > 0
    else { return nil }
    let duration = item.duration.seconds
    let origin = seekTarget ?? p.currentTime().seconds
    guard origin.isFinite else { return nil }
    let target = max(0, min(duration - 0.25, origin + delta))
    seekTarget = target
    progress = target / duration
    stalledTicks = 0
    performSeek(p)
    return clock(target) + " / " + clock(duration)
  }

  // Coalesce touch samples while AVFoundation fetches the previous keyframe.
  private func performSeek(_ p: AVPlayer) {
    guard !seeking, let target = seekTarget, let item = p.currentItem else { return }
    seeking = true
    seekSerial += 1
    let serial = seekSerial
    let tolerance = CMTime(seconds: 0.12, preferredTimescale: 600)
    item.seek(
      to: CMTime(seconds: target, preferredTimescale: 600),
      toleranceBefore: tolerance, toleranceAfter: tolerance
    ) { [weak self, weak p] _ in
      Task { @MainActor in
        guard let self, let p, self.player === p, self.seekSerial == serial else { return }
        self.seeking = false
        if self.seekTarget != target {
          self.performSeek(p)
          return
        }
        self.seekTarget = nil
        if let duration = p.currentItem?.duration.seconds, duration.isFinite && duration > 0 {
          self.progress = min(1, self.position / duration)
        }
        self.suspend(self.suspended)
      }
    }
  }
  @Published private(set) var screen: AVPlayerLayer?
  @Published private(set) var hasFrame = false
  #if DEBUG && targetEnvironment(simulator)
    private var selectedAt = 0.0
    private var initialState = ""
    var actualRate: Float { player?.rate ?? 0 }
  #endif
  var didDisplay: ((String) -> Void)?
  var advanceAtEnd: ((String) -> Bool)?
  private var stalledTicks = 0
  @Published var waiting = false
  @Published var failed = false
  @Published var paused = false
  @Published var progress = 0.0
  @Published private(set) var failureReason = ""
  @Published private(set) var routeLabel = ""

  private func reason(_ p: AVPlayer, clip: Clip) -> String {
    var result: [String] = []
    for entry in clip.URLs {
      guard let url = URL(string: entry), url.host == "127.0.0.1" else { continue }
      var path = url.path.utf8CString
      let note = path.withUnsafeMutableBufferPointer { ptr -> String in
        guard let output = RemoteTVStatus(ptr.baseAddress) else { return "" }
        defer { RemoteTVRelease(output) }
        return String(cString: output)
      }
      if !note.isEmpty && !result.contains(note) { result.append(note) }
    }
    if let err = (p.currentItem?.error ?? p.error) as NSError? {
      result.append("AV \(err.code)")
      if let detail = err.userInfo[NSUnderlyingErrorKey] as? NSError {
        result.append(String(detail.code))
      }
    }
    return result.isEmpty ? "连接超时" : result.joined(separator: " · ")
  }
  private var queue: [String: AVPlayer] = [:]
  private var current: Clip?
  private var preparedIndex: [String: Int] = [:]
  private var standby: [String: AVPlayer] = [:]
  private var output: AVPlayerItemVideoOutput?
  private func detachVideo() {
    frameObservation = nil
    screen?.player = nil
    if let output, let item = player?.currentItem { item.remove(output) }
    output = nil
  }
  private var frameObservation: NSKeyValueObservation?

  private func discard(_ candidate: AVPlayer?) {
    candidate?.isMuted = true
    candidate?.pause()
    candidate?.cancelPendingPrerolls()
    candidate?.currentItem?.cancelPendingSeeks()
    candidate?.currentItem?.asset.cancelLoading()
    candidate?.replaceCurrentItem(with: nil)
  }

  private func buffered(_ p: AVPlayer) -> Bool {
    guard let item = p.currentItem, item.status == .readyToPlay else { return false }
    let at = p.currentTime().seconds
    return item.isPlaybackLikelyToKeepUp
      || item.loadedTimeRanges.contains {
        let range = $0.timeRangeValue
        return range.start.seconds <= at + 0.05 && range.end.seconds - at >= 0.35
      }
  }

  private func showFrame(_ layer: AVPlayerLayer, clip: Clip) {
    guard screen === layer, layer.isReadyForDisplay, !hasFrame, !failed else { return }
    hasFrame = true
    player?.isMuted = false
    didDisplay?(clip.id)
    #if DEBUG && targetEnvironment(simulator)
      routeLabel +=
        " " + initialState + String(format: " 首帧%.2fs", CACurrentMediaTime() - selectedAt)
    #endif
  }

  var unavailable: ((String) -> Void)?
  private var monitor: Task<Void, Never>?
  private var suspended = false
  private var endToken: NSObjectProtocol?
  private var presentationID = UUID()

  private func make(_ clip: Clip, _ index: Int) -> AVPlayer {
    guard let url = URL(string: clip.URLs[index]) else { return AVPlayer() }
    let headers = [
      "User-Agent":
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
      "Referer": "https://www.douyin.com/", "Origin": "https://www.douyin.com",
    ]
    let asset =
      url.host == "127.0.0.1"
      ? AVURLAsset(url: url)
      : AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    let item = AVPlayerItem(asset: asset)
    #if DEBUG && targetEnvironment(simulator)
      // Exercise real end-of-item notifications even for long recommendations.
      if ProcessInfo.processInfo.arguments.contains("-UITestShortItems") {
        item.forwardPlaybackEndTime = CMTime(seconds: 4, preferredTimescale: 600)
      }
    #endif
    item.preferredForwardBufferDuration = 4
    item.audioTimePitchAlgorithm = .timeDomain
    let p = AVPlayer(playerItem: item)
    p.defaultRate = speed
    p.isMuted = true
    // Discover the track alongside buffering. Keep the first samples quiet
    // until the audio mix is installed, even if video is ready first.
    p.volume = 0
    Task { @MainActor [weak p, weak item] in
      let track = try? await asset.loadTracks(withMediaType: .audio).first
      guard let p, let item, p.currentItem === item else { return }
      if let track { item.audioMix = TVLevelingMix(track) }
      p.volume = 1
    }
    p.automaticallyWaitsToMinimizeStalling = true
    p.actionAtItemEnd = .pause
    return p
  }

  func update(_ clips: [Clip], _ index: Int, resumeAt: Double = 0, paused: Bool = false) {
    guard clips.indices.contains(index) else { return }
    if clips[index].id != current?.id { detachVideo() }
    let wanted = clips[index..<min(index + 3, clips.count)]
    let ids = Set(wanted.map(\.id))
    for id in Array(queue.keys) where !ids.contains(id) {
      let p = queue.removeValue(forKey: id)
      preparedIndex[id] = nil
      discard(standby.removeValue(forKey: id))
      discard(p)
    }
    let first = clips[index]
    if first.id != current?.id {
      #if DEBUG && targetEnvironment(simulator)
        selectedAt = CACurrentMediaTime()
        initialState = queue[first.id].map { buffered($0) ? "已缓冲" : "预载中" } ?? "冷启动"
      #endif
      player?.pause()
      player?.isMuted = true
      current = first
      self.paused = paused
      repairs = 0
      progress = 0
      stalledTicks = 0
      play(first, preparedIndex.removeValue(forKey: first.id) ?? 0, resumeAt: resumeAt)
    }
    for clip in wanted.dropFirst() where queue[clip.id] == nil {
      prepare(clip, index: 0)
    }
  }
  private func prepare(_ clip: Clip, index: Int) {
    let p = make(clip, index)
    p.currentItem?.preferredForwardBufferDuration = 2
    queue[clip.id] = p
    preparedIndex[clip.id] = index
    Task { [weak self, weak p] in
      var prerollStarted = false
      for tick in 0..<80 {
        guard let p, let self, self.queue[clip.id] === p, self.player !== p else { return }
        let broken = p.status == .failed || p.currentItem?.status == .failed
        if !broken && !prerollStarted && p.status == .readyToPlay
          && p.currentItem?.status == .readyToPlay
        {
          prerollStarted = true
          p.preroll(atRate: self.speed, completionHandler: { _ in })
        }
        if self.buffered(p) && !broken {
          self.discard(self.standby.removeValue(forKey: clip.id))
          return
        }
        // Race one backup only for a slow preload. The foreground monitor takes
        // over the very same request if the user swipes before it finishes.
        if index + 1 < clip.URLs.count {
          if broken && self.standby[clip.id] == nil {
            self.discard(p)
            self.prepare(clip, index: index + 1)
            return
          }
          if tick == 7 {
            let backup = self.make(clip, index + 1)
            backup.currentItem?.preferredForwardBufferDuration = 2
            self.standby[clip.id] = backup
          }
          if let backup = self.standby[clip.id] {
            if broken || self.buffered(backup) {
              self.discard(p)
              self.queue[clip.id] = self.standby.removeValue(forKey: clip.id)
              self.preparedIndex[clip.id] = index + 1
              if backup.status == .readyToPlay && backup.currentItem?.status == .readyToPlay {
                backup.preroll(atRate: self.speed, completionHandler: { _ in })
              }
              return
            }
            if backup.status == .failed || backup.currentItem?.status == .failed {
              self.discard(self.standby.removeValue(forKey: clip.id))
            }
          }
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
      }
    }
  }
  func clear() {
    monitor?.cancel()
    if let t = endToken { NotificationCenter.default.removeObserver(t) }
    endToken = nil
    detachVideo()
    for p in standby.values { discard(p) }
    standby.removeAll()
    if let player, !queue.values.contains(where: { $0 === player }) { discard(player) }
    for p in queue.values { discard(p) }
    seeking = false
    queue.removeAll()
    preparedIndex.removeAll()
    seekSerial += 1
    seekTarget = nil
    player = nil
    screen = nil
    hasFrame = false
    current = nil
    UIApplication.shared.isIdleTimerDisabled = false
    progress = 0
    paused = false
    failed = false
    waiting = false
  }
  func suspend(_ flag: Bool) {
    suspended = flag
    UIApplication.shared.isIdleTimerDisabled = !flag && !paused && current != nil
    if flag || paused {
      player?.pause()
    } else if !failed {
      player?.defaultRate = speed
      player?.play()
    }
  }
  func toggle() {
    if failed, let x = current {
      let resumeAt = position
      queue[x.id] = nil
      stalledTicks = 0
      paused = false
      repairs = 0
      play(x, 0, resumeAt: resumeAt)
      return
    }
    paused.toggle()
    suspend(suspended)
  }
  private func play(_ clip: Clip, _ index: Int, resumeAt: Double = 0) {
    monitor?.cancel()
    if let t = endToken { NotificationCenter.default.removeObserver(t) }

    seekSerial += 1
    seeking = false
    seekTarget = nil
    detachVideo()
    let p = queue[clip.id] ?? make(clip, index)
    if let player, player !== p, !queue.values.contains(where: { $0 === player }) {
      discard(player)
    }
    queue[clip.id] = p
    p.cancelPendingPrerolls()
    p.isMuted = true
    p.defaultRate = speed
    p.currentItem?.preferredForwardBufferDuration = 2
    routeLabel = clip.URLs[index].hasPrefix("http://127.0.0.1:") ? "本机" : "直连"
    failureReason = ""
    player = p
    hasFrame = false
    // Monitor just the foreground decoder. The audio clock and layer readiness
    // can both remain healthy after video frames stop arriving.
    let frames = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    p.currentItem?.add(frames)
    output = frames
    let layer = AVPlayerLayer(player: p)
    screen = layer
    waiting = true
    failed = false
    frameObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) {
      [weak self] layer, _ in
      Task { @MainActor [weak layer] in
        if let layer { self?.showFrame(layer, clip: clip) }
      }
    }
    if resumeAt.isFinite && resumeAt > 0 {
      seekTarget = resumeAt
      performSeek(p)
    }
    suspend(suspended)
    if seekTarget == nil && !paused && !suspended && buffered(p) {
      p.playImmediately(atRate: speed)
    }
    let presentation = UUID()
    presentationID = presentation
    endToken = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main
    ) { [weak self, weak p] _ in
      Task { @MainActor in
        // A quick swipe can reuse an AVPlayer with a different presentation.
        guard let self, let p, self.presentationID == presentation, self.player === p,
          self.seekTarget == nil, !self.failed
        else { return }
        if !self.paused && !self.suspended && self.advanceAtEnd?(clip.id) == true {
          guard self.presentationID == presentation else { return }
          // The next page is still loading, or this was the last result.
          // Stay paused and ready for manual replay until a new item arrives.
          self.paused = true
          self.waiting = false
        }
        #if DEBUG && targetEnvironment(simulator)
          if !self.paused && !self.suspended && !self.routeLabel.hasSuffix("已循环") {
            self.routeLabel += " 已循环"
          }
        #endif
        self.progress = 0
        self.stalledTicks = 0
        p.seek(to: .zero)
        self.suspend(self.suspended)
      }
    }
    monitor = Task { [weak self, weak p] in
      var stalled = 0
      var lastTime = 0.0
      var framesSeen = FrameWatchdog()
      var lastSeek = self?.seekSerial
      var seekTicks = 0
      var alternative = self?.standby.removeValue(forKey: clip.id)
      var alternateIndex = index + 1
      var alternateStart = 0
      defer {
        alternative?.pause()
        alternative?.replaceCurrentItem(with: nil)
      }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled, let self, let p, self.player === p else { return }
        if self.suspended || (self.paused && self.seekTarget == nil) {
          framesSeen.reset()
          stalled = 0
          continue
        }
        if lastSeek != self.seekSerial {
          lastSeek = self.seekSerial
          framesSeen.reset()
          seekTicks = 0
          stalled = 0
        }
        if self.seekTarget != nil && seekTicks < 16 {
          seekTicks += 1
          framesSeen.reset()
          stalled = 0
          continue
        }
        let duration = p.currentItem?.duration.seconds ?? 0
        let elapsed = p.currentTime().seconds
        let visible = self.screen?.isReadyForDisplay == true
        if visible && !self.hasFrame, let layer = self.screen { self.showFrame(layer, clip: clip) }
        let advancing = elapsed.isFinite && abs(elapsed - lastTime) > 0.01
        lastTime = elapsed
        let now = CACurrentMediaTime()
        let running =
          visible && advancing && p.timeControlStatus == .playing && self.seekTarget == nil
        var frozen = false
        if running {
          let at = p.currentTime()
          let received =
            frames.hasNewPixelBuffer(forItemTime: at)
            && frames.copyPixelBuffer(forItemTime: at, itemTimeForDisplay: nil) != nil
          frozen = framesSeen.frozen(at: now, received: received)
        } else {
          framesSeen.reset()
        }
        let playing = running && !frozen
        self.waiting = !playing
        self.stalledTicks = playing ? 0 : self.stalledTicks + 1
        if self.seekTarget == nil && duration.isFinite && duration > 0 && elapsed.isFinite {
          self.progress = min(1, max(0, elapsed / duration))
        }
        stalled = playing ? 0 : stalled + 1
        // Keep the first connection alive while the next rendition buffers.
        if playing {
          if p.currentItem?.preferredForwardBufferDuration == 2 {
            p.currentItem?.preferredForwardBufferDuration = duration >= 90 ? 16 : 7
          }
          self.discard(alternative)
          alternative = nil
          alternateIndex = index + 1
          continue
        }
        let broken = p.currentItem?.status == .failed || p.status == .failed
        // Give an interrupted transfer or a wedged decoder one fresh item,
        // even if there is only one URL. Keep the original timeout budget.
        if self.repairs == 0
          && (frozen || (stalled >= 10 && self.progress > 0)
            || (broken && self.progress > 0 && alternateIndex >= clip.URLs.count))
        {
          self.repairs += 1
          let resume = self.position
          self.queue[clip.id] = nil
          self.play(clip, index, resumeAt: resume)
          return
        }
        // Allow more time for a mid-video stall than an initial load. Never
        // reset this budget just because another URL for the same clip starts.
        let limit = self.progress > 0 ? 48 : 36
        if self.stalledTicks >= limit || (broken && alternateIndex >= clip.URLs.count) {
          p.pause()
          self.queue[clip.id] = nil
          self.waiting = false
          self.failureReason = self.reason(p, clip: clip)
          self.failed = true
          self.unavailable?(clip.id)
          return
        }
        if !self.paused && (stalled == 1 || stalled.isMultiple(of: 4)) && self.buffered(p)
          && self.seekTarget == nil
        {
          p.playImmediately(atRate: self.speed)
        }
        if let a = alternative, a.currentItem?.status == .failed || a.status == .failed {
          self.discard(a)
          alternative = nil
          alternateIndex += 1
        }
        // Keep the primary request alive until another address is usable.
        // If a backup also hangs, try the next one without tearing down the layer.
        if let a = alternative, !broken, !self.buffered(a),
          stalled - alternateStart >= 8, alternateIndex + 1 < clip.URLs.count
        {
          self.discard(a)
          alternative = nil
          alternateIndex += 1
        }
        if (stalled >= (self.hasFrame ? 5 : 3) || broken) && alternative == nil
          && alternateIndex < clip.URLs.count
        {
          let a = self.make(clip, alternateIndex)
          a.currentItem?.preferredForwardBufferDuration = 2
          alternative = a
          alternateStart = stalled
        }
        if let a = alternative, self.buffered(a) || broken {
          p.pause()
          let resumeAt = self.position
          self.queue[clip.id] = a
          alternative = nil
          self.play(clip, alternateIndex, resumeAt: resumeAt)
          return
        }
      }
    }
  }
}
