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
  enum Account {
    case guest, requesting, waiting, scanned, confirmed, verifying, checking, verified, unknown,
      failed
  }
  @Published private(set) var account: Account = .guest
  @Published private(set) var nickname = ""
  @Published private(set) var sessionSaved = false
  private var accountTask: Task<Void, Never>?
  var logged: Bool { account == .verified || account == .unknown || account == .checking }
  var accountLabel: String {
    switch account {
    case .verified: return nickname.isEmpty ? "已登录 · 管理账号" : "已登录 · " + nickname
    case .checking: return "正在验证登录状态…"
    case .unknown: return "账号待验证"
    case .failed: return "未登录 · 重新扫码"
    default: return "未登录 · 扫码登录"
    }
  }
  @Published var loading = false
  @Published private(set) var loadingText = "正在加载视频…"
  private var recommendations: Bool { mode == "feed" || mode == "guest" || mode == "web" }
  @Published private(set) var browser: WebRecommendations?
  @Published private(set) var webText = ""
  @Published private(set) var webState = "网页登录状态待确认"
  var prefersWeb: Bool { UserDefaults.standard.bool(forKey: WebRecommendations.preference) }
  func refreshHome(keepPanel: Bool = false) {
    if prefersWeb { startWebFeed(keepPanel: keepPanel) } else { reset(keepPanel: keepPanel) }
  }
  func startWebFeed(keepPanel: Bool = false, returnedFromLogin: Bool = false) {
    let current = panel == .webLogin ? browser : nil
    guard let source = current ?? WebRecommendations() else {
      UserDefaults.standard.set(false, forKey: WebRecommendations.preference)
      toast("这台设备不支持网页登录，已恢复原生推荐")
      reset(keepPanel: keepPanel)
      return
    }
    UserDefaults.standard.set(true, forKey: WebRecommendations.preference)
    if current == nil {
      browser?.stop()
      browser = source
      webState = "网页登录状态待确认"
    }
    // Let the official redirect finish in the same view. Starting a second
    // navigation here can interrupt session setup or discard a loaded feed.
    if !returnedFromLogin || current == nil { source.start() }
    reset("web", title: "网页推荐", keepPanel: keepPanel, discard: mode != "web")
  }
  func nativeFeed() {
    UserDefaults.standard.set(false, forKey: WebRecommendations.preference)
    reset(discard: mode == "web")
  }
  func openWebsite() {
    guard let source = WebRecommendations() else {
      toast("当前系统不支持内置浏览器，请使用原生推荐")
      return
    }
    feedTask?.cancel()
    streamID = UUID()
    loading = false
    open(.webLogin)
    browser?.stop()
    browser = source
    webText = "正在打开抖音官方登录页…"
    source.showLogin()
    webState = "网页登录状态待确认"
    panelTask = Task {
      for _ in 0..<150 {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, panel == .webLogin else { return }
        let status = await source.loginStatus()
        guard !Task.isCancelled, panel == .webLogin else { return }
        switch status {
        case "ready":
          webText = "请用抖音扫码并在手机上确认"
        case "scanned":
          webText = "已扫码，请在手机上确认"
        case "expired": webText = "二维码已过期，请重新打开网页登录"
        case "returned":
          webState = "官网已返回，等待核对网页登录"
          startWebFeed(returnedFromLogin: true)
          toast("官网已返回，正在获取网页推荐…")
          return
        default: break
        }
      }
      if !Task.isCancelled { webText = "等待超时，请返回后重新打开" }
    }
  }
  func leaveWebsite() {
    open(.web)
    if prefersWeb {
      startWebFeed(keepPanel: true)
    } else if clip == nil {
      reset(keepPanel: true)
    } else {
      browser?.stop()
      browser = nil
    }
  }
  func clearWebsite() {
    guard !working else { return }
    working = true
    browser?.stop()
    browser = nil
    WebRecommendations.history.clear()
    webState = "已切回原生推荐"
    UserDefaults.standard.set(false, forKey: WebRecommendations.preference)
    reset(discard: true)
    Task {
      let ok: Bool = await withCheckedContinuation { result in
        // Load the optional framework even if the browser has not been opened this launch.
        WebRecommendations()?.stop()
        BrowserClear { value in result.resume(returning: value) }
      }
      working = false
      toast(ok ? "已清除本机网页登录数据" : "无法清除网页数据，请稍后重试")
    }
  }
  func watchGuest() {
    if !logged && mode != "web" && recommendations && (clip != nil || loading) {
      open(nil)
    } else {
      reset("guest", title: "游客推荐", discard: mode == "web")
    }
  }
  @Published var message = ""
  @Published var failure = ""
  @Published var comments: [Comment] = []
  @Published var commentStatus = ""
  @Published var hasComments = false
  @Published var qr: UIImage?
  @Published private(set) var canCheckLogin = false
  func checkLoginNow() {
    guard panel == .account, account == .waiting, canCheckLogin else { return }
    canCheckLogin = false
    accountText = "正在核对手机确认结果…"
  }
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
  @Published private(set) var pending = false
  private var consecutiveSkips = 0
  private var began = false
  private var toastTask, panelTask, feedTask: Task<Void, Never>?
  var clip: Clip? { clips.indices.contains(index) ? clips[index] : nil }
  func start() {
    guard !began else { return }
    began = true
    video.didDisplay = { [weak self] id in
      guard let self, self.clip?.id == id else { return }
      self.consecutiveSkips = 0
      guard self.recommendations else { return }
      FeedHistory(signedIn: self.mode == "feed" && self.logged, web: self.mode == "web").remember(
        id)
    }
    video.unavailable = { [weak self] id in
      guard let self, self.clip?.id == id, self.panel == nil, self.active,
        self.consecutiveSkips < 2
      else { return }
      self.consecutiveSkips += 1
      if self.clips.indices.contains(self.index + 1) {
        self.move(1)
        self.toast("这条暂时无法播放，已切换下一条")
      } else if self.recommendations {
        self.move(1)
      }
    }
    Task {
      let restored = (try? await api.call("state").logged) == true
      if restored && account == .guest { verifyAccount() }
      if !restored { FeedHistory(signedIn: true).clear() }
      if clips.isEmpty && !loading && panel != .webLogin { refreshHome(keepPanel: panel != nil) }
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
    _ stream: String = "feed", title: String = "推荐", keyword: String = "", author: String = "",
    keepPanel: Bool = false, discard: Bool = false
  ) {
    if !keepPanel { open(nil) }
    feedTask?.cancel()
    streamID = UUID()
    // Do not tear down playback while a replacement page is still in flight.
    let replacing =
      !discard && clip != nil && recommendations && mode != "web"
      && (stream == "feed" || stream == "guest")
    if !replacing {
      video.clear()
      clips = []
      index = 0
    }
    if stream != "web" {
      browser?.stop()
      browser = nil
    }
    mode = stream
    heading = title
    query = keyword
    sec = author
    page = 1
    cursor = "0"
    empty = 0
    more = true
    failure = ""
    consecutiveSkips = 0
    pending = false
    loading = false
    if replacing && !keepPanel { toast("正在刷新推荐…") }
    load(replacing: replacing)
  }

  // Wait outside the Go bridge so account and remote commands can run between attempts.
  private func requestPage(_ op: String, _ args: [String: Any]) async throws -> Response {
    if op == "web" {
      guard let source = browser else { throw CoreError.transport("请在首页刷新网页推荐") }
      let result: Response
      do {
        result = try await source.next(
          api: api, excluding: Set(clips.map(\.id)).union(WebRecommendations.history.seen))
      } catch {
        try Task.checkCancellation()
        guard browser === source, clips.isEmpty || pending else { throw error }
        // Keep web sign-in and the preference for the next explicit refresh.
        // Don't silently label a public feed as personalized.
        loadingText = "网页暂时不可用，正在加载游客推荐…"
        if pending { toast(loadingText) }
        let fallback = try await requestPage("guest", args)
        try Task.checkCancellation()
        // Up or Menu cancels a pending switch while the public feed is loading.
        guard browser === source, clips.isEmpty || pending else { throw CancellationError() }
        source.stop()
        browser = nil
        mode = "guest"
        heading = "游客推荐"
        webState = "暂时使用游客推荐，可刷新重试"
        toast("网页暂时不可用，已切换到游客推荐")
        return fallback
      }
      let state = await source.accountIndicator()
      try Task.checkCancellation()
      if browser === source { webState = state }
      return result
    }
    guard op == "feed" || op == "guest" else { return try await api.call(op, args) }
    var reason = "暂时没有新的推荐视频"
    let known = Set(clips.map(\.id))
    let start = ContinuousClock.now
    for attempt in 0...2 {
      try Task.checkCancellation()
      if attempt > 0 {
        if ContinuousClock.now - start > .seconds(28) { break }
        loadingText = "正在重试推荐（" + String(attempt) + "/2）…"
        try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
      }
      var params = args
      params["Attempt"] = attempt
      let useGuest = op == "feed" && attempt == 2 && logged
      let history = FeedHistory(signedIn: op == "feed" && logged && !useGuest)
      let seen = history.seen
      params["Page"] = history.nextRefresh()
      params["Recent"] = seen.suffix(20).joined(separator: ",")
      let response = try await api.call(useGuest ? "guest" : op, params)
      try Task.checkCancellation()
      let excluded = known.union(seen)
      if response.clips?.contains(where: { !excluded.contains($0.id) }) == true {
        if useGuest {
          mode = "guest"
          heading = "游客推荐"
          toast("账号推荐暂不可用，已切换到游客推荐")
        }
        return response
      }
      reason = response.reason ?? "暂时没有新的推荐视频"
    }
    throw CoreError.transport(reason + "，请稍后重试")
  }

  func load(replacing: Bool = false) {
    guard more && !loading else { return }
    let id = streamID
    loading = true
    loadingText = mode == "web" ? "正在加载网页推荐，首次打开可能需要约一分钟…" : "正在加载视频…"
    failure = ""
    let op = mode
    let args: [String: Any] = [
      "Page": page, "Cursor": cursor, "Query": query, "Sec": sec,
      "Recent": clips.suffix(20).map(\.id).joined(separator: ","),
    ]
    feedTask = Task {
      do {
        let res = try await requestPage(op, args)
        guard streamID == id else { return }
        if !res.logged && account == .verified { verifyAccount() }
        var known = Set(clips.map(\.id))
        if recommendations {
          known.formUnion(
            FeedHistory(signedIn: mode == "feed" && res.logged, web: mode == "web").seen)
        }
        let incoming = (res.clips ?? []).filter { !$0.id.isEmpty && known.insert($0.id).inserted }
        let grew = !incoming.isEmpty
        // Don't allow web items to inherit native account actions on fallback.
        if grew && (replacing || (op == "web" && mode == "guest")) {
          video.clear()
          clips = []
          index = 0
          pending = false
        }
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
        } else if replacing {
          toast("刷新暂未成功，继续播放原来的视频")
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
      if !more && !recommendations {
        toast("已经是最后一条")
        return
      }
      if !more {
        more = true
        empty = 0
      }
      pending = clip != nil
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
        if mode == "web" {
          startWebFeed()
        } else {
          reset(mode, title: heading, keyword: query, author: sec)
        }
      }
    case .up: move(-1)
    case .down:
      consecutiveSkips = 0
      move(1)
    case .left:
      if clip != nil { open(.author) } else { toast("作者信息不可用") }
    case .right: if clip != nil { open(.comments) }
    }
  }
  func open(_ destination: Panel?) {
    panelTask?.cancel()
    if panel == .account && !logged && account != .failed { account = .guest }
    canCheckLogin = false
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
    if destination == .account {
      if logged {
        if account != .checking { verifyAccount() }
      } else if account != .failed {
        login()
      }
    }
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
  func verifyAccount(refreshFeed: Bool = false) {
    guard !working else { return }
    accountTask?.cancel()
    qr = nil
    account = .checking
    accountText = "正在向抖音验证账号…"
    accountTask = Task {
      do {
        let result = try await api.call("account")
        try Task.checkCancellation()
        sessionSaved = result.saved == true
        nickname = result.nickname ?? ""
        if !result.logged {
          FeedHistory(signedIn: true).clear()
          account = .failed
          accountText = "登录已失效，请重新扫码"
          return
        }
        if result.status == "verified" {
          account = .verified
          accountText = refreshFeed ? "登录成功" : "已登录"
        } else {
          account = .unknown
          accountText = "已收到登录信息，暂时无法验证账号。请稍后重试。"
        }
        if refreshFeed && panel != .webLogin && !prefersWeb { reset(keepPanel: true) }
      } catch {
        if Task.isCancelled { return }
        account = .unknown
        accountText = "暂时无法验证账号，请检查网络后重试"
      }
    }
  }

  func login() {
    guard panel == .account, account == .guest || account == .failed else { return }
    panelTask?.cancel()
    account = .requesting
    accountText = "正在获取登录二维码…"
    qr = nil
    panelTask = Task {
      do {
        let r = try await api.call("qr")
        if r.logged {
          verifyAccount()
          return
        }
        try Task.checkCancellation()
        let raw = (r.qr ?? "").components(separatedBy: ",").last ?? ""
        guard let b = Data(base64Encoded: raw, options: .ignoreUnknownCharacters),
          let image = UIImage(data: b)
        else { throw CoreError.transport("二维码暂不可用，请重试") }
        qr = image
        account = .waiting
        accountText = "用抖音扫码并在手机上确认。电视稍后会自动核对。"
        let ttl = r.ttl ?? 60
        let deadline = Date().addingTimeInterval(TimeInterval(ttl))
        // Defer the first request so it can receive the completed sign-in directly.
        // Only this first wait can be shortened. A server cooldown is never interrupted.
        canCheckLogin = true
        let firstCheck = Date().addingTimeInterval(min(35, Double(ttl) * 0.65))
        while canCheckLogin && Date() < firstCheck {
          try await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        canCheckLogin = false
        var delay = 0
        var limits = 0
        var pendingChecks = 0
        let hardStop = deadline.addingTimeInterval(120)
        var finishBy: Date?
        var consecutiveFailures = 0
        while Date() < min(finishBy ?? deadline, hardStop) {
          let due = Date().addingTimeInterval(TimeInterval(delay))
          if due > hardStop { break }
          if account == .waiting && due >= deadline {
            try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            qr = nil
          }
          try await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
          try Task.checkCancellation()
          guard Date() < hardStop else { break }
          let state = try await api.call("poll")
          // A confirmation already in flight can succeed while the drawer closes.
          if state.logged {
            verifyAccount(refreshFeed: true)
            return
          }
          try Task.checkCancellation()
          if state.status == "slow" {
            limits += 1
            delay = max(state.retryAfter ?? 20, limits == 1 ? 20 : 40)
            if limits > 2 || delay > 60 {
              throw CoreError.transport("抖音暂时限制登录查询（" + (state.reason ?? "7") + "），请稍后再试")
            }
            finishBy = max(
              finishBy ?? deadline, Date().addingTimeInterval(TimeInterval(delay + 5)))
            accountText = "抖音提示查询频繁，将在" + String(delay) + "秒后核对。已确认的用户无需再扫码。"
            continue
          }
          if state.status == "pending" {
            pendingChecks += 1
            qr = nil
            delay = max(state.retryAfter ?? 0, pendingChecks == 1 ? 3 : 8)
            guard pendingChecks <= 2, delay <= 60 else {
              throw CoreError.transport("抖音未返回可用的登录信息（2156），请稍后再试或先看游客推荐")
            }
            finishBy = max(
              finishBy ?? deadline, Date().addingTimeInterval(TimeInterval(delay + 5)))
            accountText = "电视尚未收到登录信息（2156），将继续核对（" + String(pendingChecks) + "/2）。无需重复扫码。"
            continue
          }
          delay = 12
          if account == .waiting {
            accountText = "等待抖音返回登录结果，手机已确认后请留在此页"
          }
          if state.status == "retry" {
            consecutiveFailures += 1
            delay = max(delay, state.retryAfter ?? 0)
            if consecutiveFailures >= 3 || delay > 60 {
              throw CoreError.transport("无法连接抖音，未能确认登录。请检查网络后重试")
            }
            accountText = "暂时无法连接登录服务，将自动重试，无需重复扫码"
            continue
          }
          consecutiveFailures = 0
          switch state.status {
          case "scanned" where account == .waiting || account == .scanned:
            qr = nil
            if account == .waiting { finishBy = Date().addingTimeInterval(100) }
            account = .scanned
            accountText = "已扫码，请在手机上确认登录"
          case "confirmed":
            qr = nil
            account = .confirmed
            accountText = "手机已确认，正在接收登录信息…"
            finishBy = min(finishBy ?? Date().addingTimeInterval(30), Date().addingTimeInterval(30))
          case "verify":
            qr = nil
            if account != .verifying { finishBy = Date().addingTimeInterval(120) }
            account = .verifying
            accountText = "抖音要求安全验证，请查看手机上的提示"
          default: break
          }
        }
        if pendingChecks > 0 && account == .waiting {
          throw CoreError.transport("抖音未返回可用的登录信息（2156），请稍后再试或先看游客推荐")
        }
        switch account {
        case .confirmed: throw CoreError.transport("手机已确认，但电视未收到登录信息，请重新扫码")
        case .verifying: throw CoreError.transport("安全验证未完成，电视暂未登录")
        case .scanned: throw CoreError.transport("等待手机确认超时，请重新扫码")
        default: throw CoreError.transport("二维码已过期，请重新扫码")
        }
      } catch {
        if !Task.isCancelled {
          account = .failed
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
        accountTask?.cancel()
        FeedHistory(signedIn: true).clear()
        nickname = ""
        account = .guest
        sessionSaved = false
        reset(discard: true)
        toast("已退出登录")
      } catch { toast(error.localizedDescription) }
    }
  }
  func interact(_ op: String, _ enabled: Bool) {
    guard let x = clip, !working else { return }
    if mode == "web" {
      toast("网页推荐仅用于观看，互动请切回原生推荐并登录")
      return
    }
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
