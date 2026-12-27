import AVFoundation
import SwiftUI
import UIKit

@MainActor
final class PlayerController: ObservableObject {
  private var player: AVPlayer?
  @Published private(set) var screen: AVPlayerLayer?
  @Published private(set) var hasFrame = false
  var didDisplay: ((String) -> Void)?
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

  var unavailable: ((String) -> Void)?
  private var monitor: Task<Void, Never>?
  private var suspended = false
  private var endToken: NSObjectProtocol?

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
    item.preferredForwardBufferDuration = 4
    let p = AVPlayer(playerItem: item)
    p.isMuted = true
    p.automaticallyWaitsToMinimizeStalling = true
    p.actionAtItemEnd = .none
    return p
  }

  func update(_ clips: [Clip], _ index: Int) {
    guard clips.indices.contains(index) else { return }
    let wanted = clips[index..<min(index + 3, clips.count)]
    let ids = Set(wanted.map(\.id))
    for id in Array(queue.keys) where !ids.contains(id) {
      let p = queue.removeValue(forKey: id)
      p?.pause()
      p?.cancelPendingPrerolls()
      // Keep at most one paused outgoing frame until its successor is visible.
      if p !== player { p?.replaceCurrentItem(with: nil) }
    }
    let first = clips[index]
    if first.id != current?.id {
      player?.pause()
      player?.isMuted = true
      current = first
      paused = false
      progress = 0
      stalledTicks = 0
      play(first, 0)
    }
    for clip in wanted.dropFirst() where queue[clip.id] == nil {
      let p = make(clip, 0)
      p.currentItem?.preferredForwardBufferDuration = 2
      queue[clip.id] = p
      Task { [weak self, weak p] in
        for _ in 0..<80 {
          guard let p, let self, self.queue[clip.id] === p, self.player !== p else { return }
          if p.status == .readyToPlay && p.currentItem?.status == .readyToPlay {
            p.preroll(atRate: 1, completionHandler: { _ in })
            return
          }
          try? await Task.sleep(nanoseconds: 150_000_000)
        }
      }
    }
  }
  func clear() {
    monitor?.cancel()
    if let t = endToken { NotificationCenter.default.removeObserver(t) }
    endToken = nil
    for p in queue.values {
      p.pause()
      p.cancelPendingPrerolls()
      p.replaceCurrentItem(with: nil)
    }
    queue.removeAll()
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
    if flag || paused { player?.pause() } else if !failed { player?.play() }
  }
  func toggle() {
    if failed, let x = current {
      queue[x.id] = nil
      stalledTicks = 0
      play(x, 0)
      return
    }
    paused.toggle()
    suspend(suspended)
  }
  private func play(_ clip: Clip, _ index: Int) {
    monitor?.cancel()
    if let t = endToken { NotificationCenter.default.removeObserver(t) }

    let p = queue[clip.id] ?? make(clip, index)
    queue[clip.id] = p
    p.cancelPendingPrerolls()
    p.isMuted = true
    p.currentItem?.preferredForwardBufferDuration = 6
    routeLabel = clip.URLs[index].hasPrefix("http://127.0.0.1:") ? "本机" : "直连"
    failureReason = ""
    player = p
    hasFrame = false
    screen = AVPlayerLayer(player: p)
    waiting = true
    failed = false
    suspend(suspended)
    endToken = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main
    ) { [weak self, weak p] _ in
      Task { @MainActor in
        guard let self, let p, self.player === p else { return }
        p.seek(to: .zero)
        self.suspend(self.suspended)
      }
    }
    monitor = Task { [weak self, weak p] in
      var stalled = 0
      var lastTime = 0.0
      var alternative: AVPlayer?
      var alternateIndex = index + 1
      var alternateStart = 0
      defer {
        alternative?.pause()
        alternative?.replaceCurrentItem(with: nil)
      }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled, let self, let p, self.player === p else { return }
        if self.paused || self.suspended {
          stalled = 0
          continue
        }
        let duration = p.currentItem?.duration.seconds ?? 0
        let elapsed = p.currentTime().seconds
        let visible = self.screen?.isReadyForDisplay == true
        if visible && !self.hasFrame {
          p.isMuted = false
          self.hasFrame = true
          self.didDisplay?(clip.id)
        }
        let advancing = elapsed.isFinite && abs(elapsed - lastTime) > 0.01
        lastTime = elapsed
        let playing = visible && advancing && p.timeControlStatus == .playing
        self.waiting = !playing
        self.stalledTicks = playing ? 0 : self.stalledTicks + 1
        if duration.isFinite && duration > 0 && elapsed.isFinite {
          self.progress = min(1, max(0, elapsed / duration))
        }
        stalled = playing ? 0 : stalled + 1
        // Keep the first connection alive while the next rendition buffers.
        if playing {
          alternative?.pause()
          alternative = nil
          alternateIndex = index + 1
          continue
        }
        let broken = p.currentItem?.status == .failed || p.status == .failed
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
        if let item = p.currentItem, item.status == .readyToPlay, stalled.isMultiple(of: 4),
          item.loadedTimeRanges.contains(where: {
            let range = $0.timeRangeValue
            return range.start.seconds <= elapsed + 0.05 && range.end.seconds - elapsed > 0.7
          })
        {
          p.playImmediately(atRate: 1)
        }
        if let a = alternative, a.currentItem?.status == .failed || a.status == .failed {
          alternative = nil
          alternateIndex += 1
        }
        // Keep the primary request alive until another address is usable.
        // If a backup also hangs, try the next one without tearing down the layer.
        if let a = alternative, !broken, a.currentItem?.status != .readyToPlay,
          stalled - alternateStart >= 12, alternateIndex + 1 < clip.URLs.count
        {
          a.replaceCurrentItem(with: nil)
          alternative = nil
          alternateIndex += 1
        }
        if (stalled >= 5 || broken) && alternative == nil && alternateIndex < clip.URLs.count {
          let a = self.make(clip, alternateIndex)
          a.currentItem?.preferredForwardBufferDuration = 2
          alternative = a
          alternateStart = stalled
        }
        if let a = alternative, a.currentItem?.status == .readyToPlay || broken {
          p.pause()
          if self.hasFrame && elapsed.isFinite && elapsed > 1 {
            a.seek(to: p.currentTime(), completionHandler: { _ in })
          }
          self.queue[clip.id] = a
          alternative = nil
          self.play(clip, alternateIndex)
          return
        }
      }
    }
  }
}
