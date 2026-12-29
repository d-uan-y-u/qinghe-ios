import Foundation
import SwiftUI

// MARK: - 在线弹幕 / 在线字幕（B站公开接口 + 弹弹play 兼容服务 + OpenSubtitles 开放 API）

struct DanmakuItem: Identifiable {
    let id: Int
    let time: Double
    let text: String
    let color: UInt32
    let mode: Int
}

struct OnlineSubCue: Identifiable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
}

struct BiliVideo {
    let bvid: String
    let aid: Int64
    let cid: Int64
    let title: String
    let duration: Double
    let play: Int
}

enum OnlineContent {
    private static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 75
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private static func request(_ url: URL, referer: String? = nil, cookie: String? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        return req
    }
    private static func json(_ url: URL, referer: String? = nil, cookie: String? = nil, headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> [String: Any] {
        var req = request(url, referer: referer, cookie: cookie)
        if let timeout { req.timeoutInterval = timeout }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "QingheOnline", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "QingheOnline", code: -2, userInfo: [NSLocalizedDescriptionKey: "返回内容不是有效 JSON"])
        }
        return object
    }
    private static func postJSON(_ url: URL, body: [String: Any], referer: String? = nil, headers: [String: String] = [:]) async throws -> [String: Any] {
        var req = request(url, referer: referer)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "QingheOnline", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "QingheOnline", code: -2, userInfo: [NSLocalizedDescriptionKey: "返回内容不是有效 JSON"])
        }
        return object
    }
    private static func text(_ url: URL, referer: String? = nil, cookie: String? = nil, headers: [String: String] = [:]) async throws -> Data {
        var req = request(url, referer: referer, cookie: cookie)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "QingheOnline", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return data
    }

    // MARK: Bilibili 公开接口（无需账号密钥）
    private static func biliCookie() async throws -> String {
        let url = URL(string: "https://api.bilibili.com/x/frontend/finger/spi")!
        let obj = try await json(url, referer: "https://www.bilibili.com/")
        guard let data = obj["data"] as? [String: Any], let buvid = data["b_3"] as? String, !buvid.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -3, userInfo: [NSLocalizedDescriptionKey: "B站接口暂时不可用"])
        }
        return "buvid3=\(buvid)"
    }

    static func biliVideo(show: Series, episode: Int) async throws -> BiliVideo {
        let cookie = try await biliCookie()
        let title = show.title.baseTitle
        var queries = show.isMovie ? ["\(title) 电影", title] : ["\(title) 第\(episode)集", "\(title) 第\(episode)话", title]
        var candidates: [[String: Any]] = []
        for q in queries {
            guard !q.trimmed.isEmpty else { continue }
            var parts = URLComponents(string: "https://api.bilibili.com/x/web-interface/search/type")!
            parts.queryItems = [URLQueryItem(name: "search_type", value: "video"), URLQueryItem(name: "keyword", value: q), URLQueryItem(name: "page", value: "1")]
            guard let url = parts.url else { continue }
            let obj = try await json(url, referer: "https://www.bilibili.com/", cookie: cookie)
            if let data = obj["data"] as? [String: Any], let rows = data["result"] as? [[String: Any]], !rows.isEmpty {
                candidates = rows; break
            }
        }
        guard !candidates.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -4, userInfo: [NSLocalizedDescriptionKey: "B站没有搜到《\(title)》对应的视频，弹幕暂时没有匹配上"])
        }
        let key = title.canonical
        let epMarks = ["第\(episode)集", "第\(episode)话", "第\(episode)期", "EP\(episode)", "E\(episode)"]
        let targetMin = show.duration.flatMap { Int($0.prefix { $0.isNumber }) } ?? (show.isMovie ? 100 : 42)
        var ranked: [(row: [String: Any], score: Double)] = []
        for row in candidates {
            let rawTitle = row["title"] as? String ?? ""
            let clean = stripHTML(rawTitle)
            let canon = clean.canonical
            guard canon.contains(key) || key.contains(canon) else { continue }
            let dur = parseClock(row["duration"] as? String ?? "")
            guard dur >= 60 else { continue }
            var score = 40.0
            if epMarks.contains(where: { clean.range(of: $0, options: .caseInsensitive) != nil }) { score += 55 }
            if episode == 1, clean.contains("合集") || clean.contains("全集") || clean.contains("完整版") { score += 18 }
            if show.isMovie, clean.contains("电影") || clean.contains("完整版") { score += 12 }
            score -= min(50, abs(Double(targetMin) * 60 - dur) / 60 * 0.7)
            let play = parsePlay(row["play"] ?? 0)
            score += min(15, log10(Double(max(play, 1))) * 2)
            ranked.append((row, score))
        }
        guard let best = ranked.sorted(by: { $0.score > $1.score }).first,
              let bvid = best.row["bvid"] as? String, !bvid.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -5, userInfo: [NSLocalizedDescriptionKey: "B站的搜索结果与《\(title)》匹配度太低，可换一个线路后再试弹幕"])
        }
        let viewURL = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)")!
        let view = try await json(viewURL, referer: "https://www.bilibili.com/", cookie: cookie)
        guard let data = view["data"] as? [String: Any],
              let cid = int64(data["cid"]), cid > 0,
              let aid = int64(data["aid"]), aid > 0 else {
            throw NSError(domain: "QingheOnline", code: -6, userInfo: [NSLocalizedDescriptionKey: "B站视频信息获取失败"])
        }
        let duration = Double(int64(data["duration"]) ?? 0)
        let cleanTitle = data["title"] as? String ?? stripHTML(best.row["title"] as? String ?? bvid)
        return BiliVideo(bvid: bvid, aid: aid, cid: cid, title: cleanTitle, duration: duration, play: parsePlay(best.row["play"] ?? 0))
    }

    static func bilibiliDanmaku(_ video: BiliVideo) async throws -> [DanmakuItem] {
        let cookie = try await biliCookie()
        let url = URL(string: "https://api.bilibili.com/x/v1/dm/list.so?oid=\(video.cid)")!
        let data = try await text(url, referer: "https://www.bilibili.com/video/\(video.bvid)/", cookie: cookie)
        let xml = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        guard let regex = try? NSRegularExpression(pattern: "<d p=\"([^\"]+)\">([\\s\\S]*?)</d>") else { return [] }
        let ns = xml as NSString
        var items: [DanmakuItem] = []
        let maxTime = max(video.duration, 7200) + 20
        for (idx, match) in regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).enumerated() {
            guard match.numberOfRanges >= 3 else { continue }
            let p = ns.substring(with: match.range(at: 1)).split(separator: ",").map(String.init)
            guard p.count >= 4, let t = Double(p[0]), t >= 0, t <= maxTime else { continue }
            let mode = Int(p[1]) ?? 1
            let color = UInt32(p[3]) ?? 0xFFFFFF
            let body = unescapeXML(ns.substring(with: match.range(at: 2))).trimmed
            guard !body.isEmpty, body.count <= 90 else { continue }
            items.append(DanmakuItem(id: idx, time: t, text: body, color: color, mode: mode))
            if items.count >= 4000 { break }
        }
        return items.sorted { $0.time < $1.time }
    }

    // MARK: 腾讯视频公开接口（搜索 → 选集 → 弹幕分段，无需账号密钥）
    private static func anyString(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        if let i = value as? Int { return String(i) }
        if let d = value as? Double { return String(Int(d)) }
        return ""
    }
    private static func anyDouble(_ value: Any?) -> Double {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s.trimmed) ?? 0 }
        return 0
    }
    private static func titleSeason(_ raw: String) -> Int? {
        let clean = stripHTML(raw)
        if let s = clean.seasonNumber { return s }
        if let tail = clean.capture("(?:^|[^0-9])([0-9]{1,2})$"), let n = Int(tail), n > 0, n < 50 { return n }
        return nil
    }
    private static func tencentEpisodeNumber(_ raw: String) -> Int? {
        let clean = raw.trimmed
        if let n = Int(clean) { return n }
        if let cap = clean.capture("第\\s*([零〇一二两三四五六七八九十百\\d]+)\\s*[集期话]"), let n = String.numeric(cap) { return n }
        if let cap = clean.capture("(?i)(?:EP|E)\\s*(\\d{1,4})"), let n = Int(cap) { return n }
        return nil
    }

    static func tencentDanmaku(show: Series, episode: Int) async throws -> (title: String, items: [DanmakuItem]) {
        let base = show.title.baseTitle
        let query = show.season > 1 ? show.displayName : (show.isMovie ? base : base)
        var body: [String: Any] = [
            "version": "25071701", "clientType": 1, "filterValue": "", "uuid": UUID().uuidString,
            "query": query, "retry": 0, "pagenum": 0, "isPrefetch": true, "pagesize": 30,
            "queryFrom": 0, "searchDatakey": "", "transInfo": "", "isneedQc": true, "preQid": "",
            "adClientInfo": "", "extraInfo": ["multi_terminal_pc": "1", "themeType": "1", "sugRelatedIds": "{}", "appVersion": ""]
        ]
        if query != base { body["query"] = query }
        guard let searchURL = URL(string: "https://pbaccess.video.qq.com/trpc.videosearch.mobile_search.MultiTerminalSearch/MbSearch?vplatform=2") else {
            throw NSError(domain: "QingheOnline", code: -20, userInfo: [NSLocalizedDescriptionKey: "腾讯视频搜索地址无效"])
        }
        let headers = ["Origin": "https://v.qq.com", "Referer": "https://v.qq.com/"]
        let search = try await postJSON(searchURL, body: body, referer: "https://v.qq.com/", headers: headers)
        let data = search["data"] as? [String: Any] ?? [:]
        var rows: [[String: Any]] = []
        if let boxes = data["areaBoxList"] as? [[String: Any]],
           let box = boxes.first(where: { anyString($0["boxId"]) == "MainNeed" }),
           let list = box["itemList"] as? [[String: Any]] {
            rows = list
        } else if let normal = data["normalList"] as? [String: Any], let list = normal["itemList"] as? [[String: Any]] {
            rows = list
        }
        let targetKey = base.canonical
        var ranked: [(cid: String, title: String, score: Double)] = []
        for row in rows {
            let info = row["videoInfo"] as? [String: Any] ?? [:]
            let clean = stripHTML(anyString(info["title"]))
            guard !clean.isEmpty else { continue }
            let canon = clean.baseTitle.canonical
            guard !targetKey.isEmpty, (canon == targetKey || canon.contains(targetKey) || targetKey.contains(canon)) else { continue }
            let sites = info["episodeSites"] as? [[String: Any]] ?? []
            guard !sites.isEmpty, let cid = row["doc"] as? [String: Any], !anyString(cid["id"]).isEmpty else { continue }
            var score = 55.0
            let candidateSeason = titleSeason(clean) ?? 1
            if candidateSeason == show.season { score += 75 } else if show.season > 1 { score -= 55 } else { score -= 45 }
            if show.season > 1 && clean.contains("第\(show.season)季") { score += 18 }
            let year = anyString(info["year"])
            if !show.year.isEmpty, year != "0", !year.isEmpty {
                if year == show.year { score += 25 } else if show.season <= 1 { score -= 12 }
            }
            let type = anyString(info["typeName"])
            if show.isMovie {
                if type.contains("电影") { score += 45 } else if !type.isEmpty { score -= 35 }
            } else {
                if type.contains("电影") { score -= 45 } else if !type.isEmpty { score += 16 }
            }
            score += min(10, Double(anyDouble(sites.first?["totalEpisode"])) / 40)
            ranked.append((cid: anyString(cid["id"]), title: clean, score: score))
        }
        guard let picked = ranked.sorted(by: { $0.score > $1.score }).first else {
            throw NSError(domain: "QingheOnline", code: -21, userInfo: [NSLocalizedDescriptionKey: "腾讯视频没有搜到《\(base)》\(show.season > 1 ? " 第\(show.season)季" : "") 对应的剧集"])
        }
        guard let pageURL = URL(string: "https://pbaccess.video.qq.com/trpc.universal_backend_service.page_server_rpc.PageServer/GetPageData?video_appid=3000010&vversion_name=8.2.96&vversion_platform=2") else {
            throw NSError(domain: "QingheOnline", code: -22, userInfo: [NSLocalizedDescriptionKey: "腾讯视频选集地址无效"])
        }
        var episodes: [(number: Int?, title: String, vid: String)] = []
        for page in 0..<4 {
            let pbody: [String: Any] = [
                "has_cache": 1,
                "pageParams": [
                    "cid": picked.cid, "lid": "0", "vid": "", "req_from": "web_mobile",
                    "page_type": "detail_operation", "page_id": "vsite_episode_list", "id_type": "1",
                    "page_size": "100",
                    "page_context": "episode_begin=\(page * 100 + 1)&episode_end=\((page + 1) * 100)&episode_step=100"
                ]
            ]
            let pageJSON = try await postJSON(pageURL, body: pbody, referer: "https://v.qq.com/", headers: headers)
            let pd = pageJSON["data"] as? [String: Any] ?? [:]
            let modules = pd["module_list_datas"] as? [[String: Any]] ?? []
            var batch: [(number: Int?, title: String, vid: String)] = []
            for module in modules {
                for part in module["module_datas"] as? [[String: Any]] ?? [] {
                    let lists = part["item_data_lists"] as? [String: Any] ?? [:]
                    for row in lists["item_datas"] as? [[String: Any]] ?? [] {
                        let params = row["item_params"] as? [String: Any] ?? [:]
                        if anyString(params["is_trailer"]) == "1" { continue }
                        let vid = anyString(params["vid"])
                        guard !vid.isEmpty else { continue }
                        let title = anyString(params["title"])
                        let playTitle = anyString(params["play_title"])
                        let number = tencentEpisodeNumber(title) ?? tencentEpisodeNumber(playTitle)
                        batch.append((number: number, title: playTitle.isEmpty ? title : playTitle, vid: vid))
                    }
                }
            }
            episodes.append(contentsOf: batch)
            if batch.count < 100 { break }
        }
        guard !episodes.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -23, userInfo: [NSLocalizedDescriptionKey: "腾讯视频《\(picked.title)》没有可用的正片分集"])
        }
        let chosen: (number: Int?, title: String, vid: String)?
        if show.isMovie {
            chosen = episodes.first
        } else {
            chosen = episodes.first(where: { $0.number == episode }) ?? (episode >= 1 && episode <= episodes.count ? episodes[episode - 1] : nil)
        }
        guard let target = chosen else {
            throw NSError(domain: "QingheOnline", code: -24, userInfo: [NSLocalizedDescriptionKey: "腾讯视频《\(picked.title)》没有第 \(episode) 集"])
        }
        let baseURL = URL(string: "https://dm.video.qq.com/barrage/base/\(target.vid)")!
        let baseJSON = try await json(baseURL, referer: "https://v.qq.com/", headers: headers)
        let index = baseJSON["segment_index"] as? [String: Any] ?? [:]
        let names = index.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.compactMap { key -> String? in
            let row = index[key] as? [String: Any]
            let name = anyString(row?["segment_name"])
            return name.isEmpty ? nil : name
        }
        guard !names.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -25, userInfo: [NSLocalizedDescriptionKey: "腾讯视频这一集暂时没有弹幕"])
        }
        var items: [DanmakuItem] = []
        let limited = Array(names.prefix(100))
        for start in stride(from: 0, to: limited.count, by: 6) {
            if Task.isCancelled { break }
            let chunk = Array(limited[start..<min(start + 6, limited.count)])
            await withTaskGroup(of: [DanmakuItem].self) { group in
                for name in chunk {
                    group.addTask {
                        guard let url = URL(string: "https://dm.video.qq.com/barrage/segment/\(target.vid)/\(name)") else { return [] }
                        guard let obj = try? await json(url, referer: "https://v.qq.com/", headers: headers) else { return [] }
                        let rows = obj["barrage_list"] as? [[String: Any]] ?? []
                        var local: [DanmakuItem] = []
                        for row in rows {
                            let text = anyString(row["content"]).trimmed
                            guard !text.isEmpty, text.count <= 90 else { continue }
                            let t = anyDouble(row["time_offset"]) / 1000
                            guard t >= 0 else { continue }
                            var color: UInt32 = 0xFFFFFF
                            let styleText = anyString(row["content_style"])
                            if !styleText.isEmpty, let data = styleText.data(using: .utf8),
                               let style = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                                let gradients = style["gradient_colors"] as? [String] ?? []
                                let hex = (gradients.first ?? anyString(style["color"])).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                                if let v = UInt32(hex, radix: 16) { color = v & 0xFFFFFF }
                            }
                            local.append(DanmakuItem(id: 0, time: t, text: text, color: color, mode: 1))
                        }
                        return local
                    }
                }
                for await chunkItems in group { items.append(contentsOf: chunkItems) }
            }
            if items.count >= 4000 { break }
        }
        let ordered = Array(items.sorted { $0.time < $1.time }.prefix(4000))
        var reindexed: [DanmakuItem] = []
        reindexed.reserveCapacity(ordered.count)
        for (i, item) in ordered.enumerated() {
            reindexed.append(DanmakuItem(id: i, time: item.time, text: item.text, color: item.color, mode: item.mode))
        }
        guard !reindexed.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -26, userInfo: [NSLocalizedDescriptionKey: "腾讯视频这一集暂时没有弹幕"])
        }
        return (title: "\(picked.title) · \(target.title)", items: reindexed)
    }

    // MARK: 弹弹play 兼容服务（danmu_api / misaka 等开源后端）
    private static func apiRoot(_ raw: String) -> String {
        var value = raw.trimmed
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix("/api/v2") { value.removeLast(7) }
        if value.hasSuffix("/danmusearch") { value.removeLast("/danmusearch".count) }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }
    private static func customTimeoutMessage(_ seconds: Int) -> NSError {
        NSError(domain: "QingheOnline", code: -14, userInfo: [NSLocalizedDescriptionKey: "弹幕接口请求超时（\(seconds) 秒），请检查接口是否能访问或稍后重试"])
    }

    static func customDanmaku(show: Series, episode: Int, base: String) async throws -> [DanmakuItem] {
        let root = apiRoot(base)
        var comps = URLComponents(string: root + "/api/v2/search/episodes")
        comps?.queryItems = [URLQueryItem(name: "anime", value: show.title.baseTitle)]
        guard !root.isEmpty, let url = comps?.url else {
            throw NSError(domain: "QingheOnline", code: -7, userInfo: [NSLocalizedDescriptionKey: "弹幕接口地址无效"])
        }
        let obj: [String: Any]
        do {
            obj = try await json(url, timeout: 45)
        } catch let error as URLError where error.code == .timedOut {
            throw customTimeoutMessage(45)
        }
        let animes = obj["animes"] as? [[String: Any]] ?? []
        var chosenEpisode: Int64? = nil
        let marks = ["第\(episode)集", "第\(episode)话", "EP\(episode)", "E\(episode)"]
        for anime in animes {
            let eps = anime["episodes"] as? [[String: Any]] ?? []
            if let hit = eps.first(where: { row in
                let title = row["episodeTitle"] as? String ?? ""
                return marks.contains(where: { title.range(of: $0, options: .caseInsensitive) != nil })
            }), let id = int64(hit["episodeId"]) {
                chosenEpisode = id; break
            }
            if chosenEpisode == nil, episode > 0, episode <= eps.count, let id = int64(eps[episode - 1]["episodeId"]) {
                chosenEpisode = id; break
            }
        }
        guard let epID = chosenEpisode, let commentURL = URL(string: "\(root)/api/v2/comment/\(epID)?format=json&duration=true") else {
            throw NSError(domain: "QingheOnline", code: -8, userInfo: [NSLocalizedDescriptionKey: "弹幕服务没有匹配到这一集"])
        }
        let result: [String: Any]
        do {
            result = try await json(commentURL, timeout: 45)
        } catch let error as URLError where error.code == .timedOut {
            throw customTimeoutMessage(45)
        }
        let rows = result["comments"] as? [[String: Any]] ?? []
        var items: [DanmakuItem] = []
        for (idx, row) in rows.enumerated() {
            let p = (row["p"] as? String ?? "").split(separator: ",").map(String.init)
            guard p.count >= 4, let t = Double(p[0]) else { continue }
            let text = (row["m"] as? String ?? "").trimmed
            guard !text.isEmpty else { continue }
            items.append(DanmakuItem(id: idx, time: t, text: text, color: UInt32(p[3]) ?? 0xFFFFFF, mode: Int(p[1]) ?? 1))
            if items.count >= 4000 { break }
        }
        return items.sorted { $0.time < $1.time }
    }

    // MARK: 猫源自带弹幕接口（从猫源配置里读取出来的 danmaku 字段）
    /// 猫源本机自带的弹幕接口（/danmusearch、/danmu/auto 等），由 Runtime 里的猫源脚本直接提供，可以正常调用。
    static func catEntryIsLocalBuiltin(_ url: String) -> Bool {
        let lower = url.trimmed.lowercased()
        guard !lower.isEmpty else { return false }
        let local = lower.contains("127.0.0.1") || lower.contains("localhost") || lower.contains("::1")
        guard local else { return false }
        return lower.contains("/danmusearch") || lower.contains("/danmu")
    }
    /// 空壳接口：地址为空、相对路径或指向本机中转（127.0.0.1 / localhost / 局域网），本身没有独立弹幕后端。
    /// 例外：本机猫源自己的 /danmusearch、/danmu 接口是可用的内置弹幕后端，不算空壳。
    static func catEntryIsShell(_ url: String) -> Bool {
        let lower = url.trimmed.lowercased()
        if lower.isEmpty { return true }
        if lower.hasPrefix("/") || lower.hasPrefix("./") { return true }
        if catEntryIsLocalBuiltin(lower) { return false }
        if lower.contains("127.0.0.1") || lower.contains("localhost") || lower.contains("0.0.0.0") || lower.contains("192.168.") || lower.contains("10.0.2.2") { return true }
        return false
    }
    /// 把本机猫源的弹幕地址（如 http://127.0.0.1:端口/danmusearch）归一成本机服务根地址。
    private static func catBuiltinOrigin(_ target: String) -> String? {
        guard let comps = URLComponents(string: target), let scheme = comps.scheme, let host = comps.host,
              ["127.0.0.1", "localhost", "::1"].contains(host.lowercased()) else { return nil }
        let path = comps.path.lowercased()
        guard path.contains("danmu") || path.isEmpty || path == "/" else { return nil }
        var origin = "\(scheme)://\(host)"
        if let port = comps.port { origin += ":\(port)" }
        return origin
    }
    /// 越完善分越高：远程地址 > 本机壳子；同时带剧名和集数占位符的模板最完整。
    static func catEntryScore(name: String, url: String) -> Int {
        let lower = url.lowercased()
        var score = 0
        if !catEntryIsShell(url) { score += 100 }
        if lower.hasPrefix("https://") { score += 6 }
        if lower.contains("{name}") || lower.contains("{title}") || lower.contains("{keyword}") { score += 20 }
        if lower.contains("{episode}") || lower.contains("{ep}") || lower.contains("{episodenumber}") { score += 20 }
        if lower.contains("danmaku") || lower.contains("danmu") || lower.contains("弹幕") { score += 8 }
        if lower.contains("api") { score += 3 }
        if !name.trimmed.isEmpty { score += 2 }
        return score
    }
    static func rankedCatDanmaku(_ list: [CatDanmaku], shell: Bool) -> [CatDanmaku] {
        list.filter { catEntryIsShell($0.url) == shell }
            .sorted { catEntryScore(name: $0.name, url: $0.url) > catEntryScore(name: $1.name, url: $1.url) }
    }
    private static func queryEnc(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) ?? value
    }
    static func catDanmaku(show: Series, episode: Int, entry: CatDanmaku) async throws -> [DanmakuItem] {
        var target = entry.url.trimmed
        if target.isEmpty { throw NSError(domain: "QingheOnline", code: -50, userInfo: [NSLocalizedDescriptionKey: "猫源弹幕接口地址为空"]) }
        if target.hasPrefix("//") { target = "https:" + target }
        if target.contains("{") {
            // FongMi / TVBox 风格模板：{name} {episode} / {ep} 等占位符直接替换后请求。
            let title = show.title.baseTitle
            let pairs: [(String, String)] = [
                ("{episodeNumber}", "\(episode)"), ("{episode}", "\(episode)"), ("{ep}", "\(episode)"),
                ("{name}", queryEnc(title)), ("{title}", queryEnc(title)), ("{keyword}", queryEnc(title)),
                ("{season}", "\(max(1, show.season))"), ("{year}", show.year ?? "")
            ]
            for (token, value) in pairs {
                target = target.replacingOccurrences(of: token, with: value, options: .caseInsensitive)
            }
            guard target.hasPrefix("http://") || target.hasPrefix("https://"), let url = URL(string: target) else {
                throw NSError(domain: "QingheOnline", code: -51, userInfo: [NSLocalizedDescriptionKey: "猫源弹幕接口地址无效"])
            }
            let data = try await rawData(url)
            let items = parseDanmakuPayload(data)
            if items.isEmpty {
                throw NSError(domain: "QingheOnline", code: -52, userInfo: [NSLocalizedDescriptionKey: "\(entry.name)：没有返回可识别的弹幕"])
            }
            return items
        }
        // 本机猫源自带的 /danmusearch 接口：直接走它的 /danmu/auto?name=剧名&episode=集数（返回标准 XML 弹幕），
        // 失败再用根地址的 /api/v2 代理兜底。旧逻辑会拼成 /danmusearch/api/v2/... 导致 404。
        if let origin = catBuiltinOrigin(target) {
            var comps = URLComponents(string: origin + "/danmu/auto")
            comps?.queryItems = [
                URLQueryItem(name: "name", value: show.title.baseTitle),
                URLQueryItem(name: "episode", value: "\(episode)")
            ]
            if let autoURL = comps?.url {
                do {
                    let data = try await rawData(autoURL, timeout: 60)
                    let items = parseDanmakuPayload(data)
                    if !items.isEmpty { return items }
                } catch {
                    // 继续尝试下面的兼容代理
                }
            }
            if let items = try? await customDanmaku(show: show, episode: episode, base: origin), !items.isEmpty {
                return items
            }
            throw NSError(domain: "QingheOnline", code: -53, userInfo: [NSLocalizedDescriptionKey: "\(entry.name)：猫源内置弹幕没有匹配到《\(show.title.baseTitle)》第\(episode)集"])
        }
        // 没有占位符的地址当作弹弹Play 兼容服务根地址（danmu_api / misaka / LogVar 等），按剧名+集数匹配。
        return try await customDanmaku(show: show, episode: episode, base: target)
    }
    private static func rawData(_ url: URL, timeout: TimeInterval? = nil) async throws -> Data {
        var req = request(url)
        if let timeout { req.timeoutInterval = timeout }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "QingheOnline", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return data
    }
    private static func parseDanmakuPayload(_ data: Data) -> [DanmakuItem] {
        let text = String(data: data, encoding: .utf8) ?? ""
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") { return parseDanmakuXML(trimmed) }
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let array = object as? [Any] { return parseDanmakuArray(array) }
        if let dict = object as? [String: Any] {
            for key in ["comments", "danmaku", "danmus", "list", "items", "data", "result", "rows"] {
                if let array = dict[key] as? [Any] {
                    let parsed = parseDanmakuArray(array)
                    if !parsed.isEmpty { return parsed }
                }
                if let sub = dict[key] as? [String: Any] {
                    for inner in ["comments", "danmaku", "list", "items", "data"] {
                        if let array = sub[inner] as? [Any] {
                            let parsed = parseDanmakuArray(array)
                            if !parsed.isEmpty { return parsed }
                        }
                    }
                }
            }
        }
        return []
    }
    private static func normDanmakuTime(_ value: Double) -> Double {
        value > 100000 ? value / 1000 : value
    }
    private static func anyDouble(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }
    private static func parseDanmakuArray(_ array: [Any]) -> [DanmakuItem] {
        var items: [DanmakuItem] = []
        for row in array {
            var rawTime: Double?
            var text = ""
            var color: UInt32 = 0xFFFFFF
            var mode = 1
            if let line = row as? String {
                let parts = line.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                if parts.count == 4, let t = Double(parts[0]) {
                    rawTime = t
                    mode = Int(parts[1]) ?? 1
                    color = UInt32(parts[2]) ?? 0xFFFFFF
                    text = parts[3]
                } else if let comma = line.firstIndex(of: ","), let t = Double(line[..<comma]) {
                    rawTime = t
                    text = String(line[line.index(after: comma)...])
                }
            } else if let dict = row as? [String: Any] {
                let p = (dict["p"] as? String ?? "").split(separator: ",").map(String.init)
                rawTime = anyDouble(dict["time"]) ?? anyDouble(dict["t"]) ?? anyDouble(dict["timeMs"]).map { $0 / 1000 }
                    ?? anyDouble(dict["timestamp"]).map { normDanmakuTime($0) } ?? (p.count >= 4 ? Double(p[0]) : nil)
                if p.count >= 4 {
                    mode = Int(p[1]) ?? 1
                    color = UInt32(p[3]) ?? 0xFFFFFF
                }
                if let c = anyDouble(dict["color"]) { color = UInt32(max(0, min(16_777_215, c))) }
                if let m = anyDouble(dict["mode"]) ?? anyDouble(dict["type"]) { mode = Int(m) }
                text = (dict["text"] as? String) ?? (dict["m"] as? String) ?? (dict["content"] as? String)
                    ?? (dict["msg"] as? String) ?? (dict["message"] as? String) ?? ""
            }
            guard let time = rawTime else { continue }
            let clean = text.trimmed
            guard !clean.isEmpty else { continue }
            items.append(DanmakuItem(id: items.count, time: normDanmakuTime(max(0, time)), text: clean, color: color, mode: mode))
            if items.count >= 4000 { break }
        }
        return items.sorted { $0.time < $1.time }
    }
    private static func parseDanmakuXML(_ text: String) -> [DanmakuItem] {
        guard let regex = try? NSRegularExpression(pattern: "<d p=\"([^\"]+)\">([^<]*)</d>") else { return [] }
        let ns = text as NSString
        var items: [DanmakuItem] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 3 else { continue }
            let p = ns.substring(with: match.range(at: 1)).split(separator: ",").map(String.init)
            let raw = ns.substring(with: match.range(at: 2))
            let body = raw.removingPercentEncoding ?? raw
            guard let t = Double(p.first ?? "") else { continue }
            let clean = body.trimmed
            guard !clean.isEmpty else { continue }
            items.append(DanmakuItem(id: items.count, time: normDanmakuTime(max(0, t)), text: clean,
                                     color: p.count > 3 ? (UInt32(p[3]) ?? 0xFFFFFF) : 0xFFFFFF,
                                     mode: p.count > 1 ? (Int(p[1]) ?? 1) : 1))
            if items.count >= 4000 { break }
        }
        return items.sorted { $0.time < $1.time }
    }

    // MARK: Bilibili CC 字幕（同一匹配视频）
    static func bilibiliSubtitle(_ video: BiliVideo) async throws -> (name: String, cues: [OnlineSubCue]) {
        let cookie = try await biliCookie()
        let url = URL(string: "https://api.bilibili.com/x/player/v2?aid=\(video.aid)&cid=\(video.cid)")!
        let obj = try await json(url, referer: "https://www.bilibili.com/video/\(video.bvid)/", cookie: cookie)
        guard let data = obj["data"] as? [String: Any], let sub = data["subtitle"] as? [String: Any], let list = sub["subtitles"] as? [[String: Any]] else {
            throw NSError(domain: "QingheOnline", code: -9, userInfo: [NSLocalizedDescriptionKey: "B站该视频没有公开 CC 字幕"])
        }
        let viable = list.filter { !($0["subtitle_url"] as? String ?? "").isEmpty }
        let pick = viable.first(where: { ($0["lan"] as? String ?? "").lowercased().contains("zh") }) ?? viable.first
        guard let row = pick, var raw = row["subtitle_url"] as? String else {
            throw NSError(domain: "QingheOnline", code: -10, userInfo: [NSLocalizedDescriptionKey: "B站该视频没有可用字幕轨"])
        }
        if raw.hasPrefix("//") { raw = "https:" + raw }
        guard let subURL = URL(string: raw) else { throw NSError(domain: "QingheOnline", code: -11, userInfo: [NSLocalizedDescriptionKey: "字幕地址无效"]) }
        let payload = try await json(subURL, referer: "https://www.bilibili.com/")
        let body = payload["body"] as? [[String: Any]] ?? []
        var cues: [OnlineSubCue] = []
        for (idx, item) in body.enumerated() {
            guard let from = item["from"] as? Double, let to = item["to"] as? Double, to > from else { continue }
            let text = (item["content"] as? String ?? "").trimmed
            guard !text.isEmpty else { continue }
            cues.append(OnlineSubCue(id: idx, start: from, end: to, text: text))
        }
        guard !cues.isEmpty else { throw NSError(domain: "QingheOnline", code: -12, userInfo: [NSLocalizedDescriptionKey: "B站字幕内容为空"]) }
        let name = (row["lan_doc"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "B站 CC 字幕"
        return (name, cues)
    }

    // MARK: The Subtitle Database（公开匿名 API，无 Key，按 TMDB ID 精确匹配）
    static func theSubtitleDatabase(show: Series, episode: Int) async throws -> (name: String, cues: [OnlineSubCue]) {
        guard let tmdb = show.tmdb, tmdb > 0 else {
            throw NSError(domain: "QingheOnline", code: -30, userInfo: [NSLocalizedDescriptionKey: "The Subtitle Database 需要 TMDB ID，请先在详情页匹配 TMDB"])
        }
        let endpoint: String
        if show.isMovie {
            endpoint = "https://api.thesubtitledb.org/v1/by-tmdb/movie/\(tmdb)?lang=zh,zt,ze,en&format=srt&limit=10"
        } else {
            endpoint = "https://api.thesubtitledb.org/v1/by-tmdb/tv/\(tmdb)/season/\(show.season)/episode/\(episode)?lang=zh,zt,ze,en&format=srt&limit=10"
        }
        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "QingheOnline", code: -31, userInfo: [NSLocalizedDescriptionKey: "TSDB 字幕地址无效"])
        }
        let obj = try await json(url, headers: ["User-Agent": "QinghePlayer/1.1.0"])
        let subtitles = obj["subtitles"] as? [String: Any] ?? [:]
        let rows = subtitles["items"] as? [[String: Any]] ?? []
        struct Candidate { let lang: String; let release: String; let link: String; let score: Int }
        var candidates: [Candidate] = []
        for row in rows {
            let lang = anyString(row["language"]).lowercased()
            let link = anyString(row["download_url"])
            guard !link.isEmpty, let linkURL = URL(string: link) else { continue }
            let cues = Int(anyDouble(row["cues"]))
            var score = 0
            if lang.hasPrefix("zh") { score += 100 } else if lang.hasPrefix("ze") { score += 80 } else if lang.hasPrefix("zt") { score += 70 } else if lang.hasPrefix("en") { score += 20 }
            if cues >= 30 { score += 20 }
            if cues > 0 { score += min(20, cues / 100) }
            _ = linkURL
            candidates.append(Candidate(lang: lang.isEmpty ? "zh" : lang, release: anyString(row["release_name"]), link: link, score: score))
        }
        guard !candidates.isEmpty else {
            throw NSError(domain: "QingheOnline", code: -32, userInfo: [NSLocalizedDescriptionKey: "The Subtitle Database 没有这部作品这一集的字幕"])
        }
        let ordered = candidates.sorted { $0.score > $1.score }
        var lastError = "字幕文件解析为空"
        for pick in ordered.prefix(4) {
            do {
                guard let linkURL = URL(string: pick.link) else { continue }
                let bytes = try await text(linkURL, headers: ["User-Agent": "QinghePlayer/1.1.0"])
                let raw = decodeText(bytes)
                let cues = parseSubtitles(raw)
                guard !cues.isEmpty else { continue }
                let release = pick.release.isEmpty ? "SRT" : pick.release
                return ("The Subtitle Database · \(pick.lang.uppercased()) · \(release)", cues)
            } catch { lastError = error.localizedDescription }
        }
        throw NSError(domain: "QingheOnline", code: -33, userInfo: [NSLocalizedDescriptionKey: lastError])
    }

    // MARK: OpenSubtitles 开放 REST API（用户在字幕面板填一次免费 API Key 即可自动缓存复用）
    static func openSubtitles(show: Series, episode: Int, key: String) async throws -> (name: String, cues: [OnlineSubCue]) {
        let apiKey = key.trimmed
        guard !apiKey.isEmpty else { throw NSError(domain: "QingheOnline", code: -13, userInfo: [NSLocalizedDescriptionKey: "还没有配置 OpenSubtitles API Key"]) }
        var parts = URLComponents(string: "https://api.opensubtitles.com/api/v1/subtitles")!
        var items = [URLQueryItem(name: "query", value: show.title.baseTitle), URLQueryItem(name: "languages", value: "zh-cn,zh-tw,en")]
        if !show.isMovie { items.append(URLQueryItem(name: "season_number", value: "\(episode > 0 ? show.season : 1)")); items.append(URLQueryItem(name: "episode_number", value: "\(episode)")) }
        parts.queryItems = items
        guard let url = parts.url else { throw NSError(domain: "QingheOnline", code: -14, userInfo: [NSLocalizedDescriptionKey: "OpenSubtitles 搜索地址无效"]) }
        let headers = ["Api-Key": apiKey, "User-Agent": "QinghePlayer v1.1.0", "Accept": "application/json"]
        let obj = try await json(url, headers: headers)
        let rows = obj["data"] as? [[String: Any]] ?? []
        var options: [(lang: String, release: String, fileID: Int, downloads: Int)] = []
        for row in rows {
            guard let attr = row["attributes"] as? [String: Any] else { continue }
            let lang = attr["language"] as? String ?? ""
            let release = attr["release"] as? String ?? ""
            let downloads = attr["download_count"] as? Int ?? 0
            let files = attr["files"] as? [[String: Any]] ?? []
            if let file = files.first, let fid = file["file_id"] as? Int {
                options.append((lang, release.isEmpty ? "OpenSubtitles 字幕" : release, fid, downloads))
            }
        }
        let ordered = options.sorted { a, b in
            let az = a.lang.lowercased().contains("zh"), bz = b.lang.lowercased().contains("zh")
            if az != bz { return az }
            return a.downloads > b.downloads
        }
        guard let pick = ordered.first else {
            throw NSError(domain: "QingheOnline", code: -15, userInfo: [NSLocalizedDescriptionKey: "OpenSubtitles 没有这部作品的字幕"])
        }
        var req = request(URL(string: "https://api.opensubtitles.com/api/v1/download")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["file_id": pick.fileID])
        let (respData, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "QingheOnline", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "OpenSubtitles 下载请求失败（HTTP \(http.statusCode)）"])
        }
        guard let result = try JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let link = result["link"] as? String, let fileURL = URL(string: link) else {
            throw NSError(domain: "QingheOnline", code: -16, userInfo: [NSLocalizedDescriptionKey: "OpenSubtitles 没有返回下载链接"])
        }
        let bytes = try await text(fileURL, headers: headers)
        let raw = decodeText(bytes)
        let cues = parseSubtitles(raw)
        guard !cues.isEmpty else { throw NSError(domain: "QingheOnline", code: -17, userInfo: [NSLocalizedDescriptionKey: "该字幕不是可直接播放的 SRT/VTT 格式（可能是压缩包）"]) }
        return ("OpenSubtitles · \(pick.lang.uppercased()) · \(pick.release)", cues)
    }

    // MARK: 解析 SRT / VTT
    static func parseSubtitles(_ raw: String) -> [OnlineSubCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var cues: [OnlineSubCue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            guard line.contains("-->") else { i += 1; continue }
            let parts = line.components(separatedBy: "-->")
            guard parts.count >= 2 else { i += 1; continue }
            let startText = parts[0].trimmingCharacters(in: .whitespaces)
            let endText = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
            guard let start = parseSubTime(startText), let end = parseSubTime(endText), end > start else { i += 1; continue }
            i += 1
            var body: [String] = []
            while i < lines.count {
                let next = lines[i]
                if next.trimmed.isEmpty { break }
                if next.contains("-->") { break }
                let plain = next.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\{\\\\?[^}]*\\}", with: "", options: .regularExpression)
                    .trimmed
                if !plain.isEmpty { body.append(plain) }
                i += 1
            }
            if !body.isEmpty {
                cues.append(OnlineSubCue(id: cues.count, start: start, end: end, text: body.joined(separator: "\n")))
            }
        }
        return cues.sorted { $0.start < $1.start }
    }
    private static func parseSubTime(_ raw: String) -> Double? {
        let value = raw.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        let parts = value.split(separator: ":").map(String.init)
        guard !parts.isEmpty else { return nil }
        var seconds = 0.0
        for part in parts { guard let v = Double(part) else { return nil }; seconds = seconds * 60 + v }
        return seconds
    }
    private static func decodeText(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: gb)) { return s }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: helpers
    private static func stripHTML(_ value: String) -> String {
        value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).replacingOccurrences(of: "&amp;", with: "&").trimmed
    }
    private static func unescapeXML(_ value: String) -> String {
        value.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
    private static func int64(_ value: Any?) -> Int64? {
        if let v = value as? Int64 { return v }
        if let v = value as? Int { return Int64(v) }
        if let v = value as? Double { return Int64(v) }
        if let v = value as? String { return Int64(v) }
        return nil
    }
    private static func parseClock(_ raw: String) -> Double {
        let parts = raw.split(separator: ":").map { Double($0) ?? 0 }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return 0
    }
    private static func parsePlay(_ raw: Any) -> Int {
        if let n = raw as? Int { return n }
        if let d = raw as? Double { return Int(d) }
        let s = (raw as? String ?? "").lowercased()
        var value = Double(s.filter { "0123456789.".contains($0) }) ?? 0
        if s.contains("万") { value *= 10000 }
        if s.contains("亿") { value *= 100000000 }
        return Int(value)
    }
}

