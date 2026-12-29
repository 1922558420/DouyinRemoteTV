import AVFoundation
import SwiftUI
import UIKit

struct PlayerHostView: UIViewRepresentable {
  let screen: AVPlayerLayer?
  func makeUIView(context: Context) -> Surface {
    let view = Surface()
    view.backgroundColor = .black
    return view
  }
  func updateUIView(_ view: Surface, context: Context) { view.show(screen) }
  static func dismantleUIView(_ view: Surface, coordinator: ()) { view.show(nil) }

  final class Surface: UIView {
    private var current: AVPlayerLayer?
    func show(_ incoming: AVPlayerLayer?) {
      guard current !== incoming else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      // A portrait video leaves transparent side bars. Never keep an outgoing
      // frame underneath them, even for a single transition.
      current?.removeFromSuperlayer()
      current = incoming
      if let incoming {
        incoming.frame = bounds
        incoming.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(incoming)
      }
      assert((layer.sublayers ?? []).filter { $0 is AVPlayerLayer }.count <= 1)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      current?.frame = bounds
      CATransaction.commit()
    }
  }
}

struct RemoteView: UIViewRepresentable {
  var send: (RemoteAction) -> Void
  func makeUIView(context: Context) -> Receiver {
    let v = Receiver()
    v.send = send
    return v
  }
  func updateUIView(_ v: Receiver, context: Context) { v.send = send }
  final class Receiver: UIView {
    var send: (RemoteAction) -> Void = { _ in }
    private var hold: Timer?
    private var horizontalKey: UIPress.PressType?
    private var seeking = false
    private var seekTimer: Timer?
    private var lastSwipe = 0.0
    override var canBecomeFocused: Bool { true }
    override init(frame: CGRect) {
      super.init(frame: frame)
      let pan = UIPanGestureRecognizer(target: self, action: #selector(panEnded(_:)))
      pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
      for direction: UISwipeGestureRecognizer.Direction in [.up, .down, .left, .right] {
        let g = UISwipeGestureRecognizer(target: self, action: #selector(swipe(_:)))
        g.direction = direction
        g.allowedTouchTypes = [
          NSNumber(value: UITouch.TouchType.indirect.rawValue),
          NSNumber(value: UITouch.TouchType.direct.rawValue),
        ]
        addGestureRecognizer(g)
        pan.require(toFail: g)
      }
      addGestureRecognizer(pan)
    }
    // Slow drags are often too long for UISwipeGestureRecognizer.
    @objc private func panEnded(_ g: UIPanGestureRecognizer) {
      guard g.state == .ended else { return }
      let delta = g.translation(in: self)
      let x = abs(delta.x)
      let y = abs(delta.y)
      guard max(x, y) >= 48 else { return }
      if y > x * 1.15 {
        navigate(delta.y > 0 ? .down : .up)
      } else if x > y * 1.15 {
        navigate(delta.x > 0 ? .right : .left)
      }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        cancelHold()
        cancelSeek()
      } else {
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
      }
    }
    func cancelHold() {
      hold?.invalidate()
      hold = nil
    }
    private func cancelSeek() {
      seekTimer?.invalidate()
      seekTimer = nil
      horizontalKey = nil
      seeking = false
    }
    private func beginSeek(_ key: UIPress.PressType) {
      guard horizontalKey != key else { return }
      cancelSeek()
      horizontalKey = key
      seekTimer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] timer in
        Task { @MainActor in
          guard let self, self.horizontalKey == key, self.window != nil,
            self.seekTimer === timer
          else {
            timer.invalidate()
            return
          }
          self.seeking = true
          self.send(key == .rightArrow ? .seekForward : .seekBackward)
        }
      }
    }
    private func navigate(_ event: RemoteAction) {
      let now = CACurrentMediaTime()
      guard now - lastSwipe > 0.16 else { return }
      lastSwipe = now
      send(event)
    }
    @objc private func swipe(_ g: UISwipeGestureRecognizer) {
      guard g.state == .ended else { return }
      switch g.direction {
      case .up: navigate(.up)
      case .down: navigate(.down)
      case .left: navigate(.left)
      case .right: navigate(.right)
      default: break
      }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard let key = presses.first?.type else { return }
      switch key {
      case .upArrow: navigate(.up)
      case .downArrow: navigate(.down)
      case .leftArrow, .rightArrow: beginSeek(key)
      case .playPause: send(.toggle)
      case .select:
        cancelHold()
        hold = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: false) { [weak self] _ in
          Task { @MainActor in
            guard let self, self.hold != nil else { return }
            self.hold = nil
            self.send(.options)
          }
        }
      case .menu: break
      default: super.pressesBegan(presses, with: event)
      }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      switch presses.first?.type {
      case .select:
        if hold != nil {
          cancelHold()
          send(.toggle)
        }
      case .menu: send(.back)
      case .leftArrow, .rightArrow:
        guard let key = horizontalKey, key == presses.first?.type else { return }
        let tap = !seeking
        cancelSeek()
        if tap { navigate(key == .rightArrow ? .right : .left) }
      case .upArrow, .downArrow, .playPause: break
      default: super.pressesEnded(presses, with: event)
      }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      cancelHold()
      cancelSeek()
      super.pressesCancelled(presses, with: event)
    }
  }
}
