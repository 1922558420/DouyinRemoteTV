import SwiftUI
import UIKit

enum AvatarCache {
  private static let session: URLSession = {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.httpCookieStorage = nil
    cfg.httpShouldSetCookies = false
    cfg.urlCache = nil
    cfg.timeoutIntervalForRequest = 7
    return URLSession(configuration: cfg)
  }()
  private static func path(_ id: String) -> URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("viewer-" + id + ".jpg")
  }
  static func remove(_ id: String) { try? FileManager.default.removeItem(at: path(id)) }
  static func cached(_ id: String) -> UIImage? { UIImage(contentsOfFile: path(id).path) }
  static func fetch(_ viewer: Viewer) async -> UIImage? {
    for raw in viewer.avatars {
      guard !Task.isCancelled, let url = URL(string: raw), url.scheme == "https" else { continue }
      var request = URLRequest(url: url)
      request.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
      request.setValue("image/jpeg,image/png,image/webp,image/*", forHTTPHeaderField: "Accept")
      guard let (data, response) = try? await session.data(for: request),
        (response as? HTTPURLResponse)?.statusCode == 200, data.count < 5_000_000,
        let image = UIImage(data: data), !Task.isCancelled
      else { continue }
      try? image.jpegData(compressionQuality: 0.9)?.write(to: path(viewer.id), options: .atomic)
      return image
    }
    return nil
  }
}

struct ViewerAvatar: View {
  let viewer: Viewer
  let size: CGFloat
  @State private var portrait: UIImage?
  var body: some View {
    ZStack {
      LinearGradient(
        colors: [
          Color(red: 0.13, green: 0.43, blue: 0.50), Color(red: 0.14, green: 0.17, blue: 0.32),
        ],
        startPoint: .topLeading, endPoint: .bottomTrailing)
      if let portrait {
        Image(uiImage: portrait).resizable().scaledToFill().frame(width: size, height: size)
      } else {
        Text(String(viewer.title.prefix(1))).font(.system(size: size * 0.39, weight: .semibold))
      }
    }.frame(width: size, height: size).clipShape(Circle())
      .task(id: viewer) {
        portrait = AvatarCache.cached(viewer.id)
        if portrait == nil, let image = await AvatarCache.fetch(viewer), !Task.isCancelled {
          portrait = image
        }
      }
  }
}

private let accent = Color(red: 0.26, green: 0.94, blue: 0.85)

private struct ViewerButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1)
  }
}

private struct ViewerTile: View {
  var card: Viewer?
  var symbol: String = ""
  let title: String
  var note: String = ""
  var managing: Bool = false
  let select: () -> Void
  @FocusState private var focused: Bool
  var body: some View {
    Button(action: select) {
      VStack(spacing: 24) {
        ZStack {
          if let card {
            ViewerAvatar(viewer: card, size: 184)
          } else {
            Circle().fill(Color.white.opacity(focused ? 0.16 : 0.075))
              .overlay(Circle().stroke(.white.opacity(0.13), lineWidth: 2))
            Image(systemName: symbol).font(.system(size: 74, weight: .medium))
              .foregroundStyle(focused ? accent : .white.opacity(0.86))
          }
          if managing {
            Circle().fill(.black.opacity(0.6))
            Image(systemName: "minus.circle").font(.system(size: 64))
          }
        }.frame(width: 184, height: 184)
          .overlay(
            Circle().stroke(focused ? (managing ? Color.red : accent) : .clear, lineWidth: 5)
              .padding(-10)
          )
          .shadow(color: accent.opacity(focused && !managing ? 0.24 : 0), radius: 32)
          .scaleEffect(focused ? 1.065 : 1)
          .padding(.bottom, 12)
        Text(title).font(.system(size: 35, weight: .semibold)).lineLimit(1)
          .foregroundStyle(.white.opacity(focused ? 1 : 0.85))
        Text(note.isEmpty ? " " : note).font(.system(size: 24)).foregroundStyle(.secondary)
          .lineLimit(1)
      }.frame(width: 270).padding(.vertical, 36)
        .animation(.easeOut(duration: 0.17), value: focused)
    }.buttonStyle(ViewerButtonStyle()).focused($focused)
      .accessibilityLabel(title)
  }
}

struct ViewerPicker: View {
  @EnvironmentObject var store: Store
  @State private var managing = false
  @State private var removing: Viewer?
  var body: some View {
    ZStack {
      Color(red: 0.032, green: 0.042, blue: 0.065)
      RadialGradient(
        colors: [accent.opacity(0.10), .clear], center: .topLeading, startRadius: 0, endRadius: 1100
      )
      RadialGradient(
        colors: [Color.indigo.opacity(0.13), .clear], center: .bottomTrailing, startRadius: 0,
        endRadius: 1080)
      VStack {
        HStack(spacing: 15) {
          Image(systemName: "play.fill").font(.system(size: 33)).foregroundStyle(accent)
          Text("抖音 · 客厅").font(.system(size: 34, weight: .bold))
          Spacer()
        }.padding(.horizontal, 100).padding(.top, 74)
        Spacer()
      }
      if store.loadingProfiles {
        ProgressView()
      } else {
        VStack(spacing: 0) {
          Text(managing ? "管理账号" : "谁在看？")
            .font(.system(size: 72, weight: .bold))
          Text(managing ? "选择要从这台 Apple TV 移除的账号" : "选择账号，观看你的抖音推荐")
            .font(.system(size: 30)).foregroundStyle(.secondary).padding(.top, 18)
          GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 26) {
                ForEach(store.viewers) { card in
                  ViewerTile(
                    card: card, title: card.title,
                    note: card.expired ? "需要重新扫码" : card.name == "原有账号" ? "选择后同步头像" : "",
                    managing: managing
                  ) {
                    if managing { removing = card } else { store.choose(card) }
                  }
                }
                if !managing {
                  ViewerTile(symbol: "plus", title: "添加账号") { store.choose(add: true) }
                  ViewerTile(symbol: "person.fill", title: "游客观看") { store.choose() }
                }
              }.padding(.horizontal, 90).frame(
                minWidth: proxy.size.width, minHeight: proxy.size.height)
            }
          }.frame(height: 435).padding(.top, 20)
          if !store.chooserError.isEmpty {
            Text(store.chooserError).foregroundStyle(.orange).font(.system(size: 26))
            Button("重新读取") { store.showProfiles() }
          } else if !store.viewers.isEmpty {
            Button {
              managing.toggle()
            } label: {
              Label(
                managing ? "完成" : "管理账号",
                systemImage: managing ? "checkmark" : "person.crop.circle.badge.gearshape"
              )
              .font(.system(size: 28, weight: .medium)).padding(.horizontal, 14)
            }
          } else {
            Text("用手机抖音扫码添加账号").font(.system(size: 25)).foregroundStyle(.secondary)
          }
        }.padding(.top, 52)
      }
    }.ignoresSafeArea()
      .onChange(of: store.viewers.isEmpty) { empty in if empty { managing = false } }
      .alert(
        "从这台 Apple TV 移除账号？",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { card in
        Button("取消", role: .cancel) {}
        Button("移除", role: .destructive) { store.removeViewer(card.id) }
      } message: { card in
        Text("移除「" + card.title + "」的登录状态和本机观看记录。其他账号不受影响。")
      }
  }
}