// MARK: - 播放器在线附加内容状态
enum OnlineDanmakuProvider: String, CaseIterable, Identifiable {
    case auto = "auto"
    case catNative = "catSource"
    case bilibili = "bilibili"
    case tencent = "tencent"
    case catShell = "catShell"
    case custom = "custom"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "自动"
        case .catNative: return "猫源自带源"
        case .bilibili: return "B站"
        case .tencent: return "腾讯视频"
        case .catShell: return "猫源空壳"
        case .custom: return "自定义接口"
        }
    }
    var usesCustomURL: Bool { self == .custom }
    var fromCat: Bool { self == .catNative || self == .catShell }
}

enum OnlineSubtitleProvider: String, CaseIterable, Identifiable {
    case auto = "auto"
    case tsdb = "tsdb"
    case bilibili = "bilibili"
    case opensubtitles = "opensubtitles"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "自动"
        case .tsdb: return "TSDB"
        case .bilibili: return "B站 CC"
        case .opensubtitles: return "OpenSubtitles"
        }
    }
    var usesOpenSubKey: Bool { self == .opensubtitles || self == .auto }
}

@MainActor final class PlaybackExtras: ObservableObject {
    @Published var danmaku: [DanmakuItem] = []
    @Published var danmakuSource = ""
    @Published var danmakuStatus = "未开启"
    @Published var onlineSubs: [OnlineSubCue] = []
    @Published var subtitleSource = ""
    @Published var subtitleStatus = "未开启"
    private var task: Task<Void, Never>?

