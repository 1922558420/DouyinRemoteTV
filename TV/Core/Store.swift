import SwiftUI
import UIKit

@MainActor
final class Store: ObservableObject {
  let video = PlayerController()
  private let api = Client()
  @Published var clips: [Clip] = []
  @Published var index = 0
  @Published var panel: Panel?
  @Published var mode = "feed"
  @Published var heading = "推荐"
  @Published var logged = false
  @Published var loading = false
  @Published var message = ""
  @Published var failure = ""
  @Published var comments: [Comment] = []
  @Published var commentStatus = ""
  @Published var hasComments = false
  @Published var qr: UIImage?
  @Published var profile: Profile?
  @Published var profileStatus = ""
  @Published var accountText = ""
  @Published var working = false
  @Published var active = true
  @Published var hint = true
  private var commentCursor = ""
  private var query = ""
  private var sec = ""
  private var streamID = UUID()
  private var page = 1
  private var cursor = "0"
  private var empty = 0
  private var more = true
  private var pending = false
  private var lastSkip = -100.0
  private var began = false
  private var toastTask, panelTask, feedTask: Task<Void, Never>?
  var clip: Clip? { clips.indices.contains(index) ? clips[index] : nil }
  func start() {
    guard !began else { return }
    began = true
    video.unavailable = { [weak self] id in
      guard let self, self.clip?.id == id, self.panel == nil, self.active,
        self.clips.indices.contains(self.index + 1), CACurrentMediaTime() - self.lastSkip > 30
      else { return }
      self.lastSkip = CACurrentMediaTime()
      self.move(1)
      self.toast("这条暂时无法播放，已切换下一条")
    }
    Task {
      logged = (try? await api.call("state").logged) ?? false
      if clips.isEmpty && !loading { reset() }
    }
  }
  func toast(_ text: String) {
    toastTask?.cancel()
    message = text
    toastTask = Task {
      try? await Task.sleep(nanoseconds: 2_600_000_000)
      if !Task.isCancelled { message = "" }
    }
  }
  func reset(
    _ stream: String = "feed", title: String = "推荐", keyword: String = "", author: String = ""
  ) {
    open(nil)
    feedTask?.cancel()
    streamID = UUID()
    video.clear()
    clips = []
    index = 0
    mode = stream
    heading = title
    query = keyword
    sec = author
    page = 1
    cursor = "0"
    empty = 0
    more = true
    failure = ""
    pending = false
    loading = false
    load()
  }
  func load() {
    guard more && !loading else { return }
    let id = streamID
    loading = true
    failure = ""
    let op = mode
    let args: [String: Any] = [
      "Page": page, "Cursor": cursor, "Query": query, "Sec": sec,
      "Recent": clips.suffix(20).map(\.id).joined(separator: ","),
    ]
    feedTask = Task {
      do {
        let res = try await api.call(op, args)
        guard streamID == id else { return }
        logged = res.logged
        var known = Set(clips.map(\.id))
        let incoming = (res.clips ?? []).filter { !$0.id.isEmpty && known.insert($0.id).inserted }
        let grew = !incoming.isEmpty
        clips.append(contentsOf: incoming)
        empty = grew ? 0 : empty + 1
        more = res.more == true && empty < 3
        page += 1
        cursor = res.cursor ?? "0"
        loading = false
        if pending && grew {
          index += 1
          pending = false
        }
        if clip != nil { video.update(clips, index) }
        if !grew && !more {
          pending = false
          if clips.isEmpty {
            failure = "暂时没有可播放的视频"
          } else if index == clips.count - 1 {
            toast("暂时没有更多视频")
          }
        }
        if more && (clips.count - index <= 4 || pending) {
          try await Task.sleep(nanoseconds: 1_000_000_000)
          if streamID == id && !loading && clips.count - index <= 4 { load() }
        }
      } catch {
        guard streamID == id && !Task.isCancelled else { return }
        loading = false
        pending = false
        if clips.isEmpty {
          failure = error.localizedDescription
        } else if index == clips.count - 1 {
          toast("加载失败，下滑重试")
        }
      }
    }
  }
  func move(_ delta: Int) {
    hint = false
    if delta < 0 { pending = false }
    if clips.indices.contains(index + delta) {
      index += delta
      if index > 65 {
        clips.removeFirst(25)
        index -= 25
      }
      video.update(clips, index)
      if clips.count - index <= 6 { load() }
    } else if delta > 0 {
      if !more && mode != "feed" {
        toast("已经是最后一条")
        return
      }
      if !more {
        more = true
        empty = 0
      }
      pending = clip != nil
      toast("正在加载下一条")
      load()
    } else {
      toast("已经是第一条")
    }
  }
  func remote(_ action: RemoteAction) {
    guard panel == nil else { return }
    switch action {
    case .back: open(.home)
    case .options: open(clip == nil ? .home : .actions)
    case .toggle:
      if clip != nil {
        video.toggle()
      } else if !loading {
        reset(mode, title: heading, keyword: query, author: sec)
      }
    case .up: move(-1)
    case .down: move(1)
    case .left:
      if clip != nil { open(.author) } else { toast("作者信息不可用") }
    case .right: if clip != nil { open(.comments) }
    }
  }
  func open(_ destination: Panel?) {
    panelTask?.cancel()
    panel = destination
    if destination != nil { pending = false }
    qr = nil
    video.suspend(!active || destination != nil)
    if destination == .author, let x = clip {
      profile = nil
      profileStatus = "正在加载作者资料…"
      panelTask = Task {
        let info = try? await api.call("profile", ["Sec": x.Sec])
        guard !Task.isCancelled else { return }
        profile = info?.profile
        profileStatus = profile == nil ? "暂时无法加载更多资料" : ""
      }
    }
    if destination == .comments {
      comments = []
      commentCursor = "0"
      hasComments = false
      loadComments()
    }
    if destination == .account && !logged { login() }
  }
  func loadComments() {
    guard let x = clip else { return }
    commentStatus = "正在加载评论…"
    hasComments = false
    panelTask = Task {
      do {
        let res = try await api.call("comments", ["ID": x.id, "Cursor": commentCursor])
        guard !Task.isCancelled else { return }
        comments.append(contentsOf: res.comments ?? [])
        hasComments = (res.more == true) && commentCursor != res.cursor
        commentCursor = res.cursor ?? "0"
        commentStatus = comments.isEmpty ? "还没有文字评论" : ""
      } catch { if !Task.isCancelled { commentStatus = error.localizedDescription } }
    }
  }
  func login() {
    panelTask?.cancel()
    accountText = "正在获取登录二维码…"
    qr = nil
    panelTask = Task {
      do {
        let r = try await api.call("qr")
        try Task.checkCancellation()
        let raw = (r.qr ?? "").components(separatedBy: ",").last ?? ""
        guard let b = Data(base64Encoded: raw, options: .ignoreUnknownCharacters),
          let image = UIImage(data: b)
        else {
          accountText = "二维码暂不可用，请刷新"
          return
        }
        qr = image
        accountText = "请用抖音 App 扫码登录"
        for _ in 0..<60 {
          try await Task.sleep(nanoseconds: 2_500_000_000)
          let state = try await api.call("poll")
          if state.logged {
            logged = true
            if !Task.isCancelled {
              reset()
              toast("登录成功")
            }
            return
          }
          try Task.checkCancellation()
          if state.status == "2" || state.status == "3" { accountText = "请在手机上确认登录" }
        }
        accountText = "二维码已过期，请刷新"
        qr = nil
      } catch {
        if !Task.isCancelled {
          accountText = error.localizedDescription
          qr = nil
        }
      }
    }
  }
  func logout() {
    guard !working else { return }
    working = true
    Task {
      defer { working = false }
      do {
        _ = try await api.call("logout")
        logged = false
        reset()
        toast("已退出登录")
      } catch { toast(error.localizedDescription) }
    }
  }
  func interact(_ op: String, _ enabled: Bool) {
    guard let x = clip, !working else { return }
    if !logged {
      open(.account)
      return
    }
    working = true
    Task {
      defer { working = false }
      do {
        _ = try await api.call(op, ["ID": x.id, "Sec": x.Sec, "UID": x.UID, "Enable": enabled])
        for i in clips.indices {
          if op == "follow" && clips[i].Sec == x.Sec { clips[i].Followed = enabled }
          if clips[i].id == x.id {
            if op == "like" { clips[i].Liked = enabled }
            if op == "save" { clips[i].Saved = enabled }
          }
        }
        if panel == .actions { open(nil) }
        toast(enabled ? "操作成功" : "已取消")
      } catch { toast(error.localizedDescription) }
    }
  }
}
