import Foundation

struct Clip: Decodable, Identifiable {
  let id, Title, Author, UID, Sec, Cover, Avatar: String
  let URLs: [String]
  let Likes, Comments, Duration: Int
  var Liked, Saved, Followed: Bool
}
struct Comment: Decodable {
  let name, text: String
  let likes: Int
}
struct Profile: Decodable {
  let description: String
  let followers, works, likes: Int
}
struct Response: Decodable {
  let profile: Profile?
  let clips: [Clip]?
  let recentIDs: [String]?
  let comments: [Comment]?
  let more: Bool?
  let logged: Bool
  let ttl, retryAfter: Int?
  let qr, status, cursor, error, nickname, reason: String?
  var accountIDs, avatars: [String]?
  var viewer: Viewer?
  var session: String?
  var saved: Bool?
}
enum CoreError: LocalizedError {
  case transport(String)
  case verification(String)
  var errorDescription: String? {
    switch self {
    case .transport(let s), .verification(let s): return s
    }
  }
}
enum PlaybackMode: String, CaseIterable {
  case loop, autoplay
  var title: String { self == .loop ? "单条循环" : "自动连播" }
  var icon: String { self == .loop ? "repeat.1" : "play.square.stack" }
}
enum Panel: Equatable {
  case home, account, actions, speeds, playbackMode, comments, search, author, works
  var blocksPlayback: Bool { self == .account }
}
enum RemoteAction {
  case up, down, left, right, toggle, options, back, seekForward, seekBackward
  case scrub(Double)
}

// Keep only recommendation IDs that reached the screen, never signed URLs or profile data.
struct FeedHistory {
  let slot: String?
  var defaults: UserDefaults = .standard
  private var key: String {
    guard let slot else { return "feed.guest" }
    return slot == "current" ? "feed.member" : "feed.member." + slot
  }
  var seen: [String] { defaults.stringArray(forKey: key) ?? [] }
  func remember(_ id: String) {
    var ids = seen
    if id.isEmpty || ids.last == id { return }
    ids.removeAll { $0 == id }
    ids.append(id)
    defaults.set(Array(ids.suffix(500)), forKey: key)
  }
  func nextRefresh() -> Int {
    let next = defaults.integer(forKey: key + ".index") % 9999 + 1
    defaults.set(next, forKey: key + ".index")
    return next
  }
  func clear() {
    defaults.removeObject(forKey: key)
    defaults.removeObject(forKey: key + ".index")
  }
}
