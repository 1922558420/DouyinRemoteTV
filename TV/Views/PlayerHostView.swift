import AVFoundation
import SwiftUI
import UIKit

struct PlayerHostView: UIViewRepresentable {
  let screen: AVPlayerLayer?
  let ready: Bool
  func makeUIView(context: Context) -> Surface { Surface() }
  func updateUIView(_ view: Surface, context: Context) {
    view.show(screen, ready: ready)
  }
  final class Surface: UIView {
    private var current, previous: AVPlayerLayer?
    func show(_ incoming: AVPlayerLayer?, ready: Bool) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      if current !== incoming {
        if let current, current.isReadyForDisplay, incoming != nil {
          previous?.removeFromSuperlayer()
          previous = current
        } else {
          current?.removeFromSuperlayer()
        }
        current = incoming
        if let incoming {
          incoming.frame = bounds
          layer.addSublayer(incoming)
        }
      }
      // Only reveal the new layer when it has a decoded frame.
      incoming?.opacity = (ready || previous == nil) ? 1 : 0
      if ready || incoming == nil {
        previous?.removeFromSuperlayer()
        previous = nil
      }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      current?.frame = bounds
      previous?.frame = bounds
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
      } else {
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
      }
    }
    func cancelHold() {
      hold?.invalidate()
      hold = nil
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
      case .leftArrow: navigate(.left)
      case .rightArrow: navigate(.right)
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
      case .upArrow, .downArrow, .leftArrow, .rightArrow, .playPause: break
      default: super.pressesEnded(presses, with: event)
      }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      cancelHold()
      super.pressesCancelled(presses, with: event)
    }
  }
}
