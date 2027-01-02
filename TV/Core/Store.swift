import SwiftUI
import UIKit

@MainActor
final class Store: ObservableObject {
  let video = PlayerController()
  @Published var levelAudio =
    UserDefaults.standard.object(forKey: "playback.levelAudio") as? Bool ?? true
  {
    didSet {
      TVSetLeveling(levelAudio)
      UserDefaults.standard.set(levelAudio, forKey: "playback.levelAudio")
    }
  }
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
  @Published private(set) var choosing = true
  @Published private(set) var loadingProfiles = true
  @Published private(set) var viewers: [Viewer] = []
  @Published private(set) var viewer: Viewer?
  @Published var chooserError = ""
  @Published private(set) var addingAccount = false
  private var avatarTask: Task<Void, Never>?
  private var selectionTask: Task<Void, Never>?
  private var accountTask: Task<Void, Never>?
  var logged: Bool { account == .verified }
  private var hasSession: Bool { logged || account == .unknown || account == .checking }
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
  private var recommendations: Bool { mode == "feed" }
  private var memberFeed = false
  @Published private(set) var browser: LoginBrowser?
  func refreshHome() {
    if account == .unknown {
      verifyAccount(refreshFeed: true)
      open(nil)
    } else if account != .checking {
      reset()
    }
  }
  private func scan(_ source: LoginBrowser) {
    browser = source
    account = .waiting
    accountText = "请用抖音扫码确认。登录状态仅保存在这台 Apple TV 上。"
    source.showLogin()
    panelTask = Task {
      do {
        for _ in 0..<100 {
          try await Task.sleep(for: .milliseconds(1500))
          guard panel == .account, browser === source else { return }
          if try await source.finishIfReady(using: api) {
            try Task.checkCancellation()
            source.stop()
            browser = nil
            verifyAccount(refreshFeed: true)
            return
          }
        }
        throw CoreError.transport("未收到登录确认，请重新扫码")
      } catch {
        guard !Task.isCancelled, browser === source else { return }
        source.stop()
        browser = nil
        account = .failed
        accountText = error.localizedDescription
      }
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
  @Published var playbackMode =
    PlaybackMode(
      rawValue: UserDefaults.standard.string(forKey: "playback.mode") ?? ""
    ) ?? .loop
  {
    didSet { UserDefaults.standard.set(playbackMode.rawValue, forKey: "playback.mode") }
  }
  @Published var active = true {
    didSet { if !active { pending = false } }
  }
  @Published var hint = true
  @Published private(set) var controlsVisible = true
  @Published private(set) var fading = false
  private var hideTask: Task<Void, Never>?
  func showControls() {
    hideTask?.cancel()
    controlsVisible = true
    fading = false
    guard panel == nil, active, clip != nil else { return }
    hideTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(3))
        withAnimation(.linear(duration: 1)) { self?.fading = true }
        try await Task.sleep(for: .seconds(1))
        self?.controlsVisible = false
      } catch {}
    }
  }

  // Keep the root feed, never a second set of decoders or an account-independent history.
  private struct Recommendation {
    var clips: [Clip]
    let index, page, empty: Int
    let cursor: String
    let more, member: Bool
    let recent: [String]
    let position: Double
    let paused: Bool
  }
  private var savedFeed: Recommendation?
  private func saveFeed() {
    guard recommendations, clip != nil else { return }
    savedFeed = Recommendation(
      clips: clips, index: index, page: page, empty: empty,
      cursor: cursor, more: more, member: memberFeed, recent: recentPageIDs,
      position: video.position, paused: video.paused)
  }
  func returnToFeed() {
    guard !recommendations else { return }
    guard let saved = savedFeed else {
      reset()
      return
    }
    savedFeed = nil
    cancelStream()
    video.clear()
    mode = "feed"
    heading = "推荐"
    query = ""
    sec = ""
    clips = saved.clips
    index = saved.index
    page = saved.page
    cursor = saved.cursor
    more = saved.more
    empty = saved.empty
    memberFeed = saved.member
    recentPageIDs = saved.recent
    open(nil)
    video.update(clips, index, resumeAt: saved.position, paused: saved.paused)
  }
  private func cancelStream() {
    streamID = UUID()
    feedTask?.cancel()
    refillTask?.cancel()
    refillTask = nil
    toastTask?.cancel()
    message = ""
    failure = ""
    pending = false
    loading = false
    consecutiveSkips = 0
    refillFailures = 0
    recentPageIDs = []
  }

  @Published private(set) var works: [Clip] = []
  @Published private(set) var worksBusy = false
  @Published private(set) var worksError = ""
  @Published private(set) var worksMore = true
  private var worksCursor = "0"
  func loadWorks() {
    guard panel == .works, let x = clip, worksMore, !worksBusy else { return }
    guard !x.Sec.isEmpty else {
      worksError = "缺少作者资料"
      worksMore = false
      return
    }
    worksBusy = true
    worksError = ""
    panelTask = Task {
      defer { if !Task.isCancelled { worksBusy = false } }
      do {
        let result = try await api.call("author", ["Sec": x.Sec, "Cursor": worksCursor])
        try Task.checkCancellation()
        appendWorks(result.clips ?? [], next: result.cursor ?? "", hasMore: result.more == true)
      } catch {
        guard !Task.isCancelled else { return }
        if case CoreError.verification = error { worksMore = false }
        if works.isEmpty { showKnownWorks(of: x) }
        worksError = error.localizedDescription
      }
    }
  }
  // Never substitute unrelated recommendations for unavailable author posts.
  private func showKnownWorks(of author: Clip) {
    guard !author.Sec.isEmpty else { return }
    var ids = Set<String>()
    works = ([author] + clips + (savedFeed?.clips ?? [])).filter {
      $0.Sec == author.Sec && ids.insert($0.id).inserted
    }
  }
  func appendWorks(_ page: [Clip], next: String, hasMore: Bool) {
    guard panel == .works else { return }
    var ids = Set(works.map(\.id))
    works.append(
      contentsOf: page.filter {
        !$0.id.isEmpty && !$0.URLs.isEmpty && ids.insert($0.id).inserted
      })
    worksMore = hasMore && !next.isEmpty && next != worksCursor
    worksCursor = next
    if works.isEmpty, let x = clip {
      showKnownWorks(of: x)
      worksError = "本页暂无新作品，显示已加载的视频"
    }
  }
  func playWork(_ id: String) {
    guard panel == .works, let x = clip, let selected = works.firstIndex(where: { $0.id == id })
    else { return }
    saveFeed()
    cancelStream()
    video.clear()
    mode = "author"
    heading = "@" + x.Author
    memberFeed = false
    query = ""
    sec = x.Sec
    clips = works
    index = selected
    cursor = worksCursor
    more = worksMore && worksError.isEmpty
    page = 1
    empty = 0
    open(nil)
    video.update(clips, index)
  }
  private var commentCursor = ""
  private var query = ""
  private var sec = ""
  private var streamID = UUID()
  private var page = 1
  private var cursor = "0"
  private var empty = 0
  private var more = true
  @Published private(set) var pending = false
  // Queue metadata separately from the two AVPlayers that actually pre-buffer media.
  private var ahead: Int { max(0, clips.count - index - 1) }
  private var recentPageIDs: [String] = []
  private var refillTask: Task<Void, Never>?
  private var refillFailures = 0
  private var consecutiveSkips = 0
  private var began = false
  private var toastTask, panelTask, feedTask: Task<Void, Never>?
  var clip: Clip? { clips.indices.contains(index) ? clips[index] : nil }
  func start() {
    guard !began else { return }
    began = true
    TVSetLeveling(levelAudio)
    video.didDisplay = { [weak self] id in
      guard let self, self.clip?.id == id else { return }
      self.consecutiveSkips = 0
      guard self.recommendations else { return }
      FeedHistory(slot: self.memberFeed ? self.viewer?.id : nil).remember(id)
    }
    video.advanceAtEnd = { [weak self] id in
      guard let self, self.playbackMode == .autoplay, self.active, self.panel == nil,
        self.clip?.id == id
      else { return false }
      self.move(1)
      return true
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
    showProfiles()
  }

  func showProfiles() {
    guard !working else { return }
    savedFeed = nil
    hideTask?.cancel()
    works = []
    selectionTask?.cancel()
    panelTask?.cancel()
    accountTask?.cancel()
    feedTask?.cancel()
    refillTask?.cancel()
    refillTask = nil
    streamID = UUID()
    browser?.stop()
    browser = nil
    qr = nil
    video.clear()
    choosing = true
    panel = nil
    loadingProfiles = true
    chooserError = ""
    addingAccount = false
    pending = false
    account = .guest
    sessionSaved = false
    nickname = ""
    viewer = nil
    clips = []
    memberFeed = false
    index = 0
    comments = []
    profile = nil
    query = ""
    sec = ""
    failure = ""
    message = ""
    selectionTask = Task {
      do {
        try await api.activate(nil)
        let list = try await api.profiles()
        try Task.checkCancellation()
        viewers = list
        loadingProfiles = false
      } catch {
        guard !Task.isCancelled else { return }
        chooserError = error.localizedDescription
        loadingProfiles = false
      }
    }
  }

  func choose(_ card: Viewer? = nil, add: Bool = false) {
    guard choosing && !loadingProfiles && !working else { return }
    loadingProfiles = true
    chooserError = ""
    selectionTask = Task {
      do {
        let scan = add || card?.expired == true
        try await api.activate(scan ? nil : card?.id)
        try Task.checkCancellation()
        viewer = scan ? nil : card
        addingAccount = scan
        choosing = false
        loadingProfiles = false
        if scan {
          open(.account)
        } else if card != nil {
          verifyAccount(refreshFeed: true)
        } else {
          reset(discard: true)
        }
      } catch {
        guard !Task.isCancelled else { return }
        chooserError = error.localizedDescription
        loadingProfiles = false
      }
    }
  }

  func removeViewer(_ id: String) {
    guard !working else { return }
    working = true
    avatarTask?.cancel()
    accountTask?.cancel()
    Task {
      do {
        try await api.remove(id)
        FeedHistory(slot: id).clear()
        AvatarCache.remove(id)
        working = false
        showProfiles()
      } catch {
        working = false
        if choosing {
          chooserError = error.localizedDescription
        } else {
          toast(error.localizedDescription)
        }
      }
    }
  }

  func leaveAccount() {
    if addingAccount { showProfiles() } else { open(.home) }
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
    if stream == "feed" { savedFeed = nil } else { saveFeed() }
    cancelStream()
    // Do not tear down playback while a replacement page is still in flight.
    let replacing =
      !discard && clip != nil && recommendations && stream == "feed" && memberFeed == hasSession
    if !replacing {
      video.clear()
      clips = []
      index = 0
    }
    memberFeed = stream == "feed" && hasSession
    mode = stream
    heading = title
    query = keyword
    sec = author
    page = 1
    cursor = "0"
    empty = 0
    more = true
    if !keepPanel { open(nil) }
    if replacing && !keepPanel { toast("正在刷新推荐…") }
    load(replacing: replacing)
  }

  // Wait outside the Go bridge so account and remote commands can run between attempts.
  private func requestPage(_ op: String, _ args: [String: Any]) async throws -> Response {
    if op == "search" || op == "following" || op == "followingPosts" {
      var parameters = args
      let known = Set(clips.map(\.id))
      for attempt in 0..<3 {
        if attempt > 0 { try await Task.sleep(for: .seconds(op == "search" ? 4 : 1)) }
        let page = try await api.call(op, parameters)
        try Task.checkCancellation()
        if page.clips?.contains(where: { !known.contains($0.id) }) == true { return page }
        guard page.more == true, let next = page.cursor, next != parameters["Cursor"] as? String
        else { break }
        parameters["Cursor"] = next
      }
      throw CoreError.transport(op == "search" ? "没有更多可播放的搜索结果" : "关注动态暂时没有更多可播放的视频")
    }
    guard op == "feed" else { return try await api.call(op, args) }
    let member = memberFeed
    let history = FeedHistory(slot: member ? viewer?.id : nil)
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
      params["RequireAccount"] = member
      let seen = history.seen
      params["Page"] = history.nextRefresh()
      let excluded = known.union(seen)
      params["Exclude"] = Array(excluded)
      // The latest returned page (including queued videos) should not be
      // recommended again on the next pull. Watched history remains separate.
      let recent = seen.suffix(20).filter { !recentPageIDs.contains($0) } + recentPageIDs
      params["Recent"] = recent.suffix(20).joined(separator: ",")
      let response = try await api.call(op, params)
      try Task.checkCancellation()
      if let received = response.recentIDs {
        recentPageIDs.removeAll { received.contains($0) }
        recentPageIDs = Array((recentPageIDs + received).suffix(20))
      }
      if response.clips?.contains(where: { !excluded.contains($0.id) }) == true {
        return response
      }
      reason = response.reason ?? "暂时没有新的推荐视频"
    }
    throw CoreError.transport(reason + "，请稍后重试")
  }

  // Refill immediately after the first page, then top up as the user watches.
  // A single timer and a single in-flight page keep rapid swipes from piling up requests.
  func refillIfNeeded() {
    guard !choosing, active, panel == nil, clip != nil, more, !loading, refillTask == nil,
      ahead < (recommendations ? 24 : 4), refillFailures < 3
    else { return }
    let id = streamID
    let delay = refillFailures == 0 ? 1 : 4 * refillFailures
    refillTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, self.streamID == id else { return }
      self.refillTask = nil
      guard self.active, self.panel == nil, self.ahead < (self.recommendations ? 24 : 4) else {
        return
      }
      self.load()
    }
  }

  func load(replacing: Bool = false) {
    guard more && !loading else { return }
    if recommendations && account == .unknown {
      if clips.isEmpty || pending { verifyAccount(refreshFeed: true) }
      return
    }
    refillTask?.cancel()
    refillTask = nil
    let id = streamID
    loading = true
    loadingText = memberFeed ? "正在加载你的推荐…" : "正在加载视频…"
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
        if res.status == "followingPosts" {
          heading = "关注 · 作者作品"
        } else if res.status == "recentFollows" {
          heading = "关注 · 本次已加载"
          toast("新动态暂时受限，正在播放已加载的关注视频")
        }
        if recommendations && memberFeed != res.logged {
          loading = false
          pending = false
          verifyAccount(refreshFeed: true)
          return
        }
        let previous = clip?.id
        var known = Set(clips.map(\.id))
        if recommendations {
          known.formUnion(FeedHistory(slot: memberFeed ? viewer?.id : nil).seen)
        }
        let incoming = (res.clips ?? []).filter { !$0.id.isEmpty && known.insert($0.id).inserted }
        let grew = !incoming.isEmpty
        if grew && replacing {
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
        if grew { refillFailures = 0 }
        if pending && grew {
          index += 1
          pending = false
        }
        if clip != nil {
          video.update(clips, index)
          if previous != clip?.id { showControls() }
        }
        if !grew && !more {
          pending = false
          if clips.isEmpty {
            failure = "暂时没有可播放的视频"
          } else if index == clips.count - 1 {
            toast("暂时没有更多视频")
          }
        }
        refillIfNeeded()
      } catch {
        guard streamID == id && !Task.isCancelled else { return }
        if case CoreError.verification = error {
          // Stop background pagination until the user explicitly reopens this feed.
          more = false
          if !clips.isEmpty { toast(error.localizedDescription) }
        }
        // A slow or duplicate page is not a reason to invalidate the account.
        if memberFeed && account == .verified && error.localizedDescription.contains("登录已失效") {
          verifyAccount()
        }
        loading = false
        pending = false
        if clips.isEmpty {
          failure = error.localizedDescription
        } else if replacing {
          toast("刷新暂未成功，继续播放原来的视频")
        } else if index == clips.count - 1 {
          toast(recommendations ? "加载失败，下滑重试" : error.localizedDescription)
        }
        if recommendations && !clips.isEmpty && !replacing {
          refillFailures += 1
          refillIfNeeded()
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
      showControls()
      if delta > 0 && refillFailures >= 3 { refillFailures = 0 }
      if ahead <= 3 && refillFailures == 0 { load() } else { refillIfNeeded() }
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
      refillFailures = 0
      load()
    } else {
      toast("已经是第一条")
    }
  }
  func remote(_ action: RemoteAction) {
    guard panel == nil && !choosing else { return }
    switch action {
    case .back: if recommendations { open(.home) } else { returnToFeed() }
    case .options: open(clip == nil ? .home : .actions)
    case .toggle:
      if clip != nil {
        pending = false
        video.toggle()
        showControls()
      } else if !loading {
        if recommendations {
          refreshHome()
        } else {
          reset(mode, title: heading, keyword: query, author: sec)
        }
      }
    case .scrub(let seconds): seek(seconds)
    case .seekForward: seek(10)
    case .seekBackward: seek(-10)
    case .up: move(-1)
    case .down:
      consecutiveSkips = 0
      move(1)
    case .right:
      if clip != nil { open(.author) } else { toast("作者信息不可用") }
    case .left: if clip != nil { open(.comments) }
    }
  }
  func seek(_ seconds: Double) {
    guard clip != nil else { return }
    if panel != nil { open(nil) }
    pending = false
    showControls()
    if let position = video.seek(by: seconds) {
      toast((seconds > 0 ? "快进" : "快退") + "  ·  " + position)
    } else {
      toast("视频还在加载，请稍后再试")
    }
  }
  func open(_ destination: Panel?) {
    panelTask?.cancel()
    browser?.stop()
    browser = nil
    if panel == .account && !hasSession && account != .failed { account = .guest }
    canCheckLogin = false
    panel = destination
    if destination == nil { refillIfNeeded() }
    if destination != nil { pending = false }
    qr = nil
    video.suspend(!active || destination?.blocksPlayback == true)
    showControls()
    works = []
    worksBusy = false
    if destination == .works {
      worksError = ""
      if mode == "author", sec == clip?.Sec {
        works = clips
        worksCursor = cursor
        worksMore = more
      } else {
        worksCursor = "0"
        worksMore = true
        loadWorks()
      }
    }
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
      if hasSession {
        if account == .unknown { verifyAccount(refreshFeed: true) }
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
    accountTask?.cancel()
    qr = nil
    canCheckLogin = false
    let switching = refreshFeed || !memberFeed && recommendations
    if switching {
      savedFeed = nil
      // Invalidate both the old queue and any in-flight prefetch before changing identity.
      feedTask?.cancel()
      refillTask?.cancel()
      refillTask = nil
      streamID = UUID()
      video.clear()
      clips = []
      index = 0
      pending = false
      loading = true
      failure = ""
      mode = "feed"
      heading = "推荐"
      loadingText = "正在验证登录状态…"
    }
    account = .checking
    accountText = "正在向抖音验证账号…"
    accountTask = Task {
      do {
        let result = try await api.call("account")
        try Task.checkCancellation()
        sessionSaved = result.saved == true
        if !result.logged {
          viewer = nil
          nickname = ""
          account = .failed
          accountText = "登录已失效，请重新扫码"
          reset(keepPanel: panel != nil, discard: true)
          toast(accountText)
          return
        }
        guard result.status == "verified" else {
          throw CoreError.transport("暂时无法验证账号，请稍后重试")
        }
        guard let verified = result.viewer else { throw CoreError.transport("账号资料不可用") }
        viewer = verified
        avatarTask?.cancel()
        avatarTask = Task { _ = await AvatarCache.fetch(verified) }
        nickname = verified.title
        addingAccount = false
        account = .verified
        accountText = "已登录"
        if switching {
          let showSuccess = panel == .account
          reset(keepPanel: panel != nil && !showSuccess, discard: true)
          if showSuccess { toast(nickname.isEmpty ? "登录成功" : "已登录 · " + nickname) }
        }
      } catch {
        if Task.isCancelled { return }
        account = .unknown
        accountText = "暂时无法验证账号，请重新验证或退出登录"
        if switching {
          loading = false
          failure = accountText
        }
      }
    }
  }

  func login() {
    guard panel == .account, account == .guest || account == .failed else { return }
    panelTask?.cancel()
    if let source = LoginBrowser() {
      scan(source)
      return
    }
    account = .requesting
    accountText = "正在获取登录二维码…"
    qr = nil
    panelTask = Task {
      do {
        let r = try await api.call("qr")
        try Task.checkCancellation()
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
          try Task.checkCancellation()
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
              throw CoreError.transport("抖音未返回可用的登录信息（2156），请稍后再试")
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
          throw CoreError.transport("抖音未返回可用的登录信息（2156），请稍后再试")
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
    if let id = viewer?.id { removeViewer(id) } else { showProfiles() }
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
        func apply(_ clips: inout [Clip]) {
          for i in clips.indices {
            if op == "follow" && clips[i].Sec == x.Sec { clips[i].Followed = enabled }
            if clips[i].id == x.id {
              if op == "like" { clips[i].Liked = enabled }
              if op == "save" { clips[i].Saved = enabled }
            }
          }
        }
        apply(&clips)
        if var saved = savedFeed {
          apply(&saved.clips)
          savedFeed = saved
        }
        if panel == .actions { open(nil) }
        toast(enabled ? "操作成功" : "已取消")
      } catch { toast(error.localizedDescription) }
    }
  }
}
