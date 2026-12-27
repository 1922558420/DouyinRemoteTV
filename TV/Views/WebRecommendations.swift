import SwiftUI
import UIKit

// Mounted behind the native player. Only the official login page comes to the front.
struct WebsiteSurface: UIViewRepresentable {
  let surface: UIView
  func makeUIView(context: Context) -> UIView { surface }
  func updateUIView(_ view: UIView, context: Context) {}
}

@MainActor
final class WebRecommendations {
  static let preference = "recommendations.useWeb"
  static let history = FeedHistory(signedIn: false, web: true)
  let surface: UIView
  private var lastID = ""
  private var lastAdvance = Date.distantPast

  init?() {
    guard let view = CreateBrowser() else { return nil }
    surface = view
  }
  func stop() { BrowserStop(surface) }
  func showLogin() {
    BrowserOpen(surface, URL(string: "https://www.douyin.com/login_page")!)
  }
  func start(recovering: Bool = false) {
    lastID = ""
    lastAdvance = .distantPast
    let page =
      recovering ? "https://www.douyin.com/jingxuan" : "https://www.douyin.com/?recommend=1"
    BrowserOpen(surface, URL(string: page)!)
  }
  private func evaluate(_ script: String) async -> String {
    await withCheckedContinuation { continuation in
      BrowserRun(surface, script) { value, _ in
        continuation.resume(returning: value as? String ?? "")
      }
    }
  }