    func refresh(show: Series, episode: Int, danmakuOn: Bool, subtitleOn: Bool, danmuAPI: String, openSubKey: String, danmakuProvider: String = "auto", subtitleProvider: String = "auto", catDanmaku: [CatDanmaku] = []) {
        task?.cancel()
        if !danmakuOn { danmaku = []; danmakuSource = ""; danmakuStatus = "未开启" }
        if !subtitleOn { onlineSubs = []; subtitleSource = ""; subtitleStatus = "未开启" }
        guard danmakuOn || subtitleOn else { return }
        task = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                if danmakuOn {
                    group.addTask { await self.loadDanmaku(show: show, episode: episode, base: danmuAPI, provider: danmakuProvider, catDanmaku: catDanmaku) }
                }
                if subtitleOn {
                    group.addTask { await self.loadSubtitle(show: show, episode: episode, key: openSubKey, provider: subtitleProvider) }
                }
            }
        }
    }
    private func loadDanmaku(show: Series, episode: Int, base: String, provider: String, catDanmaku: [CatDanmaku]) async {
        await MainActor.run { self.danmakuStatus = "正在匹配弹幕…"; self.danmaku = [] }
        let mode = OnlineDanmakuProvider(rawValue: provider) ?? .auto
        var routes: [OnlineDanmakuProvider] = []
        switch mode {
        case .auto:
            // 猫源自带的完整弹幕接口最贴合当前片源，优先；其次内置 B站/腾讯；再空壳；手填接口有值时也参与兜底。
            routes = [.catNative, .bilibili, .tencent]
            if !base.trimmed.isEmpty { routes.append(.custom) }
            routes.append(.catShell)
        case .bilibili, .tencent, .custom, .catNative, .catShell: routes = [mode]
        }
        var errors: [String] = []
        for route in routes {
            if Task.isCancelled { return }
            do {
                let source: String
                let items: [DanmakuItem]
                switch route {
                case .bilibili:
                    let video = try await OnlineContent.biliVideo(show: show, episode: episode)
                    items = try await OnlineContent.bilibiliDanmaku(video)
                    source = "B站弹幕 · \(video.title)"
                case .tencent:
                    let result = try await OnlineContent.tencentDanmaku(show: show, episode: episode)
                    items = result.items
                    source = "腾讯视频弹幕 · \(result.title)"
                case .custom:
                    guard !base.trimmed.isEmpty else {
                        throw NSError(domain: "QingheOnline", code: -40, userInfo: [NSLocalizedDescriptionKey: "请先在下方手动输入弹弹Play兼容接口地址"])
                    }
                    items = try await OnlineContent.customDanmaku(show: show, episode: episode, base: base)
                    source = "自定义接口 · danmu_api"
                case .catNative, .catShell:
                    let shell = route == .catShell
                    let entries = OnlineContent.rankedCatDanmaku(catDanmaku, shell: shell)
                    guard !entries.isEmpty else {
                        throw NSError(domain: "QingheOnline", code: -41, userInfo: [NSLocalizedDescriptionKey: shell ? "猫源配置里没有空壳弹幕接口" : "猫源配置里没有可用的自带弹幕接口"])
                    }
                    var lastError: Error = NSError(domain: "QingheOnline", code: -42, userInfo: [NSLocalizedDescriptionKey: "猫源弹幕接口都没有返回弹幕"])
                    var loaded: (String, [DanmakuItem])? = nil
                    for entry in entries {
                        if Task.isCancelled { return }
                        do {
                            let got = try await OnlineContent.catDanmaku(show: show, episode: episode, entry: entry)
                            if !got.isEmpty { loaded = (entry.name, got); break }
                            lastError = NSError(domain: "QingheOnline", code: -43, userInfo: [NSLocalizedDescriptionKey: "\(entry.name)：没有返回弹幕"])
                        } catch {
                            lastError = error
                        }
                    }
                    guard let hit = loaded else { throw lastError }
                    items = hit.1
                    source = "\(route == .catShell ? "猫源空壳接口" : "猫源自带源") · \(hit.0)"
                case .auto:
                    continue
                }
                if Task.isCancelled { return }
                if items.isEmpty {
                    errors.append("\(route.title)：没有匹配到弹幕")
                    continue
                }
                await MainActor.run {
                    self.danmaku = items
                    self.danmakuSource = source
                    self.danmakuStatus = "已加载 \(items.count) 条"
                }
                return
            } catch {
                if Task.isCancelled { return }
                errors.append("\(route.title)：\(error.localizedDescription)")
            }
        }
        if Task.isCancelled { return }
        let label = mode == .auto ? "在线弹幕" : "\(mode.title)弹幕"
        await MainActor.run {
            self.danmakuSource = label
            self.danmakuStatus = errors.isEmpty ? "没有匹配到弹幕" : errors.joined(separator: "；")
        }
    }
    private func loadSubtitle(show: Series, episode: Int, key: String, provider: String) async {
        await MainActor.run { self.subtitleStatus = "正在匹配字幕…"; self.onlineSubs = [] }
        let mode = OnlineSubtitleProvider(rawValue: provider) ?? .auto
        var routes: [OnlineSubtitleProvider] = []
        switch mode {
        case .auto: routes = [.tsdb, .bilibili, .opensubtitles]
        case .tsdb, .bilibili, .opensubtitles: routes = [mode]
        }
        var errors: [String] = []
        for route in routes {
            if Task.isCancelled { return }
            do {
                let name: String
                let cues: [OnlineSubCue]
                switch route {
                case .tsdb:
                    let result = try await OnlineContent.theSubtitleDatabase(show: show, episode: episode)
                    name = result.name; cues = result.cues
                case .bilibili:
                    let video = try await OnlineContent.biliVideo(show: show, episode: episode)
                    let result = try await OnlineContent.bilibiliSubtitle(video)
                    name = "B站 CC · \(result.name)"; cues = result.cues
                case .opensubtitles:
                    guard !key.trimmed.isEmpty else {
                        throw NSError(domain: "QingheOnline", code: -41, userInfo: [NSLocalizedDescriptionKey: "还没有填写 OpenSubtitles API Key"])
                    }
                    let result = try await OnlineContent.openSubtitles(show: show, episode: episode, key: key)
                    name = result.name; cues = result.cues
                case .auto:
                    continue
                }
                if Task.isCancelled { return }
                if cues.isEmpty {
                    errors.append("\(route.title)：字幕内容为空")
                    continue
                }
                await MainActor.run {
                    self.onlineSubs = cues
                    self.subtitleSource = name
                    self.subtitleStatus = "已加载 \(cues.count) 条字幕"
                }
                return
            } catch {
                if Task.isCancelled { return }
                errors.append("\(route.title)：\(error.localizedDescription)")
            }
        }
        if Task.isCancelled { return }
        let label = mode == .auto ? "在线字幕" : "\(mode.title) 字幕"
        await MainActor.run {
            self.subtitleSource = label
            self.subtitleStatus = errors.isEmpty ? "没有匹配到字幕" : errors.joined(separator: "；")
        }
    }
}

