import AVFoundation
import SwiftUI

private let mintTV = Color(red: 0.16, green: 0.94, blue: 0.86)
private let deep = Color(red: 0.045, green: 0.052, blue: 0.075)
private func count(_ n: Int) -> String {
  n >= 10000 ? String(format: "%.1f万", Double(n) / 10000) : String(n)
}

struct ContentView: View {
  @EnvironmentObject var store: Store
  @Environment(\.scenePhase) var phase
  @State private var term = ""
  @FocusState private var checkFocused: Bool
  @FocusState private var focusedWork: String?
  var body: some View {
    Group {
      if store.choosing {
        ViewerPicker().onAppear { term = "" }
      } else {
        mainScreen
      }
    }.ignoresSafeArea()
      .onAppear { store.start() }
      .onChange(of: phase) { value in
        store.active = value == .active
        store.video.suspend(!store.active || store.panel?.blocksPlayback == true)
        if store.active {
          store.showControls()
          store.refillIfNeeded()
        }
      }
  }
  private var mainScreen: some View {
    ZStack {
      if let source = store.browser {
        WebsiteSurface(surface: source.surface)
          .id(ObjectIdentifier(source))
          .allowsHitTesting(false).accessibilityHidden(true)
          .zIndex(2)
      }
      Color.black
      Playback(
        video: store.video, cover: store.clip?.Cover, fading: store.fading,
        controlsVisible: store.controlsVisible
      )
      .padding(.trailing, store.panel.map { $0.blocksPlayback ? 0 : drawerWidth($0) } ?? 0)
      if let x = store.clip {
        #if DEBUG && targetEnvironment(simulator)
          if ProcessInfo.processInfo.arguments.contains("-UITestDiagnostics") {
            Text("·").font(.caption).accessibilityIdentifier("testClip")
              .accessibilityValue(x.id).frame(maxHeight: .infinity, alignment: .top)
          }
        #endif
        if store.panel == nil && store.controlsVisible {
          Metadata(x: x).opacity(store.fading ? 0 : 1)
        }
      } else {
        VStack(spacing: 26) {
          Image(systemName: "play.fill").font(.system(size: 80)).foregroundColor(mintTV)
          Text(store.heading).font(.title.bold())
          if store.loading {
            ProgressView()
            Text(store.loadingText)
          } else if !store.failure.isEmpty {
            Text(store.failure).multilineTextAlignment(.center).frame(maxWidth: 1350)
            Text(store.mode == "feed" ? "按中央键重试   ·   按返回键进入首页" : "按中央键重试   ·   按返回键回到推荐")
              .foregroundStyle(.secondary)
          }
        }
      }
      if store.browser != nil {
        VStack {
          Spacer()
          HStack(spacing: 32) {
            Text(store.accountText).font(.system(size: 30))
            Spacer()
            Button("返回") { store.leaveAccount() }
          }.padding(.horizontal, 72).padding(.vertical, 36).background(deep)
        }.zIndex(3).onExitCommand { store.leaveAccount() }
      } else if let panel = store.panel {
        HStack(spacing: 0) {
          Color.black.opacity(panel.blocksPlayback ? 0.44 : 0)
          VStack(alignment: .leading, spacing: panel == .actions ? 10 : 27) { drawer(panel) }
            .padding(.horizontal, 65).padding(.vertical, panel == .actions ? 36 : 72)
            .frame(width: drawerWidth(panel), alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(deep.opacity(0.985))
            .id(panel)
        }
        .onExitCommand {
          if panel == .speeds || panel == .playbackMode {
            store.open(.actions)
          } else if panel == .account {
            store.leaveAccount()
          } else if panel == .works {
            store.open(.author)
          } else if panel == .search {
            store.open(nil)
          } else {
            store.open(nil)
          }
        }
      } else {
        RemoteView(canScrub: store.controlsVisible, send: store.remote)
      }
      let notice = store.message.isEmpty && store.pending ? "正在加载下一条…" : store.message
      if !notice.isEmpty {
        Text(notice).font(.system(size: 30, weight: .medium))
          .padding(.horizontal, 36).padding(.vertical, 16).background(
            .regularMaterial, in: Capsule()
          )
          .frame(maxHeight: .infinity, alignment: .top).padding(.top, 80)
      }
    }.ignoresSafeArea()
  }
  private func drawerWidth(_ panel: Panel) -> CGFloat {
    switch panel {
    case .works: return 840
    case .comments: return 810
    default: return 680
    }
  }
  func option(_ text: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      HStack(spacing: 20) {
        Image(systemName: icon).frame(width: 46)
        Text(text).lineLimit(1)
        Spacer()
      }.font(.system(size: 32, weight: .medium)).frame(height: 54)
    }
  }
  func seekButton(forward: Bool) -> some View {
    Button {
      store.seek(forward ? 10 : -10)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: forward ? "goforward.10" : "gobackward.10")
        Text(forward ? "快进 10 秒" : "快退 10 秒").lineLimit(1).minimumScaleFactor(0.8)
      }.font(.system(size: 28, weight: .medium)).frame(maxWidth: .infinity)
        .frame(height: 54)
    }
  }
  @ViewBuilder func drawer(_ panel: Panel) -> some View {
    switch panel {
    case .home:
      HStack(spacing: 15) {
        Image(systemName: "play.fill").foregroundStyle(mintTV)
        Text("抖音 · 客厅").bold()
      }.font(.title2).padding(.bottom, 16)
      if store.clip != nil { option("继续播放", "play") { store.open(nil) } }
      option("刷新推荐", "arrow.clockwise") { store.refreshHome() }
      option("关注动态", "person.2") {
        if store.logged { store.reset("following", title: "关注") } else { store.open(.account) }
      }
      if store.logged {
        option("关注作者作品", "person.crop.rectangle.stack") {
          store.reset("followingPosts", title: "关注 · 作者作品")
        }
      }
      option("搜索视频", "magnifyingglass") { store.open(.search) }
      if let viewer = store.viewer, store.logged {
        Button {
          store.open(.account)
        } label: {
          HStack(spacing: 20) {
            ViewerAvatar(viewer: viewer, size: 48).id(viewer.id)
            Text(store.accountLabel).lineLimit(1)
            Spacer()
          }.font(.system(size: 32, weight: .medium)).frame(height: 54)
        }
      } else {
        option(store.accountLabel, "person.crop.circle") { store.open(.account) }
      }
      option("切换账号", "person.2.circle") { store.showProfiles() }
      Spacer()
      VStack(alignment: .leading, spacing: 12) {
        Text("上滑上一条　下滑下一条")
        Text("左键看评论　右键看作者")
        Text("信息显示时左右滑动调整进度")
        Text("长按中央键调倍速或设置连播")
      }.font(.system(size: 25)).foregroundStyle(.secondary)
    case .author:
      if let x = store.clip {
        HStack(spacing: 22) {
          AsyncImage(url: URL(string: x.Avatar)) { image in
            image.resizable().scaledToFill()
          } placeholder: {
            Image(systemName: "person.fill").font(.title)
          }
          .frame(width: 108, height: 108).clipShape(Circle())
          Text(x.Author.isEmpty ? "抖音" : "@" + x.Author).font(.title3.bold()).lineLimit(2)
        }
        if let p = store.profile {
          Text(
            "粉丝 " + count(p.followers) + "   ·   获赞 " + count(p.likes) + "   ·   作品 "
              + count(p.works)
          ).font(.system(size: 26)).foregroundStyle(mintTV)
          if !p.description.isEmpty { Text(p.description).font(.system(size: 26)).lineLimit(4) }
        } else {
          Text(store.profileStatus).foregroundStyle(.secondary).font(.system(size: 26))
        }
        option("浏览作者作品", "play.square.stack") {
          store.open(.works)
        }
        option(x.Followed ? "取消关注" : "关注作者", "person.badge.plus") {
          store.interact("follow", !x.Followed)
        }
        option("返回视频", "arrow.uturn.backward") { store.open(nil) }
      }
    case .works:
      Text("作者作品").font(.title2.bold())
      Text("@" + (store.clip?.Author ?? "")).font(.system(size: 26)).foregroundStyle(mintTV)
        .lineLimit(1)
      ScrollView {
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 28), count: 3),
          alignment: .leading, spacing: 32
        ) {
          ForEach(store.works) { work in
            Button {
              store.playWork(work.id)
            } label: {
              WorkCard(work: work, current: work.id == store.clip?.id)
            }.buttonStyle(.card)
              .focused($focusedWork, equals: work.id)
              .accessibilityIdentifier("work-" + work.id)
          }
        }.padding(24)
        if store.worksBusy { ProgressView().padding() }
        if !store.worksError.isEmpty {
          Text(store.worksError).font(.system(size: 25)).multilineTextAlignment(.center)
        }
        if store.worksMore && !store.worksBusy {
          option(store.worksError.isEmpty ? "加载更多作品" : "继续加载", "chevron.down") {
            store.loadWorks()
          }.padding(24)
        }
      }
      .onChange(of: store.works.first?.id) { id in
        guard let id else { return }
        focusedWork = store.works.first(where: { $0.id == store.clip?.id })?.id ?? id
      }
      option("返回作者资料", "arrow.uturn.backward") { store.open(.author) }
    case .playbackMode:
      Text("播放模式").font(.title2.bold())
      ForEach(PlaybackMode.allCases, id: \.self) { mode in
        option(mode.title, store.playbackMode == mode ? "checkmark.circle.fill" : "circle") {
          store.playbackMode = mode
          store.open(nil)
          store.toast("已选择" + mode.title)
        }
      }
      Text("自动连播会在视频结束后播放下一条。重新打开应用时保留上次的选择。")
        .font(.system(size: 25)).foregroundStyle(.secondary)
    case .speeds:
      Text("播放速度").font(.title2.bold())
      ForEach(PlayerController.speeds, id: \.self) { rate in
        option(
          PlayerController.label(rate),
          rate == store.video.speed ? "checkmark.circle.fill" : "circle"
        ) {
          store.video.setSpeed(rate)
          store.open(nil)
          store.toast("播放速度  " + PlayerController.label(rate))
        }
      }
      Text("切换视频后保留当前倍速").font(.system(size: 25)).foregroundStyle(.secondary)
    case .actions:
      if let x = store.clip {
        Text(x.Author.isEmpty ? "抖音" : "@" + x.Author).font(.title3.bold()).lineLimit(1)
        if !x.Title.isEmpty {
          Text(x.Title).lineLimit(1).font(.system(size: 27)).foregroundStyle(.secondary)
        }
        option("倍速  ·  " + PlayerController.label(store.video.speed), "speedometer") {
          store.open(.speeds)
        }
        option("播放模式  ·  " + store.playbackMode.title, store.playbackMode.icon) {
          store.open(.playbackMode)
        }
        HStack(spacing: 24) {
          seekButton(forward: false)
          seekButton(forward: true)
        }
        option("音量均衡  ·  " + (store.levelAudio ? "开" : "关"), "waveform") {
          store.levelAudio.toggle()
          store.open(nil)
          store.toast(store.levelAudio ? "已开启音量均衡" : "已恢复原声")
        }
        option(x.Liked ? "取消点赞" : "点赞", x.Liked ? "heart.fill" : "heart") {
          store.interact("like", !x.Liked)
        }
        option(x.Saved ? "取消收藏" : "收藏", x.Saved ? "star.fill" : "star") {
          store.interact("save", !x.Saved)
        }
        option(x.Followed ? "取消关注" : "关注作者", "person.badge.plus") {
          store.interact("follow", !x.Followed)
        }
        option("返回播放", "play") { store.open(nil) }
        if store.working { ProgressView() }
      }
    case .comments:
      Text("评论  " + count(store.clip?.Comments ?? 0)).font(.title2.bold())
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          ForEach(store.comments.indices, id: \.self) { i in
            let c = store.comments[i]
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text(c.name).lineLimit(1)
                Spacer()
                Image(systemName: "heart")
                Text(count(c.likes))
              }.font(.system(size: 23)).foregroundStyle(mintTV)
              Text(c.text).font(.system(size: 29)).fixedSize(horizontal: false, vertical: true)
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
              .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 16)).focusable()
          }
          if !store.commentStatus.isEmpty { Text(store.commentStatus).font(.system(size: 26)) }
          if store.hasComments { option("更多评论", "chevron.down") { store.loadComments() } }
        }.padding(22)
      }
      option("返回视频", "arrow.uturn.backward") { store.open(nil) }
    case .account:
      Text("抖音账号").font(.title2.bold())
      if let qr = store.qr {
        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
          .frame(width: 350, height: 350).padding(24).background(Color.white).cornerRadius(20)
      } else if store.account == .verified {
        if let viewer = store.viewer { ViewerAvatar(viewer: viewer, size: 125).id(viewer.id) }
        if !store.nickname.isEmpty { Text(store.nickname).font(.title3.bold()).lineLimit(2) }
      } else if store.account != .failed && store.account != .unknown {
        ProgressView()
      }
      Text(store.accountText).font(.system(size: 30, weight: .medium))
        .foregroundColor(store.account == .verified ? mintTV : .white)
        .fixedSize(horizontal: false, vertical: true)
      if store.account == .verified || store.account == .unknown {
        if store.account == .verified {
          Text(store.sessionSaved ? "登录信息已保存到此设备" : "钥匙串保存失败，重新打开应用后可能需要再次登录")
            .font(.system(size: 25)).foregroundStyle(.secondary)
        }
        if store.account == .unknown {
          option("重新验证", "arrow.clockwise") { store.verifyAccount() }
        }
        if store.account == .verified { option("继续观看", "play") { store.open(nil) } }
        option("返回首页", "house") { store.open(.home) }
        option("切换账号", "person.2.circle") { store.showProfiles() }
        option("退出当前账号", "rectangle.portrait.and.arrow.right") { store.logout() }
      } else {
        if store.canCheckLogin {
          option("手机已确认，核对登录", "checkmark.circle") { store.checkLoginNow() }
            .focused($checkFocused)
            .onAppear { checkFocused = true }
        }
        if store.account == .failed {
          option("重新扫码", "arrow.clockwise") { store.login() }
        }
        option(store.addingAccount ? "返回账号选择" : "返回首页", "house") { store.leaveAccount() }
      }
    case .search:
      Text("搜索视频").font(.title2.bold())
      TextField("输入关键词", text: $term).onSubmit { search() }
      option("搜索", "magnifyingglass") { search() }
      option("返回首页", "house") { store.open(.home) }
      if !store.logged {
        Text("抖音可能要求登录后才能搜索").font(.system(size: 26)).foregroundStyle(.secondary)
        option("选择账号", "person.crop.circle") { store.showProfiles() }
      }
    }
  }
  func search() {
    let q = term.trimmingCharacters(in: .whitespacesAndNewlines)
    if !q.isEmpty { store.reset("search", title: q, keyword: q) }
  }
}

