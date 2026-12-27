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
  let comments: [Comment]?
  let more: Bool?
  let logged: Bool
  let qr, status, cursor, error, nickname, reason: String?
  var session: String?
  var saved: Bool?
}
enum CoreError: LocalizedError {
  case transport(String)
  var errorDescription: String? {
    switch self {
    case .transport(let s): return s
    }
  }
}
enum Panel: Equatable { case home, account, actions, comments, search, author }
enum RemoteAction { case up, down, left, right, toggle, options, back }