// MARK: - 弹幕渲染层（独立 60fps 时间锚点 + Canvas 绘制，不带动整个播放器刷新）
struct DanmakuStyleValue: Equatable {
    var scale: CGFloat = 1
    var opacity: Double = 1
    var duration: Double = 8.5
    var area: CGFloat = 0.55
    var maxCount: Int = 42
    var allowScroll = true
    var allowTop = true
    var allowBottom = true
    var colorMode = "original"
    var stroke = true
}

struct DanmakuOverlay: View {
    let comments: [DanmakuItem]
    let time: Double
    let playing: Bool
    let rate: Double
    let active: Bool
    let topInset: CGFloat
    let style: DanmakuStyleValue

    @State private var anchorTime: Double = 0
    @State private var anchorDate: Date = Date()

    var body: some View {
        stage
            .allowsHitTesting(false)
            .onAppear { reanchor(time) }
            .onChange(of: time) { _, value in timeChanged(value) }
            .onChange(of: playing) { wasPlaying, _ in playingChanged(wasPlaying) }
            .onChange(of: rate) { oldRate, _ in rateChanged(oldRate) }
            .onChange(of: active) { _, on in
                if on { reanchor(time) }
            }
    }

    private var stage: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !active || comments.isEmpty)) { timeline in
            let current = playbackTime(at: timeline.date)
            Canvas { context, size in
                draw(in: &context, size: size, at: current)
            }
        }
    }

    private func reanchor(_ value: Double) {
        anchorTime = value
        anchorDate = Date()
    }

    private func advanced(from start: Double, at date: Date, to now: Date, moving: Bool, speed: Double) -> Double {
        guard moving else { return start }
        let dt: Double = max(0, now.timeIntervalSince(date))
        let factor: Double = max(0.1, speed)
        return start + dt * factor
    }

    private func timeChanged(_ value: Double) {
        let now = Date()
        let predicted = playbackTime(at: now)
        if !playing {
            reanchor(value)
            return
        }
        let error: Double = value - predicted
        if abs(error) > 0.8 {
            reanchor(value)
        } else if abs(error) > 0.015 {
            // 平滑纠偏：只拉回 30% 误差，避免低频时钟更新造成肉眼可见跳动。
            anchorTime = predicted + error * 0.3
            anchorDate = now
        }
    }

    private func playingChanged(_ wasPlaying: Bool) {
        let now = Date()
        anchorTime = advanced(from: anchorTime, at: anchorDate, to: now, moving: wasPlaying, speed: rate)
        anchorDate = now
    }

    private func rateChanged(_ oldRate: Float) {
        let now = Date()
        let oldSpeed = Double(max(Float(0.1), oldRate))
        anchorTime = advanced(from: anchorTime, at: anchorDate, to: now, moving: playing, speed: oldSpeed)
        anchorDate = now
    }

    private func playbackTime(at date: Date) -> Double {
        guard playing else { return anchorTime }
        let dt: Double = max(0, date.timeIntervalSince(anchorDate))
        let factor: Double = max(0.1, rate)
        return anchorTime + dt * factor
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, at current: Double) {
        guard active, !comments.isEmpty, size.width > 10, current.isFinite else { return }
        let window = max(3.0, style.duration)
        let area = max(0.2, min(1.0, style.area))
        let usableHeight = max(60, (size.height - topInset - 36) * area)
        let scale = max(0.7, min(2.0, style.scale))
        let font = Font.system(size: 17 * scale, weight: .semibold)
        let laneSpacing = max(22, 27 * scale)
        let lanes = max(2, min(18, Int(usableHeight / laneSpacing)))
        let laneH = usableHeight / CGFloat(lanes)
        let low = current - window * 1.08 - 0.15
        let high = current + 0.15
        var lo = 0, hi = comments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if comments[mid].time < low { lo = mid + 1 } else { hi = mid }
        }
        var index = lo
        var drawn = 0
        let limit = max(8, min(96, style.maxCount))
        let whiteOnly = style.colorMode == "white"
        let alpha = max(0.1, min(1.0, style.opacity))
        let outline = max(1.0, 1.5 * scale)
        while index < comments.count, drawn < limit {
            let item = comments[index]
            if item.time > high { break }
            let age = current - item.time
            if age >= 0 {
                let fixed = item.mode == 4 || item.mode == 5
                if fixed {
                    let isTop = item.mode == 5
                    if (isTop && !style.allowTop) || (!isTop && !style.allowBottom) {
                        index += 1
                        continue
                    }
                    if age <= 4.0 {
                        let lane = item.id % max(1, lanes)
                        let y = isTop
                            ? topInset + 16 + CGFloat(lane) * laneH
                            : size.height - 92 - CGFloat(item.id % 2) * laneH
                        drawText(item, in: &context, at: CGPoint(x: size.width / 2, y: y), anchor: .center,
                                 font: font, whiteOnly: whiteOnly, alpha: alpha, outline: outline)
                        drawn += 1
                    }
                } else if style.allowScroll {
                    let progress = age / window
                    if progress <= 1.08 {
                        let travel = size.width + 520 * scale
                        let x = size.width - CGFloat(progress) * travel + 12
                        let lane = item.id % max(1, lanes)
                        let y = topInset + 16 + CGFloat(lane) * laneH
                        drawText(item, in: &context, at: CGPoint(x: x, y: y), anchor: .leading,
                                 font: font, whiteOnly: whiteOnly, alpha: alpha, outline: outline)
                        drawn += 1
                    }
                }
            }
            index += 1
        }
    }

    private func drawText(_ item: DanmakuItem, in context: inout GraphicsContext, at point: CGPoint, anchor: UnitPoint,
                          font: Font, whiteOnly: Bool, alpha: Double, outline: CGFloat) {
        let baseColor: Color
        if whiteOnly || item.color == 0 {
            baseColor = .white
        } else {
            baseColor = Color(red: Double((item.color >> 16) & 0xFF) / 255,
                              green: Double((item.color >> 8) & 0xFF) / 255,
                              blue: Double(item.color & 0xFF) / 255)
        }
        let text = Text(item.text).font(font).foregroundColor(baseColor.opacity(alpha))
        if style.stroke {
            var shadowed = context
            shadowed.addFilter(.shadow(color: .black.opacity(0.9 * alpha), radius: outline, x: 0, y: 1.1))
            shadowed.draw(text, at: point, anchor: anchor)
        } else {
            context.draw(text, at: point, anchor: anchor)
        }
    }
}

// MARK: - 在线字幕渲染层（SRT / VTT / B站 CC）
struct OnlineSubtitleOverlay: View {
    let cues: [OnlineSubCue]
    let time: Double
    let active: Bool
    let style: SubtitleStyleValue
    let bottomInset: CGFloat

    private var current: OnlineSubCue? {
        guard active, !cues.isEmpty else { return nil }
        return cues.last { $0.start <= time + 0.06 && $0.end >= time - 0.06 }
    }
    var body: some View {
        if let cue = current {
            Text(cue.text)
                .font(.system(size: CGFloat(22 * max(0.6, style.scale)), weight: .bold))
                .foregroundStyle(style.color)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(style.stroke ? 0.95 : 0), radius: 3, x: 0, y: 2)
                .shadow(color: .black.opacity(style.stroke ? 0.65 : 0), radius: 8, x: 0, y: 0)
                .padding(.horizontal, 26).padding(.vertical, 5)
                .background(style.stroke ? Color.black.opacity(0.24) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, bottomInset)
                .offset(x: style.shiftX, y: style.shiftY)
                .allowsHitTesting(false)
        }
    }
}