struct Playback: View {
  @ObservedObject var video: PlayerController
  let cover: String?
  let fading: Bool
  let controlsVisible: Bool
  var body: some View {
    ZStack {
      PlayerHostView(screen: video.screen)
      if !video.hasFrame && !video.failed, let cover,
        let url = URL(string: cover)
      {
        ZStack {
          Color.black
          AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFit() }
          }.id(cover)
        }.transition(.identity)
      }
      #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-UITestDiagnostics") && video.progress > 0
          && !video.waiting
        {
          Text("播放中 · " + (TVLevelingBuffers() > 0 ? "音频已处理 · " : "") + video.routeLabel).font(
            .system(size: 22)
          ).frame(
            maxHeight: .infinity, alignment: .top
          ).padding(
            .top, 64
          ).accessibilityIdentifier("position")
            .accessibilityValue(String(video.actualRate))
        }
      #endif
      if video.failed {
        VStack(spacing: 16) {
          Text("视频暂时无法播放").font(.title3.bold())
          Text(video.failureReason).font(.system(size: 28, design: .monospaced)).foregroundStyle(
            mintTV)
          Text("按中央键重试或下滑切换").font(.system(size: 26))
        }.padding(36).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26))
      } else if video.paused && controlsVisible {
        Image(systemName: "play.fill").accessibilityIdentifier("paused").accessibilityValue(
          String(video.progress)
        ).font(.system(size: 72))
          .padding(42).background(.black.opacity(0.48), in: Circle())
          .opacity(fading ? 0 : 1)
      } else if video.waiting && !video.paused {
        ProgressView()
      }
      if !video.failed && controlsVisible {
        GeometryReader { g in
          ZStack(alignment: .leading) {
            Rectangle().fill(.white.opacity(0.16))
            Rectangle().fill(mintTV).frame(width: g.size.width * video.progress)
          }.frame(height: 4).frame(maxHeight: .infinity, alignment: .bottom)
        }.opacity(fading ? 0 : 1)
      }
    }
  }
}
private struct WorkCard: View {
  let work: Clip
  let current: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Color(white: 0.13).aspectRatio(3.0 / 4, contentMode: .fit)
        .overlay {
          AsyncImage(url: URL(string: work.Cover)) { image in
            image.resizable().scaledToFill()
          } placeholder: {
            Image(systemName: "film").foregroundStyle(.secondary)
          }
        }.clipped()
        .overlay(alignment: .bottomLeading) {
          let seconds = work.Duration / 1000
          Text(current ? "当前视频" : String(format: "%d:%02d", seconds / 60, seconds % 60))
            .font(.system(size: 21, weight: .semibold)).monospacedDigit()
            .foregroundStyle(current ? mintTV : Color.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.black.opacity(0.78), in: Capsule()).padding(9)
        }
      Text(work.Title.isEmpty ? "作品 · " + count(work.Likes) + " 赞" : work.Title)
        .font(.system(size: 22, weight: .medium)).foregroundColor(.white)
        .lineLimit(2).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .padding(.horizontal, 9)
    }.background(Color(white: 0.12))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(current ? mintTV : .clear, lineWidth: 4))
      .clipShape(RoundedRectangle(cornerRadius: 10))
  }
}

