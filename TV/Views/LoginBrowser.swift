import SwiftUI
import UIKit

// Mounted only while the user is signing in.
struct WebsiteSurface: UIViewRepresentable {
  let surface: UIView
  func makeUIView(context: Context) -> UIView { surface }
  func updateUIView(_ view: UIView, context: Context) {}
}

@MainActor
final class LoginBrowser {
  let surface: UIView
  init?() {
    guard let view = CreateBrowser() else { return nil }
    surface = view
  }
  func stop() { BrowserStop(surface) }
  func showLogin() {
    BrowserOpen(surface, URL(string: "https://www.douyin.com/login_page")!)
  }

  // Hand off only the first-party session created by this scan. Nothing from
  // the website is exposed to SwiftUI, the media server or diagnostic logs.
  func finishIfReady(using client: Client) async throws -> Bool {
    let items: [HTTPCookie] = await withCheckedContinuation { continuation in
      BrowserSession(surface) { continuation.resume(returning: $0) }
    }
    try Task.checkCancellation()
    return try await client.acceptLogin(items)
  }
}