  func loginStatus() async -> String {
    await evaluate(
      #"""
      (() => {
        if (location.origin !== 'https://www.douyin.com') return '';
        if (['/', '/jingxuan', '/jingxuan/', '/recommend', '/recommend/'].includes(location.pathname)) return 'returned';
        if (!location.pathname.startsWith('/login_page')) return '';
        let text = document.body?.innerText || '';
        if (text.includes('二维码已过期') || text.includes('二维码已失效')) return 'expired';
        if (text.includes('扫码成功') || text.includes('已扫码')) return 'scanned';
        if (text.includes('扫码') && document.querySelector('canvas, img[src^="data:image"]')) return 'ready';
        return '';
      })()
      """#)
  }

  // Read only explicit account controls. A successful redirect or a playing
  // video is insufficient evidence because the website supports guests.
  func accountIndicator() async -> String {
    let status = await evaluate(
      #"""
      (() => {
        if (location.origin !== 'https://www.douyin.com') return '';
        const labels = [...document.querySelectorAll('button,a,[role="button"],[role="menuitem"],header span,[data-e2e="top-login"]')]
          .filter(e=>e.getClientRects().length>0).map(e=>e.innerText?.trim());
        if(labels.includes('退出登录')) return 'member';
        if(labels.includes('登录') || labels.includes('立即登录')) return 'guest';
        return '';
      })()
      """#)
    if status == "member" { return "网页已登录" }
    if status == "guest" { return "网页提示未登录" }
    return "网页登录状态待确认"
  }

  // Limit the bridge to rendered video elements of the recommendation page.
  // Never read web storage, login fields, headers or authentication responses.
  private static let readVideo = #"""
    (() => {
      if(location.origin !== 'https://www.douyin.com' || !document.body) return '';
      if(location.pathname.startsWith('/login_page')) return 'login';
      const item = document.querySelector('[data-e2e="feed-active-video"]');
      if(!item) {
        const nav = [...document.querySelectorAll('a')].find(a=>a.innerText.trim()==='推荐' && a.origin===location.origin);
        const video = document.querySelector('video');
        const ready = document.readyState==='complete' || video?.readyState >= 2 || document.querySelectorAll('video').length>1;
        const selection = location.pathname.startsWith('/jingxuan') ||
          (location.pathname==='/' && !new URLSearchParams(location.search).has('recommend'));
        if(selection && nav && ready && (window.tvTries||0)<2 && Date.now()-(window.tvOpened||0)>6000){
          window.tvOpened=Date.now(); window.tvTries=(window.tvTries||0)+1; nav.click();
        }
        // Don't restart a page while its scripts are still loading.
        return video || (document.scripts.length>10 && document.readyState!=='complete') ? 'preparing' : '';
      }
      const id = item.getAttribute('data-e2e-vid') || '';
      if(!/^[0-9]{8,24}$/.test(id)) return '';
      const v = item.querySelector('video');
      if(!v) return 'empty';
      const urls=[v.currentSrc,v.src,...Array.from(v.querySelectorAll('source'),s=>s.src)]
        .filter(s=>s && s.startsWith('https://') && s.length<8192);
      if(!urls.length) return 'empty';
      const info=item.querySelector('[data-e2e="video-info"]') || item;
      const author=info.querySelector('a[href*="/user/"]') || item.querySelector('a[href*="/user/"]');
      const name=([...item.querySelectorAll('a[href*="/user/"]')].map(x=>x.innerText.trim()).find(Boolean) || author?.title || author?.querySelector('img')?.alt || '').replace(/^@/,'').trim().slice(0,70);
      const sec=author?.pathname?.match(/^\/user\/([A-Za-z0-9_-]+)/)?.[1] || '';
      const title=info.querySelector('[data-e2e="video-desc"],[data-e2e="feed-video-desc"],h1,h2')?.innerText || v.title || '';
      const stat=k=>{const s=item.querySelector('[data-e2e="'+k+'"]')?.innerText || '';return Math.round((parseFloat(s)||0)*(s.includes('万')?10000:1))};
      return JSON.stringify({aweme_id:id,desc:title.trim().slice(0,320),
        is_ads:!!item.querySelector('[data-e2e="ad-container"]') || /(^|\n)广告(\n|$)/.test(item.innerText),
        author:{nickname:name,sec_uid:sec},statistics:{digg_count:stat('video-player-digg'),comment_count:stat('feed-comment-icon')},
        video:{duration:Math.round((v.duration||0)*1000),play_addr:{url_list:[...new Set(urls)].slice(0,5)}}});
    })()
    """#
  private static let advance = #"""
    (() => {
      if(location.origin!=='https://www.douyin.com' || !document.querySelector('[data-e2e="feed-active-video"]'))return '';
      for(const type of ['keydown','keyup'])
        document.body.dispatchEvent(new KeyboardEvent(type,{bubbles:true,key:'ArrowDown',code:'ArrowDown',keyCode:40,which:40}));
      return '';
    })()
    """#

  func next(api: Client, excluding known: Set<String>) async throws -> Response {
    let first = lastID.isEmpty
    // A cold page can show a preview for a minute before the recommendation list mounts.
    let began = Date()
    let end = began.addingTimeInterval(first ? 80 : 29)
    var didReload = false
    var emptySince: Date?
    var attempts = 0
    while Date() < end {
      try Task.checkCancellation()
      let text = await evaluate(Self.readVideo)
      try Task.checkCancellation()
      if text == "login" && Date().timeIntervalSince(began) > 8 {
        throw CoreError.transport("请在首页打开网页登录")
      }
      if text.isEmpty && !didReload && Date().timeIntervalSince(began) > (first ? 30 : 15) {
        didReload = true
        start(recovering: true)
      }
      if text == "empty" {
        if emptySince == nil { emptySince = Date() }
        if let since = emptySince, Date().timeIntervalSince(since) > 4 && attempts < 3 {
          _ = await evaluate(Self.advance)
          attempts += 1
          emptySince = nil
        }
      } else {
        emptySince = nil
      }
      if text.utf8.count < 65000, text.first == "{",
        let row = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
        let id = row["aweme_id"] as? String
      {
        if id != lastID {
          let result = try await api.call("web-recs", ["WebItems": [row]])
          try Task.checkCancellation()
          lastID = id
          lastAdvance = .distantPast
          attempts = 0
          if !known.contains(id), result.clips?.isEmpty == false { return result }
        }
        if Date().timeIntervalSince(lastAdvance) >= 4 {
          if attempts >= 3 { break }
          _ = await evaluate(Self.advance)
          attempts += 1
          lastAdvance = Date()
        }
      }
      try await Task.sleep(for: .milliseconds(550))
    }
    throw CoreError.transport("网页暂未提供新视频，请返回首页检查网页登录或选择游客推荐")
  }
}