struct Metadata: View {
  @EnvironmentObject var store: Store
  let x: Clip
  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        LinearGradient(colors: [.black.opacity(0.42), .clear], startPoint: .top, endPoint: .bottom)
          .frame(height: 150)
        Spacer()
        LinearGradient(colors: [.clear, .black.opacity(0.73)], startPoint: .top, endPoint: .bottom)
          .frame(height: 270)
      }
      VStack(alignment: .leading, spacing: 13) {
        HStack(spacing: 12) {
          Capsule().fill(mintTV).frame(width: 6, height: 28)
          Text(store.heading).font(.system(size: 31, weight: .semibold)).lineLimit(1)
          Spacer()
          if store.hint { Text("上下滑动切换视频   ·   返回键打开首页").font(.system(size: 25)) }
        }
        Spacer()
        HStack(alignment: .bottom) {
          VStack(alignment: .leading, spacing: 12) {
            Text(x.Author.isEmpty ? "抖音" : "@" + x.Author).accessibilityIdentifier("clip")
              .accessibilityValue(x.id).font(
                .system(size: 35, weight: .bold)
              ).lineLimit(1)
            if !x.Title.isEmpty {
              Text(x.Title).font(.system(size: 28)).lineLimit(2).frame(
                maxWidth: 1070, alignment: .leading)
            }
          }
          Spacer()
          HStack(spacing: 24) {
            Label(count(x.Likes), systemImage: x.Liked ? "heart.fill" : "heart")
            Label(count(x.Comments), systemImage: "bubble.right")
          }.font(.system(size: 27, weight: .medium))
        }
      }.padding(.horizontal, 82).padding(.vertical, 57).shadow(color: .black, radius: 5)
    }.allowsHitTesting(false)
  }
}
