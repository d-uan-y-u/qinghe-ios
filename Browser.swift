import SwiftUI
import WebKit
import UIKit

// MARK: - 搜索与视频源模型

enum BrowserSearchEngine: String, CaseIterable, Identifiable {
    case baidu, bing, sogou, google, duckduckgo
    var id: String { rawValue }
    var title: String {
        switch self {
        case .baidu: return "百度"
        case .bing: return "必应"
        case .sogou: return "搜狗"
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        }
    }
    var symbol: String {
        switch self {
        case .baidu: return "pawprint.fill"
        case .bing: return "b.circle.fill"
        case .sogou: return "s.circle.fill"
        case .google: return "g.circle.fill"
        case .duckduckgo: return "d.circle.fill"
        }
    }
    static func from(_ id: String) -> BrowserSearchEngine { BrowserSearchEngine(rawValue: id) ?? .baidu }
    func searchURL(_ query: String) -> URL? {
        let escaped = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let text: String
        switch self {
        case .baidu: text = "https://www.baidu.com/s?wd=" + escaped
        case .bing: text = "https://cn.bing.com/search?q=" + escaped
        case .sogou: text = "https://www.sogou.com/web?query=" + escaped
        case .google: text = "https://www.google.com/search?q=" + escaped
        case .duckduckgo: text = "https://duckduckgo.com/?q=" + escaped
        }
        return URL(string: text)
    }
}

struct BrowserVideoSource: Identifiable, Hashable {
    let url: String
    let kind: String
    let quality: String
    let width: Int
    let height: Int
    let duration: Double
    let via: String
    let pageURL: String
    let pageTitle: String
    let poster: String
    let score: Int
    var id: String { url }
    var host: String {
        if let host = URL(string: pageURL)?.host, !host.isEmpty { return host }
        return URL(string: url)?.host ?? "网页视频"
    }
    var badge: String {
        var parts: [String] = []
        if !kind.isEmpty { parts.append(kind) }
        if !quality.isEmpty { parts.append(quality) }
        if width >= 320, height >= 180 { parts.append("\(width)×\(height)") }
        if parts.isEmpty { return host }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 浏览器内核

final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    @Published var urlText = ""
    @Published var pageTitle = ""
    @Published var progress: Double = 0
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var videos: [BrowserVideoSource] = []
    @Published var bannerSource: BrowserVideoSource?
    @Published var isHome = true
    @Published var errorText = ""
    @Published var pendingPlay: BrowserVideoSource?
    @Published var playToken = 0

    let webView: WKWebView
    private var progressObservation: NSKeyValueObservation?
    private var lastAutoURL = ""
    private var lastAutoAt = Date.distantPast

    override init() {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: BrowserModel.sniffScript,
                                              injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false))
        config.userContentController = controller
        let view = WKWebView(frame: .zero, configuration: config)
        self.webView = view
        super.init()
        controller.add(self, name: "qingheVideo")
        view.navigationDelegate = self
        view.customUserAgent = BrowserModel.userAgent
        view.allowsBackForwardNavigationGestures = true
        view.allowsLinkPreview = false
        view.scrollView.keyboardDismissMode = .onDrag
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        progressObservation = view.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
            let value = web.estimatedProgress
            DispatchQueue.main.async { self?.progress = value }
        }
    }

    var currentURL: URL? { webView.url }

    func load(_ raw: String, engine: String = UserDefaults.standard.string(forKey: "browserSearchEngine") ?? "baidu") {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let url = resolveInput(text, engine: engine) else { return }
        errorText = ""
        isHome = false
        videos = []
        bannerSource = nil
        pendingPlay = nil
        progress = 0
        urlText = url.absoluteString
        pageTitle = ""
        webView.load(URLRequest(url: url))
    }

    func search(_ query: String, engine: String) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        load(text, engine: engine)
    }

    private func resolveInput(_ text: String, engine: String) -> URL? {
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: text)
        }
        if lower == "about:blank" { return nil }
        let compact = text.replacingOccurrences(of: " ", with: "")
        if !text.contains(" "), compact.contains(".") || compact.hasPrefix("localhost") || compact.hasPrefix("127.0.0.1") {
            if let url = URL(string: "https://" + text), let host = url.host,
               host.contains(".") || host == "localhost" {
                return url
            }
        }
        return BrowserSearchEngine.from(engine).searchURL(text)
    }

    func goHome() {
        webView.stopLoading()
        isHome = true
        urlText = ""
        pageTitle = ""
        progress = 0
        isLoading = false
        errorText = ""
        videos = []
        bannerSource = nil
        pendingPlay = nil
        webView.loadHTMLString("<html><head><meta name='viewport' content='width=device-width,initial-scale=1'></head><body style='margin:0;background:transparent'></body></html>", baseURL: nil)
    }

    func reload() {
        guard !isHome else { return }
        if webView.url != nil { webView.reload() }
    }

    func stop() {
        webView.stopLoading()
        isLoading = false
        syncState()
    }

    func back() {
        guard webView.canGoBack else { return }
        webView.goBack()
    }

    func forward() {
        guard webView.canGoForward else { return }
        webView.goForward()
    }

    func pauseWebMedia() {
        webView.evaluateJavaScript("try{document.querySelectorAll('video,audio').forEach(function(m){try{m.pause()}catch(e){}})}catch(e){}", completionHandler: nil)
    }

    func syncState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if let url = webView.url, url.absoluteString != "about:blank" {
            urlText = url.absoluteString
            if !isHome { pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? pageTitle }
        } else if isHome {
            urlText = ""
        }
    }

    // MARK: 导航代理

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !isHome else { return }
        isLoading = true
        progress = max(progress, 0.04)
        errorText = ""
        syncState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !isHome else { return }
        syncState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if isHome {
            isLoading = false
            progress = 0
            syncState()
            return
        }
        isLoading = false
        progress = 1
        syncState()
        webView.evaluateJavaScript("try{if(window.__qingheScan){window.__qingheScan('finish')}}catch(e){}", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishFailure(error)
    }

    private func finishFailure(_ error: Error) {
        guard !isHome else { return }
        isLoading = false
        syncState()
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        errorText = "网页加载失败：\(error.localizedDescription)"
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.allow); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.allow)
            return
        }
        if ["tel", "mailto", "sms", "itms-apps", "weixin", "alipays", "alipay"].contains(scheme) {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    // MARK: 网页视频嗅探回调

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "qingheVideo", let body = message.body as? [String: Any] else { return }
        if Thread.isMainThread {
            process(body)
        } else {
            DispatchQueue.main.async { [weak self] in self?.process(body) }
        }
    }

    private func process(_ body: [String: Any]) {
        let event = body["event"] as? String ?? "scan"
        let incoming = decodeSources(body)
        guard !incoming.isEmpty else { return }
        var merged = incoming
        for old in videos where !merged.contains(where: { $0.url == old.url }) {
            merged.append(old)
        }
        videos = Array(merged.prefix(24))
        if let first = incoming.first { bannerSource = first }
        guard event == "play", let best = incoming.first else { return }
        let auto = UserDefaults.standard.object(forKey: "browserAutoOpen") as? Bool ?? true
        guard auto else { return }
        let now = Date()
        if best.url == lastAutoURL && now.timeIntervalSince(lastAutoAt) < 3 { return }
        lastAutoURL = best.url
        lastAutoAt = now
        pendingPlay = best
        playToken += 1
    }

    private func decodeSources(_ body: [String: Any]) -> [BrowserVideoSource] {
        let frameURL = (body["frameURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pageURL = frameURL.isEmpty ? (webView.url?.absoluteString ?? "") : frameURL
        let title = (body["title"] as? String ?? pageTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        let poster = (body["poster"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = body["candidates"] as? [Any] ?? []
        var result: [BrowserVideoSource] = []
        var seen = Set<String>()
        for case let item as [String: Any] in raw {
            guard let rawURL = item["url"] as? String else { continue }
            var url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.hasPrefix("//") { url = "https:" + url }
            guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            guard seen.insert(url).inserted else { continue }
            let kindRaw = (item["kind"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let qualityRaw = (item["quality"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = kindRaw.isEmpty ? BrowserModel.kindLabel(url) : kindRaw
            let quality = qualityRaw.isEmpty ? BrowserModel.qualityLabel(url) : qualityRaw
            let via = item["via"] as? String ?? "web"
            result.append(BrowserVideoSource(url: url,
                                             kind: kind,
                                             quality: quality,
                                             width: BrowserModel.intValue(item["width"]),
                                             height: BrowserModel.intValue(item["height"]),
                                             duration: BrowserModel.doubleValue(item["duration"]),
                                             via: via,
                                             pageURL: pageURL,
                                             pageTitle: title,
                                             poster: poster,
                                             score: BrowserModel.intValue(item["score"])))
        }
        return result
    }

    private static func intValue(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        return 0
    }

    private static func doubleValue(_ value: Any?) -> Double {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        return 0
    }

    static func kindLabel(_ url: String) -> String {
        let lower = url.lowercased()
        if lower.contains("m3u8") || lower.contains(".m3u") { return "HLS" }
        if lower.contains(".mp4") || lower.contains(".m4v") { return "MP4" }
        if lower.contains(".flv") { return "FLV" }
        if lower.contains(".mkv") { return "MKV" }
        if lower.contains(".webm") { return "WebM" }
        if lower.contains(".mpd") { return "DASH" }
        if lower.contains(".mov") { return "MOV" }
        return "视频"
    }

    static func qualityLabel(_ url: String) -> String {
        let lower = url.lowercased()
        for item in ["2160p", "1440p", "1080p", "720p", "480p", "360p"] {
            if lower.contains(item) { return item.uppercased() }
        }
        if lower.contains("4k") || lower.contains("2160") { return "4K" }
        return ""
    }

    // MARK: 注入脚本：拦截网页播放 + 扫描 DOM / 网络资源里的视频地址

    private static let sniffScript = #"""
    (function () {
      if (window.__qingheHook) { return; }
      window.__qingheHook = true;
      var found = {};
      var scanTimer = 0;
      var rawPlay = HTMLMediaElement.prototype.play;

      function send(payload) {
        try { window.webkit.messageHandlers.qingheVideo.postMessage(payload); } catch (e) {}
      }
      function absolute(u) {
        if (!u) { return ""; }
        try { return new URL(String(u), location.href).href; } catch (e) { return String(u); }
      }
      function decodeJS(u) {
        return String(u || "").replace(/\\u002F/gi, "/").replace(/\\\//g, "/").replace(/&amp;/g, "&");
      }
      function isHttp(u) {
        return /^https?:\/\//i.test(u || "");
      }
      function isMedia(u) {
        var s = String(u || "").toLowerCase();
        return /(\.m3u8|\.m3u|\.mp4|\.m4v|\.flv|\.mkv|\.webm|\.mov|\.mpd)(\?|#|$)/i.test(s)
          || /(m3u8|playlist|manifest|format=mp4|mime=video|video\/)/i.test(s);
      }
      function kindOf(u) {
        var s = String(u || "").toLowerCase();
        if (s.indexOf("m3u8") >= 0 || s.indexOf(".m3u") >= 0) { return "HLS"; }
        if (s.indexOf(".mp4") >= 0 || s.indexOf(".m4v") >= 0) { return "MP4"; }
        if (s.indexOf(".flv") >= 0) { return "FLV"; }
        if (s.indexOf(".mkv") >= 0) { return "MKV"; }
        if (s.indexOf(".webm") >= 0) { return "WebM"; }
        if (s.indexOf(".mpd") >= 0) { return "DASH"; }
        if (s.indexOf(".mov") >= 0) { return "MOV"; }
        return "视频";
      }
      function qualityOf(u) {
        var s = String(u || "").toLowerCase();
        var list = ["2160p", "1440p", "1080p", "720p", "480p", "360p"];
        for (var i = 0; i < list.length; i++) {
          if (s.indexOf(list[i]) >= 0) { return list[i].toUpperCase(); }
        }
        if (s.indexOf("4k") >= 0 || s.indexOf("2160") >= 0) { return "4K"; }
        return "";
      }
      function scoreOf(item) {
        var score = Number(item.score || 0);
        var s = String(item.url || "").toLowerCase();
        if (s.indexOf("m3u8") >= 0) { score += 24; }
        else if (s.indexOf(".mp4") >= 0) { score += 18; }
        else if (/(\.flv|\.mkv|\.webm|\.mov)/.test(s)) { score += 10; }
        if (/(2160|4k)/.test(s)) { score += 14; }
        else if (s.indexOf("1080") >= 0) { score += 9; }
        else if (s.indexOf("720") >= 0) { score += 5; }
        if (item.via === "current" || item.via === "dom-video") { score += 30; }
        if (item.primary) { score += 120; }
        return score;
      }
      function metaPoster() {
        var m = document.querySelector('meta[property="og:image"], meta[name="twitter:image"]');
        return m && m.content ? absolute(m.content) : "";
      }
      function remember(raw, meta) {
        var u = absolute(decodeJS(raw));
        if (!isHttp(u) || u.length > 4000) { return; }
        if (!isMedia(u) && !(meta && meta.force)) { return; }
        var old = found[u] || {};
        var next = {};
        for (var k in old) { next[k] = old[k]; }
        if (meta) { for (var j in meta) { next[j] = meta[j]; } }
        next.url = u;
        next.at = Date.now();
        next.kind = next.kind || kindOf(u);
        next.quality = next.quality || qualityOf(u);
        found[u] = next;
        scheduleScan();
      }
      function collect(video, primary) {
        if (!video) { return []; }
        var list = [];
        var seen = {};
        function add(raw, meta) {
          var u = absolute(decodeJS(raw));
          if (!isHttp(u) || seen[u]) { return; }
          seen[u] = true;
          var item = { url: u, via: (meta && meta.via) || "dom", kind: kindOf(u), quality: qualityOf(u), score: 0 };
          for (var k in (meta || {})) { item[k] = meta[k]; }
          if (primary) { item.primary = true; item.score = scoreOf(item) + 60; }
          else { item.score = scoreOf(item); }
          list.push(item);
        }
        add(video.currentSrc, { via: "current", width: video.videoWidth || 0, height: video.videoHeight || 0, duration: isFinite(video.duration) ? video.duration : 0, poster: video.poster || "" });
        add(video.src, { via: "current", width: video.videoWidth || 0, height: video.videoHeight || 0, duration: isFinite(video.duration) ? video.duration : 0 });
        add(video.getAttribute("data-src"), { via: "dom-video" });
        var sources = video.querySelectorAll("source");
        for (var i = 0; i < sources.length; i++) {
          add(sources[i].src, { via: "dom-video" });
          add(sources[i].getAttribute("data-src"), { via: "dom-video" });
        }
        return list;
      }
      function allCandidates(primaryList) {
        var list = primaryList ? primaryList.slice() : [];
        var seen = {};
        for (var i = 0; i < list.length; i++) { seen[list[i].url] = true; }
        var now = Date.now();
        for (var u in found) {
          var item = found[u];
          if (now - (item.at || 0) > 600000) { continue; }
          if (!seen[u]) { seen[u] = true; list.push(item); }
        }
        for (var j = 0; j < list.length; j++) { list[j].score = scoreOf(list[j]); }
        list.sort(function (a, b) { return (b.score || 0) - (a.score || 0); });
        return list.slice(0, 12);
      }
      function sendScan(reason) {
        scanDOM(false);
        var primary = [];
        var videos = document.querySelectorAll("video");
        for (var i = 0; i < videos.length; i++) {
          var more = collect(videos[i], false);
          for (var k = 0; k < more.length; k++) { primary.push(more[k]); }
        }
        var list = allCandidates(primary);
        if (!list.length) { return; }
        send({ event: "scan", reason: reason || "scan", frameURL: location.href, title: document.title || "", poster: metaPoster(), candidates: list });
      }
      function scheduleScan() {
        if (scanTimer) { return; }
        scanTimer = setTimeout(function () { scanTimer = 0; sendScan("mutation"); }, 700);
      }
      function scanDOM(full) {
        try {
          var videos = document.querySelectorAll("video");
          for (var i = 0; i < videos.length; i++) {
            var v = videos[i];
            remember(v.currentSrc, { via: "dom-video", width: v.videoWidth || 0, height: v.videoHeight || 0 });
            remember(v.src, { via: "dom-video", width: v.videoWidth || 0, height: v.videoHeight || 0 });
            remember(v.getAttribute("data-src"), { via: "dom-video" });
            var sources = v.querySelectorAll("source");
            for (var j = 0; j < sources.length; j++) {
              remember(sources[j].src, { via: "dom-video" });
              remember(sources[j].getAttribute("data-src"), { via: "dom-video" });
            }
          }
          var metas = document.querySelectorAll('meta[property="og:video"], meta[property="og:video:url"], meta[property="og:video:secure_url"], meta[name="twitter:player:stream"]');
          for (var m = 0; m < metas.length; m++) {
            remember(metas[m].content, { via: "meta", force: true });
          }
          if (window.performance && performance.getEntriesByType) {
            var entries = performance.getEntriesByType("resource") || [];
            for (var r = 0; r < entries.length; r++) {
              if (isMedia(entries[r].name)) { remember(entries[r].name, { via: "resource" }); }
            }
          }
          if (full) {
            var html = document.documentElement ? document.documentElement.innerHTML : "";
            var re = /https?:\/\/[^"'\s<>\\]+?\.(?:m3u8|mp4|flv|mkv|webm|mov)(?:\?[^"'\s<>\\]*)?/gi;
            var matches = html.match(re) || [];
            for (var h = 0; h < matches.length && h < 20; h++) {
              remember(matches[h], { via: "html" });
            }
          }
        } catch (e) {}
      }
      function playIntent(video, how) {
        if (!video) { return; }
        if (video.videoWidth > 0 && video.videoWidth < 160 && video.videoHeight > 0 && video.videoHeight < 90) {
          try { rawPlay.call(video); } catch (e) {}
          return;
        }
        var primary = collect(video, true);
        var list = allCandidates(primary);
        if (!list.length) {
          try { rawPlay.call(video); } catch (e) {}
          return;
        }
        try { video.pause(); } catch (e) {}
        send({ event: "play", how: how || "play", frameURL: location.href, title: document.title || "", poster: (video.poster ? absolute(video.poster) : metaPoster()), candidates: list });
      }

      // 记录网络请求里的视频流地址
      try {
        var rawOpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function (method, url) {
          try { remember(url, { via: "xhr" }); } catch (e) {}
          return rawOpen.apply(this, arguments);
        };
      } catch (e) {}
      try {
        if (window.fetch) {
          var rawFetch = window.fetch;
          window.fetch = function (input, init) {
            try {
              var u = typeof input === "string" ? input : (input && input.url);
              remember(u, { via: "fetch" });
            } catch (e) {}
            return rawFetch.apply(this, arguments);
          };
        }
      } catch (e) {}
      try {
        var srcDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "src");
        if (srcDesc && srcDesc.set && srcDesc.get) {
          Object.defineProperty(HTMLMediaElement.prototype, "src", {
            configurable: true,
            get: srcDesc.get,
            set: function (value) {
              try { remember(value, { via: "video-src" }); } catch (e) {}
              return srcDesc.set.call(this, value);
            }
          });
        }
      } catch (e) {}
      try {
        var rawSetAttr = Element.prototype.setAttribute;
        Element.prototype.setAttribute = function (name, value) {
          try {
            var tag = (this.tagName || "").toLowerCase();
            var key = String(name || "").toLowerCase();
            if ((tag === "video" || tag === "source") && (key === "src" || key === "data-src")) {
              remember(value, { via: "attr" });
            }
          } catch (e) {}
          return rawSetAttr.apply(this, arguments);
        };
      } catch (e) {}

      // 接管网页播放：页面一调用播放就把地址交给清禾原生播放器
      try {
        HTMLMediaElement.prototype.play = function () {
          if (this && this.tagName === "VIDEO") {
            try { playIntent(this, "method"); } catch (e) {}
            return Promise.resolve();
          }
          return rawPlay.apply(this, arguments);
        };
      } catch (e) {}
      document.addEventListener("play", function (event) {
        var v = event.target;
        if (!v || v.tagName !== "VIDEO" || v.__qingheHandled) { return; }
        v.__qingheHandled = true;
        try { v.pause(); } catch (e) {}
        playIntent(v, "event");
        setTimeout(function () { v.__qingheHandled = false; }, 700);
      }, true);
      document.addEventListener("loadedmetadata", function (event) {
        var v = event.target;
        if (v && v.tagName === "VIDEO") {
          remember(v.currentSrc, { via: "dom-video", width: v.videoWidth || 0, height: v.videoHeight || 0 });
          scheduleScan();
        }
      }, true);

      window.__qingheScan = function (reason) {
        scanDOM(true);
        sendScan(reason || "scan");
      };

      function boot() {
        scanDOM(true);
        try {
          var root = document.documentElement || document.body;
          if (root && window.MutationObserver) {
            var observer = new MutationObserver(function () { scheduleScan(); });
            observer.observe(root, { childList: true, subtree: true });
          }
        } catch (e) {}
        setTimeout(function () { sendScan("boot"); }, 900);
        setTimeout(function () { sendScan("late"); }, 2600);
      }
      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", boot, { once: true });
      } else {
        boot();
      }
      window.addEventListener("load", function () { setTimeout(function () { sendScan("load"); }, 500); });
    })();
    """#
}

// MARK: - 视频直链解析

enum BrowserVideoResolver {
    static func resolve(_ source: BrowserVideoSource) async -> String? {
        let raw = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        if isMediaURL(raw) { return raw }
        guard let html = await fetchText(url, referer: source.pageURL) else { return nil }
        return bestMedia(in: html)
    }

    static func isMediaURL(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        let keys = [".m3u8", ".m3u", ".mp4", ".m4v", ".flv", ".mkv", ".webm", ".mov", ".mpd",
                    "m3u8", "playlist", "manifest", "format=mp4", "mime=video", "video/"]
        return keys.contains { lower.contains($0) }
    }

    private static func fetchText(_ url: URL, referer: String) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(BrowserModel.userAgent, forHTTPHeaderField: "User-Agent")
        if !referer.isEmpty { request.setValue(referer, forHTTPHeaderField: "Referer") }
        guard let (data, _) = try? await URLSession.shared.data(for: request), !data.isEmpty else { return nil }
        return String(decoding: data.prefix(2_000_000), as: UTF8.self)
    }

    static func bestMedia(in html: String) -> String? {
        var text = html.replacingOccurrences(of: "\\/", with: "/")
        text = text.replacingOccurrences(of: "\\u002F", with: "/")
        text = text.replacingOccurrences(of: "\\u002f", with: "/")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        let patterns = [
            #"https?://[^"'\s<>]+?\.m3u8(?:\?[^"'\s<>]*)?"#,
            #"https?://[^"'\s<>]+?\.mp4(?:\?[^"'\s<>]*)?"#,
            #"https?://[^"'\s<>]+?\.flv(?:\?[^"'\s<>]*)?"#,
            #"https?://[^"'\s<>]+?\.(?:mkv|webm|mov|m4v)(?:\?[^"'\s<>]*)?"#
        ]
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .regularExpression) {
                return String(text[range])
            }
        }
        return nil
    }
}

// MARK: - WKWebView 包装

struct BrowserWebView: UIViewRepresentable {
    let model: BrowserModel
    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 浏览器主页快捷入口

struct BrowserShortcut: Identifiable {
    let id: String
    let title: String
    let url: String
    let symbol: String
    let tint: Color
    static let all: [BrowserShortcut] = [
        BrowserShortcut(id: "douban", title: "豆瓣", url: "https://m.douban.com", symbol: "text.book.closed.fill", tint: Color(red: 0.20, green: 0.62, blue: 0.36)),
        BrowserShortcut(id: "bilibili", title: "哔哩哔哩", url: "https://m.bilibili.com", symbol: "play.tv.fill", tint: Color(red: 0.98, green: 0.40, blue: 0.56)),
        BrowserShortcut(id: "tencent", title: "腾讯视频", url: "https://v.qq.com", symbol: "play.rectangle.fill", tint: Color(red: 0.20, green: 0.72, blue: 0.98)),
        BrowserShortcut(id: "iqiyi", title: "爱奇艺", url: "https://m.iqiyi.com", symbol: "sparkles.tv.fill", tint: Color(red: 0.34, green: 0.78, blue: 0.24)),
        BrowserShortcut(id: "youku", title: "优酷", url: "https://m.youku.com", symbol: "play.circle.fill", tint: Color(red: 0.22, green: 0.58, blue: 0.96)),
        BrowserShortcut(id: "mgtv", title: "芒果TV", url: "https://m.mgtv.com", symbol: "tv.fill", tint: Color(red: 0.98, green: 0.52, blue: 0.18)),
        BrowserShortcut(id: "weibo", title: "微博", url: "https://m.weibo.cn", symbol: "bubble.left.and.bubble.right.fill", tint: Color(red: 0.96, green: 0.36, blue: 0.24)),
        BrowserShortcut(id: "baidu", title: "百度", url: "https://m.baidu.com", symbol: "globe.asia.australia.fill", tint: Color(red: 0.24, green: 0.48, blue: 0.96))
    ]
}

// MARK: - 浏览器页面

struct BrowserPage: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var library: Shelf
    let isActive: Bool
    let exitToHome: () -> Void
    @AppStorage("browserSearchEngine") private var searchEngine = "baidu"
    @AppStorage("browserAutoOpen") private var autoOpen = true
    @State private var homeQuery = ""
    @State private var editingAddress = false
    @State private var addressDraft = ""
    @State private var showMenu = false
    @State private var showSources = false
    @State private var resolving = false
    @State private var notice: String?
    @FocusState private var homeFocused: Bool
    @FocusState private var addressFocused: Bool

    private var engine: BrowserSearchEngine { BrowserSearchEngine.from(searchEngine) }

    var body: some View {
        ZStack(alignment: .top) {
            Color.canvas.ignoresSafeArea()
            BrowserWebView(model: model)
                .opacity(model.isHome ? 0 : 1)
            if model.isHome {
                BrowserHomeView(engine: engine,
                                onSelectEngine: { showMenu = true },
                                onShortcut: { shortcut in
                                    Haptics.selection()
                                    model.load(shortcut.url, engine: searchEngine)
                                })
            }
            topBar
            bottomOverlay
            if resolving { resolvingBadge }
            if let text = notice { noticeBadge(text) }
        }
        .onChange(of: model.playToken) { _, _ in
            guard isActive, let source = model.pendingPlay else { return }
            openNative(source)
        }
        .onChange(of: isActive) { _, active in
            if !active {
                model.pauseWebMedia()
                homeFocused = false
                addressFocused = false
                editingAddress = false
            }
        }
        .onChange(of: model.isHome) { _, home in
            if home { editingAddress = false }
        }
        .sheet(isPresented: $showMenu) {
            BrowserMenuSheet(model: model)
        }
        .sheet(isPresented: $showSources) {
            BrowserSourceSheet(model: model, onPlay: { source in
                openNative(source)
            })
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                Haptics.selection()
                exitToHome()
            } label: {
                Image(systemName: "film")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.ink)
                    .frame(width: 38, height: 40)
                    .glassCircle()
            }
            .buttonStyle(Press())
            .accessibilityLabel("返回影视")

            if model.isHome {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextField("搜索或输入网址", text: $homeQuery)
                        .textFieldStyle(.plain)
                        .focused($homeFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { submitHome() }
                    if !homeQuery.isEmpty {
                        Button {
                            homeQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                .glassCapsule()
            } else if editingAddress {
                HStack(spacing: 8) {
                    TextField("搜索或输入网址", text: $addressDraft)
                        .textFieldStyle(.plain)
                        .focused($addressFocused)
                        .submitLabel(.go)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { submitAddress() }
                    Button("取消") {
                        editingAddress = false
                        addressFocused = false
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.rose)
                }
                .padding(.horizontal, 14)
                .frame(height: 40)
                .glassCapsule()
            } else {
                Button {
                    beginAddressEdit()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.urlText.hasPrefix("https://") ? "lock.fill" : "globe")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(addressText)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .glassCapsule()
                }
                .buttonStyle(.plain)

                Button {
                    if model.isLoading { model.stop() } else { model.reload() }
                } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 38, height: 40)
                        .glassCircle()
                }
                .buttonStyle(Press())
                .accessibilityLabel(model.isLoading ? "停止加载" : "刷新")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .background(Color.canvas.opacity(0.94))
    }

    private var addressText: String {
        if !model.urlText.isEmpty, let url = URL(string: model.urlText) {
            var value = url.host ?? model.urlText
            if let port = url.port { value += ":\(port)" }
            if url.path != "/" { value += url.path }
            if !url.query.isNilOrEmpty { value += "?" + (url.query ?? "") }
            return value
        }
        return model.pageTitle.isEmpty ? "搜索或输入网址" : model.pageTitle
    }

    private var bottomOverlay: some View {
        VStack(spacing: 8) {
            Spacer()
            if !model.errorText.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.rose)
                    Text(model.errorText)
                        .font(.caption)
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("重试") {
                        model.errorText = ""
                        model.reload()
                    }
                    .font(.caption.bold())
                    .foregroundStyle(Color.rose)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .glass(14)
                .padding(.horizontal, 14)
            }
            if !model.isHome, let source = model.bannerSource {
                videoBanner(source)
            }
            bottomBar
        }
        .padding(.bottom, 4)
    }

    private func videoBanner(_ source: BrowserVideoSource) -> some View {
        Button {
            openNative(source)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(Color.rose.opacity(0.20)).frame(width: 34, height: 34)
                    Image(systemName: "play.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.rose)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("发现视频源").font(.caption.bold()).foregroundStyle(Color.ink)
                    Text(source.badge).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("用清禾播放").font(.caption.bold()).foregroundStyle(Color.rose)
            }
            .padding(.horizontal, 12)
            .frame(height: 54)
            .glass(18, selected: true)
            .padding(.horizontal, 16)
        }
        .buttonStyle(Press())
    }

    private var bottomBar: some View {
        HStack(spacing: 4) {
            browserAction("chevron.left", "后退", enabled: model.canGoBack) { model.back() }
            browserAction("chevron.right", "前进", enabled: model.canGoForward) { model.forward() }
            browserAction("house", "起始页", enabled: !model.isHome) { model.goHome() }
            Button {
                Haptics.selection()
                showSources = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 20, weight: .medium))
                    if !model.videos.isEmpty {
                        Text("\(min(model.videos.count, 99))")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(Color.rose, in: Capsule())
                            .offset(x: 9, y: -7)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .foregroundStyle(model.videos.isEmpty ? Color.ink.opacity(0.45) : Color.rose)
                .contentShape(Rectangle())
            }
            .buttonStyle(Press())
            .accessibilityLabel("视频源")
            browserAction("ellipsis", "菜单", enabled: true) { showMenu = true }
        }
        .padding(5)
        .glassDock()
        .padding(.horizontal, 16)
    }

    private func browserAction(_ symbol: String, _ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .foregroundStyle(enabled ? Color.ink : Color.ink.opacity(0.28))
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .disabled(!enabled)
        .accessibilityLabel(title)
    }

    private var resolvingBadge: some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                ProgressView().tint(.white)
                Text("正在解析视频源…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(Color.black.opacity(0.78), in: Capsule())
            .padding(.bottom, 120)
        }
    }

    private func noticeBadge(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Color.black.opacity(0.80), in: Capsule())
                .padding(.bottom, 120)
        }
    }

    private func submitHome() {
        let value = homeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Haptics.selection()
        homeFocused = false
        model.search(value, engine: searchEngine)
        homeQuery = ""
    }

    private func beginAddressEdit() {
        addressDraft = model.urlText
        editingAddress = true
        DispatchQueue.main.async { addressFocused = true }
    }

    private func submitAddress() {
        let value = addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { editingAddress = false; return }
        Haptics.selection()
        addressFocused = false
        editingAddress = false
        model.load(value, engine: searchEngine)
    }

    private func openNative(_ source: BrowserVideoSource) {
        guard !resolving else { return }
        resolving = true
        notice = nil
        model.pauseWebMedia()
        Haptics.impact()
        Task {
            let direct = await BrowserVideoResolver.resolve(source)
            await MainActor.run {
                resolving = false
                guard let direct else {
                    showNotice("没有解析到可播放的视频直链")
                    return
                }
                let session = makeSession(source: source, direct: direct)
                library.begin(session)
            }
        }
    }

    private func makeSession(source: BrowserVideoSource, direct: String) -> PlaybackSession {
        let host = URL(string: source.pageURL)?.host ?? URL(string: source.url)?.host ?? "网页"
        var title = source.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = host }
        let poster = URL(string: source.poster)
        let episode = Episode(number: 1, title: source.quality.isEmpty ? source.kind : source.quality)
        let show = Series(title: title, poster: poster, backdrop: poster, episodes: [episode], kind: "movie")
        var headers: [String: String] = ["User-Agent": BrowserModel.userAgent]
        if !source.pageURL.isEmpty { headers["Referer"] = source.pageURL }
        let line = Line(site: Site(name: "浏览器", api: "browser://\(host)"),
                        flag: "网页直链",
                        drive: "直连",
                        items: [1: direct],
                        art: poster,
                        direct: true,
                        headers: headers)
        return PlaybackSession(show: show, lines: [line], start: 1, preferred: line.id, recordHistory: false)
    }

    private func showNotice(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            await MainActor.run {
                if notice == text { notice = nil }
            }
        }
    }
}

// MARK: - 浏览器起始页

struct BrowserHomeView: View {
    let engine: BrowserSearchEngine
    let onSelectEngine: () -> Void
    let onShortcut: (BrowserShortcut) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("简洁浏览")
                        .font(.system(size: 28, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.ink)
                    Text("搜一下，或输入网址。网页视频自动用清禾播放器打开，不写入观看历史。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)

                Button(action: onSelectEngine) {
                    HStack(spacing: 8) {
                        Image(systemName: engine.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.rose)
                        Text("当前搜索引擎 · \(engine.title)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.ink)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .glassCapsule()
                }
                .buttonStyle(Press())

                VStack(alignment: .leading, spacing: 12) {
                    Text("快捷访问")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(BrowserShortcut.all) { item in
                            Button {
                                onShortcut(item)
                            } label: {
                                VStack(spacing: 7) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                                            .fill(item.tint.opacity(0.18))
                                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                                            .stroke(item.tint.opacity(0.30), lineWidth: 0.8)
                                        Image(systemName: item.symbol)
                                            .font(.system(size: 20, weight: .semibold))
                                            .foregroundStyle(item.tint)
                                    }
                                    .frame(width: 54, height: 54)
                                    Text(item.title)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Color.ink)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(Press())
                        }
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.rose)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("网页视频自动识别")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.ink)
                        Text("点网页里的播放键时自动解析视频源，交给清禾原生播放器；不经过网页播放，也不会记入「继续观看」。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .glass(18)
            }
            .padding(.horizontal, 18)
            .padding(.top, 78)
            .padding(.bottom, 130)
        }
    }
}

// MARK: - 浏览器设置 / 视频源列表

struct BrowserMenuSheet: View {
    @ObservedObject var model: BrowserModel
    @AppStorage("browserSearchEngine") private var searchEngine = "baidu"
    @AppStorage("browserAutoOpen") private var autoOpen = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("浏览器设置")
                        .font(.title3.bold())
                        .foregroundStyle(Color.ink)
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 32, height: 32)
                            .glassCircle()
                    }
                    .buttonStyle(Press())
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("搜索引擎")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(BrowserSearchEngine.allCases) { item in
                            Button {
                                searchEngine = item.rawValue
                            } label: {
                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(searchEngine == item.rawValue ? Color.rose : Color.ink)
                                    .padding(.horizontal, 11)
                                    .frame(height: 34)
                                    .glassCapsule(selected: searchEngine == item.rawValue)
                            }
                            .buttonStyle(Press())
                        }
                    }
                }

                Toggle(isOn: $autoOpen) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("自动识别视频并播放")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.ink)
                        Text("网页开始播放时自动解析视频源，并交给清禾播放器")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Color.rose)

                VStack(spacing: 8) {
                    menuRow("刷新页面", "arrow.clockwise") {
                        model.reload()
                        dismiss()
                    }
                    menuRow("回到浏览器起始页", "house") {
                        model.goHome()
                        dismiss()
                    }
                    menuRow("复制当前链接", "doc.on.doc") {
                        UIPasteboard.general.string = model.urlText
                        dismiss()
                    }
                    if let url = model.currentURL, !model.isHome {
                        menuRow("在 Safari 打开", "safari") {
                            UIApplication.shared.open(url)
                            dismiss()
                        }
                    }
                }
            }
            .padding(20)
            .padding(.top, 6)
        }
        .background(Color.canvas.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func menuRow(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.rose)
                    .frame(width: 26)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.ink)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .glass(14)
        }
        .buttonStyle(Press())
    }
}

struct BrowserSourceSheet: View {
    @ObservedObject var model: BrowserModel
    let onPlay: (BrowserVideoSource) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("识别到的视频源")
                            .font(.title3.bold())
                            .foregroundStyle(Color.ink)
                        Text(model.videos.isEmpty ? "当前页面还没有识别到视频" : "共 \(model.videos.count) 个，选一个用清禾播放")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.ink)
                            .frame(width: 32, height: 32)
                            .glassCircle()
                    }
                    .buttonStyle(Press())
                }

                if model.videos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "play.slash")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Color.rose)
                        Text("在网页里点一下播放键，或者等页面加载完成，清禾会自动嗅探视频源。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glass(16)
                } else {
                    ForEach(model.videos) { item in
                        Button {
                            onPlay(item)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.rose.opacity(0.16))
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(Color.rose)
                                }
                                .frame(width: 42, height: 42)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.badge)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.ink)
                                        .lineLimit(1)
                                    Text(item.host)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(item.url)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary.opacity(0.82))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                Text("播放")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.rose)
                            }
                            .padding(12)
                            .glass(16)
                        }
                        .buttonStyle(Press())
                    }
                }
            }
            .padding(18)
        }
        .background(Color.canvas.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self == nil || self == "" }
}
