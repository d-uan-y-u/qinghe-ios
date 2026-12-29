import Foundation
import UIKit
import SwiftUI
import ImageIO

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String {
        if let value = self[key] as? String { return value.trimmed }
        return (self[key] as? NSNumber)?.stringValue ?? ""
    }
    func rows(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
}

enum HTTP {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static func referer(for url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        if host.contains("douban") { return "https://movie.douban.com/" }
        if host.contains("baidu") || host.contains("bdimg") { return "https://www.baidu.com/" }
        if host.contains("tmdb") { return "https://www.themoviedb.org/" }
        return nil
    }
    static func request(_ url: URL, referer: String? = nil, timeout: TimeInterval = 20) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        return request
    }
    static func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let result = response as? HTTPURLResponse, (200...299).contains(result.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw Problem("服务返回 HTTP \(code)，请检查地址或授权。")
        }
        return data
    }
    static func json(_ request: URLRequest) async throws -> JSON {
        let bytes = try await data(request)
        guard let result = try JSONSerialization.jsonObject(with: bytes) as? JSON else { throw Problem("服务没有返回有效数据") }
        return result
    }
    static func json(_ url: URL, referer: String? = nil, timeout: TimeInterval = 15) async throws -> JSON {
        try await json(request(url, referer: referer, timeout: timeout))
    }
}

struct Metadata {
    var token: String
    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 24
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()
    private static let endpointLock = NSLock()
    private static var officialState: Bool?
    private static func officialReachable() -> Bool? {
        endpointLock.lock()
        defer { endpointLock.unlock() }
        return officialState
    }
    private static func setOfficialReachable(_ value: Bool) {
        endpointLock.lock()
        officialState = value
        endpointLock.unlock()
    }
    static func normalizedToken(_ input: String) -> String {
        let value = input.trimmed
        return value.lowercased().hasPrefix("bearer ") ? String(value.dropFirst(7)).trimmed : value
    }
    static func isConnectivityError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .networkConnectionLost, .notConnectedToInternet].contains(urlError.code)
    }
    static func describe(_ error: Error) -> String {
        if isConnectivityError(error) {
            return "当前网络未能连接到 TMDB API。可切换 Wi-Fi 或蜂窝网络后重试。"
        }
        return error.localizedDescription
    }
    static let tmdbCategories: [MediaCategory] = [
        MediaCategory(id: "tmdb-hot", title: "热门剧集", provider: "TMDB", kind: "tv", path: "trending/tv/day"),
        MediaCategory(id: "tmdb-air", title: "正在播出", provider: "TMDB", kind: "tv", path: "tv/on_the_air"),
        MediaCategory(id: "tmdb-top", title: "高分剧集", provider: "TMDB", kind: "tv", path: "tv/top_rated"),
        MediaCategory(id: "tmdb-cn", title: "国产剧", provider: "TMDB", kind: "tv", path: "discover/tv?with_origin_country=CN&sort_by=popularity.desc"),
        MediaCategory(id: "tmdb-kr", title: "韩剧", provider: "TMDB", kind: "tv", path: "discover/tv?with_origin_country=KR&sort_by=popularity.desc"),
        MediaCategory(id: "tmdb-jp", title: "日剧", provider: "TMDB", kind: "tv", path: "discover/tv?with_origin_country=JP&sort_by=popularity.desc"),
        MediaCategory(id: "tmdb-anime", title: "动漫", provider: "TMDB", kind: "tv", path: "discover/tv?with_genres=16&sort_by=popularity.desc"),
        MediaCategory(id: "tmdb-movie-hot", title: "热门电影", provider: "TMDB", kind: "movie", path: "movie/popular"),
        MediaCategory(id: "tmdb-movie-top", title: "高分电影", provider: "TMDB", kind: "movie", path: "movie/top_rated"),
        MediaCategory(id: "tmdb-movie-cn", title: "华语电影", provider: "TMDB", kind: "movie", path: "discover/movie?with_original_language=zh&sort_by=popularity.desc"),
        MediaCategory(id: "tmdb-movie-anime", title: "动画电影", provider: "TMDB", kind: "movie", path: "discover/movie?with_genres=16&sort_by=popularity.desc")
    ]
    static func tmdbCategory(_ id: String) -> MediaCategory {
        tmdbCategories.first { $0.id == id } ?? tmdbCategories[0]
    }
    func validate() async throws {
        _ = try await get("configuration")
    }
    private func get(_ path: String, query: [String: String] = [:]) async throws -> JSON {
        let token = Self.normalizedToken(self.token)
        guard !token.isEmpty else { throw Problem("请在设置里填写 TMDB API Key 或读访问令牌。") }
        guard var parts = URLComponents(string: "https://api.themoviedb.org/3/" + path) else { throw Problem("TMDB 请求地址无效") }
        var fields = query
        for item in parts.queryItems ?? [] where item.value != nil {
            if fields[item.name] == nil { fields[item.name] = item.value }
        }
        fields["language"] = "zh-CN"
        parts.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let cacheKey = (parts.string ?? path) as NSString
        let cacheable = path.hasPrefix("tv/") || path.hasPrefix("movie/") || path.hasPrefix("person/") || path.hasPrefix("search/") || path.hasPrefix("discover/")
        let cached = cacheable ? Self.cache.object(forKey: cacheKey).map { $0 as Data } : nil
        if !token.contains(".") { fields["api_key"] = token }
        parts.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let officialURL = parts.url else { throw Problem("TMDB 请求参数无效") }
        var mirrorParts = URLComponents(url: officialURL, resolvingAgainstBaseURL: false)
        mirrorParts?.host = "api.tmdb.org"
        let mirrorURL = mirrorParts?.url
        let state = Self.officialReachable()
        var endpoints: [(URL, TimeInterval)] = []
        // 国内网络直连官方域名常超时：未探测前默认先走镜像，避免每次打开详情白白等 4 秒。
        if state == true {
            endpoints.append((officialURL, 10))
            if let mirrorURL, mirrorURL != officialURL { endpoints.append((mirrorURL, 10)) }
        } else {
            if let mirrorURL, mirrorURL != officialURL { endpoints.append((mirrorURL, state == false ? 10 : 8)) }
            endpoints.append((officialURL, 8))
        }
        var lastError: Error?
        for (url, timeout) in endpoints {
            if Task.isCancelled { throw CancellationError() }
            let isOfficial = url.host?.lowercased() == "api.themoviedb.org"
            var req = HTTP.request(url, referer: "https://www.themoviedb.org/", timeout: timeout)
            if token.contains(".") { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await Self.session.data(for: req)
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                lastError = error
                if isOfficial { Self.setOfficialReachable(false) }
                if let cached, Self.isConnectivityError(error),
                   let result = try? JSONSerialization.jsonObject(with: cached) as? JSON {
                    return result
                }
                continue
            }
            guard let http = response as? HTTPURLResponse else {
                lastError = Problem("TMDB 响应无效")
                continue
            }
            if isOfficial { Self.setOfficialReachable(true) }
            switch http.statusCode {
            case 200...299: break
            case 401, 403: throw Problem("TMDB 拒绝了凭据（HTTP \(http.statusCode)），请检查 API Key 或读访问令牌。")
            case 429: throw Problem("TMDB 请求过多，请稍后重试。")
            case 500...599:
                lastError = Problem("TMDB 返回 HTTP \(http.statusCode)。")
                continue
            default: throw Problem("TMDB 返回 HTTP \(http.statusCode)。")
            }
            guard let result = try? JSONSerialization.jsonObject(with: data) as? JSON else {
                lastError = Problem("TMDB 响应无效")
                continue
            }
            if cacheable { Self.cache.setObject(data as NSData, forKey: cacheKey, cost: data.count) }
            return result
        }
        if let lastError { throw lastError }
        throw Problem("当前网络未能连接到 TMDB API。")
    }
    static func officialLink(_ show: Series) -> URL? {
        guard let id = show.tmdb else { return nil }
        return URL(string: "https://www.themoviedb.org/\(show.isMovie ? "movie" : "tv")/\(id)")
    }
    static func officialLink(_ person: CastMember) -> URL? {
        if let id = person.tmdbID { return URL(string: "https://www.themoviedb.org/person/\(id)") }
        if let id = person.doubanID { return URL(string: "https://movie.douban.com/celebrity/\(id)/") }
        return nil
    }
    static func doubanLink(_ show: Series) -> URL? {
        guard let id = show.doubanID, !id.isEmpty else { return nil }
        return URL(string: "https://movie.douban.com/subject/\(id)/")
    }
    private func art(_ path: String, _ size: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let host = Self.officialReachable() == true ? "https://image.tmdb.org" : "https://imagetmdb.com"
        return URL(string: host + "/t/p/" + size + path)
    }
    private func series(from row: JSON, kind: String) -> Series? {
        let rawTitle = kind == "movie" ? row.text("title") : row.text("name")
        guard let id = row["id"] as? Int, !rawTitle.isEmpty else { return nil }
        let date = kind == "movie" ? row.text("release_date") : row.text("first_air_date")
        let rating = row["vote_average"] as? Double ?? 0
        return Series(title: rawTitle.baseTitle, year: String(date.prefix(4)), season: rawTitle.seasonNumber ?? 1, tmdb: id,
                      poster: art(row.text("poster_path"), "w342"), backdrop: art(row.text("backdrop_path"), "w780"),
                      synopsis: row.text("overview"), rating: rating > 0 ? String(format: "%.1f", rating) : "",
                      genre: "", kind: kind)
    }
    private func cast(from data: JSON) -> [CastMember] {
        let rows = (data["credits"] as? JSON)?.rows("cast") ?? []
        return rows.prefix(24).enumerated().compactMap { index, row in
            let name = row.text("name")
            guard !name.isEmpty else { return nil }
            let id = row["id"] as? Int
            return CastMember(id: id.map { "tmdb:\($0)" } ?? "tmdb-name:\(name)-\(index)", name: name,
                              role: row.text("character"), avatar: art(row.text("profile_path"), "w185"), tmdbID: id)
        }
    }
    private func directors(from data: JSON) -> [String] {
        var names: [String] = []
        for row in (data["credits"] as? JSON)?.rows("crew") ?? [] where row.text("job") == "Director" {
            let name = row.text("name")
            if !name.isEmpty && !names.contains(name) { names.append(name) }
        }
        for row in data.rows("created_by") {
            let name = row.text("name")
            if !name.isEmpty && !names.contains(name) { names.append(name) }
        }
        return Array(names.prefix(4))
    }
    func list(_ text: String = "") async throws -> [Series] {
        if text.isEmpty { return try await browse(Self.tmdbCategories[0]) }
        let data = try await get("search/multi", query: ["query": text.baseTitle])
        return data.rows("results").compactMap { row -> Series? in
            let media = row.text("media_type")
            guard media == "tv" || media == "movie" else { return nil }
            return series(from: row, kind: media)
        }
    }
    func browse(_ category: MediaCategory, page: Int = 1) async throws -> [Series] {
        let data = try await get(category.path, query: page > 1 ? ["page": "\(page)"] : [:])
        return data.rows("results").compactMap { series(from: $0, kind: category.kind) }
    }
    /// 打开详情就自动按剧名 + 年份 + 类型 + 季数打分匹配 TMDB；只有完全匹配不到时，界面才提示手动点「匹配 TMDB」。
    private func autoMatch(_ show: Series, kind: String) async throws -> Series {
        let target = show.title.baseTitle.canonical
        let candidates = try await list(show.title.baseTitle)
        func score(_ candidate: Series) -> Int {
            let ct = candidate.title.baseTitle.canonical
            let cd = candidate.displayName.canonical
            let td = show.displayName.canonical
            var value = 0
            if ct == target { value += 100 }
            else if cd == td { value += 95 }
            else if !target.isEmpty && (ct.contains(target) || target.contains(ct)) { value += 55 }
            else if !td.isEmpty && (cd.contains(td) || td.contains(cd)) { value += 50 }
            else { return -1000 }
            if !show.year.isEmpty {
                if candidate.year == show.year { value += 70 }
                else if !candidate.year.isEmpty { value -= 45 }
            }
            if let ck = candidate.kind { value += (ck == kind ? 35 : -45) }
            if show.season > 1 {
                if candidate.season == show.season { value += 20 }
                else if candidate.season == 1 { value -= 12 }
            }
            if !candidate.rating.isEmpty { value += 2 }
            return value
        }
        let ranked = candidates.map { ($0, score($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        guard let best = ranked.first, best.1 >= 60 else {
            throw Problem("未自动匹配到 TMDB，可点「匹配 TMDB」手动选择。")
        }
        return best.0
    }
    private func tmdbEnrich(_ input: Series) async throws -> Series {
        var show = input
        var kind = show.kind ?? "tv"
        if show.tmdb == nil {
            let chosen = try await autoMatch(show, kind: kind)
            show.tmdb = chosen.tmdb
            kind = chosen.kind ?? kind
            show.kind = kind
            if show.poster == nil { show.poster = chosen.poster }
            if show.backdrop == nil { show.backdrop = chosen.backdrop }
        }
        guard let id = show.tmdb else { throw Problem("缺少 TMDB ID") }
        show.kind = kind
        if kind == "movie" {
            let movie = try await get("movie/\(id)", query: ["append_to_response": "images,credits", "include_image_language": "zh,en,null"])
            let logos = (movie["images"] as? JSON)?.rows("logos") ?? []
            let logo = logos.first { $0.text("iso_639_1") == "zh" } ?? logos.first { $0.text("iso_639_1") == "en" } ?? logos.first
            show.title = movie.text("title").isEmpty ? show.title : movie.text("title")
            show.logo = art(logo?.text("file_path") ?? "", "w500") ?? show.logo
            show.poster = art(movie.text("poster_path"), "w780") ?? show.poster
            show.backdrop = art(movie.text("backdrop_path"), "w1280") ?? show.backdrop
            let posterPaths = ((movie["images"] as? JSON)?.rows("posters") ?? []).compactMap { art($0.text("file_path"), "w500") }
            let backdropPaths = ((movie["images"] as? JSON)?.rows("backdrops") ?? []).compactMap { art($0.text("file_path"), "w780") }
            var pool = posterPaths + backdropPaths
            if let poster = show.poster { pool.insert(poster, at: 0) }
            if let backdrop = show.backdrop { pool.insert(backdrop, at: 1) }
            var seen = Set<String>()
            show.artworks = pool.filter { seen.insert($0.absoluteString).inserted }
            if !movie.text("overview").isEmpty { show.synopsis = movie.text("overview") }
            show.genre = movie.rows("genres").map { $0.text("name") }.joined(separator: " · ")
            let score = movie["vote_average"] as? Double ?? 0
            if score > 0 { show.rating = String(format: "%.1f", score) }
            if let runtime = movie["runtime"] as? Int, runtime > 0 { show.duration = "\(runtime) 分钟" }
            if let date = movie.text("release_date").split(separator: "-").first { show.year = String(date) }
            show.kind = "movie"
            show.seasons = []
            show.seasonNames = nil
            let credits = cast(from: movie)
            if !credits.isEmpty { show.cast = credits }
            let crew = directors(from: movie)
            if !crew.isEmpty { show.directors = crew }
            show.episodes = [Episode(number: 1, title: show.title, overview: show.synopsis, still: show.backdrop, runtime: movie["runtime"] as? Int)]
            return show
        }
        async let info = get("tv/\(id)", query: ["append_to_response": "images,credits", "include_image_language": "zh,en,null"])
        async let season = get("tv/\(id)/season/\(show.season)")
        let (series, details) = try await (info, season)
        let logos = (series["images"] as? JSON)?.rows("logos") ?? []
        let logo = logos.first { $0.text("iso_639_1") == "zh" } ?? logos.first { $0.text("iso_639_1") == "en" } ?? logos.first
        show.title = series.text("name").isEmpty ? show.title : series.text("name")
        show.logo = art(logo?.text("file_path") ?? "", "w500") ?? show.logo
        show.poster = art(details.text("poster_path"), "w780") ?? art(series.text("poster_path"), "w780") ?? show.poster
        show.backdrop = art(series.text("backdrop_path"), "w1280") ?? show.backdrop
        let posterArts = ((series["images"] as? JSON)?.rows("posters") ?? []).compactMap { art($0.text("file_path"), "w500") }
        let backdropArts = ((series["images"] as? JSON)?.rows("backdrops") ?? []).compactMap { art($0.text("file_path"), "w780") }
        var artPool = posterArts + backdropArts
        if let poster = show.poster { artPool.insert(poster, at: 0) }
        if let backdrop = show.backdrop { artPool.insert(backdrop, at: 1) }
        var seenArt = Set<String>()
        show.artworks = artPool.filter { seenArt.insert($0.absoluteString).inserted }
        let seasonRows = series.rows("seasons")
        let seasonNumbers = seasonRows.compactMap { $0["season_number"] as? Int }.filter { $0 > 0 }
        var names: [Int: String] = [:]
        for row in seasonRows {
            guard let number = row["season_number"] as? Int, number > 0 else { continue }
            let name = row.text("name").trimmed
            if !name.isEmpty { names[number] = name }
        }
        show.seasons = Array(Set(seasonNumbers + Array(names.keys))).sorted()
        show.seasonNames = names.isEmpty ? nil : names
        let seriesTotal = series["number_of_episodes"] as? Int
        if let seriesTotal, seriesTotal > 0 { show.seriesEpisodes = seriesTotal }
        let seasonRow = series.rows("seasons").first { ($0["season_number"] as? Int) == show.season }
        let seasonTotal = (seasonRow?["episode_count"] as? Int) ?? details.rows("episodes").count
        if seasonTotal > 0 {
            show.totalEpisodes = seasonTotal
            show.seasonEpisodes = seasonTotal
        }
        let status = series.text("status")
        if let last = series["last_episode_to_air"] as? JSON,
           let lastSeason = last["season_number"] as? Int,
           let lastEpisode = last["episode_number"] as? Int, lastEpisode > 0 {
            if lastSeason == show.season {
                show.airedEpisodes = min(lastEpisode, max(seasonTotal, lastEpisode))
            } else if lastSeason > show.season {
                show.airedEpisodes = seasonTotal
            } else {
                show.airedEpisodes = status == "Ended" ? seasonTotal : 0
            }
        } else if status == "Ended" && seasonTotal > 0 {
            show.airedEpisodes = seasonTotal
        }
        if !series.text("overview").isEmpty { show.synopsis = series.text("overview") }
        show.genre = series.rows("genres").map { $0.text("name") }.joined(separator: " · ")
        let score = series["vote_average"] as? Double ?? 0
        if score > 0 { show.rating = String(format: "%.1f", score) }
        show.area = series.rows("production_countries").map { $0.text("name") }.joined(separator: " / ")
        if show.area?.isEmpty != false {
            let origins = series["origin_country"] as? [String] ?? []
            show.area = origins.isEmpty ? nil : origins.joined(separator: " / ")
        }
        show.language = series.text("original_language").isEmpty ? show.language : series.text("original_language")
        if let runtime = (series["episode_run_time"] as? [Int])?.first, runtime > 0 { show.duration = "\(runtime) 分钟" }
        show.kind = "tv"
        let credits = cast(from: series)
        if !credits.isEmpty { show.cast = credits }
        let crew = directors(from: series)
        if !crew.isEmpty { show.directors = crew }
        show.episodes = details.rows("episodes").compactMap { row -> Episode? in
            guard let number = row["episode_number"] as? Int else { return nil }
            return Episode(number: number, title: row.text("name"), overview: row.text("overview"), still: art(row.text("still_path"), "w780"), runtime: row["runtime"] as? Int)
        }.sorted { $0.number < $1.number }
        return show
    }
    func enrich(_ input: Series) async throws -> Series {
        var tmdbError: Error?
        if !Self.normalizedToken(token).isEmpty {
            do { return try await tmdbEnrich(input) } catch { tmdbError = error }
        }
        do { return try await DoubanService.enrich(input) } catch {
            if let tmdbError { throw tmdbError }
            throw error
        }
    }
    private func tmdbPerson(_ member: CastMember, id: Int) async throws -> (CastMember, [Series]) {
        let data = try await get("person/\(id)", query: ["append_to_response": "combined_credits"])
        var person = member
        person.tmdbID = id
        if !data.text("name").isEmpty { person.name = data.text("name") }
        if !data.text("biography").isEmpty { person.bio = data.text("biography") }
        person.avatar = art(data.text("profile_path"), "w300") ?? person.avatar
        if !data.text("birthday").isEmpty { person.birthday = data.text("birthday") }
        if !data.text("place_of_birth").isEmpty { person.birthplace = data.text("place_of_birth") }
        if !data.text("known_for_department").isEmpty { person.professions = data.text("known_for_department") }
        var works: [Series] = []
        var seen = Set<String>()
        for row in (data["combined_credits"] as? JSON)?.rows("cast") ?? [] {
            let media = row.text("media_type")
            guard media == "tv" || media == "movie", let show = series(from: row, kind: media) else { continue }
            if seen.insert(show.id).inserted { works.append(show) }
        }
        return (person, works)
    }
    func person(_ member: CastMember) async throws -> (CastMember, [Series]) {
        if let tmdbID = member.tmdbID, !Self.normalizedToken(token).isEmpty {
            do {
                let value = try await tmdbPerson(member, id: tmdbID)
                if !value.1.isEmpty { return value }
            } catch {}
        }
        if let doubanID = member.doubanID, !doubanID.isEmpty {
            do {
                let value = try await DoubanService.person(member)
                if !value.1.isEmpty { return value }
            } catch {}
        }
        if member.tmdbID == nil, !Self.normalizedToken(token).isEmpty, !member.name.trimmed.isEmpty {
            do {
                let search = try await get("search/person", query: ["query": member.name])
                if let row = search.rows("results").first, let id = row["id"] as? Int {
                    var target = member
                    if !row.text("name").isEmpty { target.name = row.text("name") }
                    do {
                        let value = try await tmdbPerson(target, id: id)
                        if !value.1.isEmpty { return value }
                    } catch {}
                }
            } catch {}
        }
        throw Problem("暂时无法获取这位影人的作品，请稍后重试。")
    }
    static func douban() async throws -> [Series] {
        try await DoubanService.list(category: DoubanService.categories[0])
    }
}

enum DoubanService {
    static let tvCategories: [MediaCategory] = [
        MediaCategory(id: "db-tv-hot", title: "热门剧集", provider: "豆瓣", kind: "tv", path: "热门"),
        MediaCategory(id: "db-tv-cn-new", title: "最新国产剧", provider: "豆瓣", kind: "tv", path: "国产剧", sort: "time"),
        MediaCategory(id: "db-tv-cn", title: "国产剧", provider: "豆瓣", kind: "tv", path: "国产剧"),
        MediaCategory(id: "db-tv-us", title: "美剧", provider: "豆瓣", kind: "tv", path: "美剧"),
        MediaCategory(id: "db-tv-uk", title: "英剧", provider: "豆瓣", kind: "tv", path: "英剧"),
        MediaCategory(id: "db-tv-kr", title: "韩剧", provider: "豆瓣", kind: "tv", path: "韩剧"),
        MediaCategory(id: "db-tv-jp", title: "日剧", provider: "豆瓣", kind: "tv", path: "日剧"),
        MediaCategory(id: "db-tv-hk", title: "港剧", provider: "豆瓣", kind: "tv", path: "港剧"),
        MediaCategory(id: "db-tv-anime", title: "动漫", provider: "豆瓣", kind: "tv", path: "日本动画"),
        MediaCategory(id: "db-tv-show", title: "综艺", provider: "豆瓣", kind: "tv", path: "综艺"),
        MediaCategory(id: "db-tv-doc", title: "纪录片", provider: "豆瓣", kind: "tv", path: "纪录片")
    ]
    static let movieCategories: [MediaCategory] = [
        MediaCategory(id: "db-mv-hot", title: "热门电影", provider: "豆瓣", kind: "movie", path: "热门"),
        MediaCategory(id: "db-mv-new", title: "最新电影", provider: "豆瓣", kind: "movie", path: "最新"),
        MediaCategory(id: "db-mv-top", title: "豆瓣高分", provider: "豆瓣", kind: "movie", path: "豆瓣高分"),
        MediaCategory(id: "db-mv-cold", title: "冷门佳片", provider: "豆瓣", kind: "movie", path: "冷门佳片"),
        MediaCategory(id: "db-mv-cn", title: "华语电影", provider: "豆瓣", kind: "movie", path: "华语"),
        MediaCategory(id: "db-mv-us", title: "欧美电影", provider: "豆瓣", kind: "movie", path: "欧美"),
        MediaCategory(id: "db-mv-kr", title: "韩国电影", provider: "豆瓣", kind: "movie", path: "韩国"),
        MediaCategory(id: "db-mv-jp", title: "日本电影", provider: "豆瓣", kind: "movie", path: "日本"),
        MediaCategory(id: "db-mv-anime", title: "动画电影", provider: "豆瓣", kind: "movie", path: "动画片"),
        MediaCategory(id: "db-mv-action", title: "动作片", provider: "豆瓣", kind: "movie", path: "动作片"),
        MediaCategory(id: "db-mv-comedy", title: "喜剧片", provider: "豆瓣", kind: "movie", path: "喜剧片"),
        MediaCategory(id: "db-mv-love", title: "爱情片", provider: "豆瓣", kind: "movie", path: "爱情片"),
        MediaCategory(id: "db-mv-scifi", title: "科幻片", provider: "豆瓣", kind: "movie", path: "科幻片"),
        MediaCategory(id: "db-mv-mystery", title: "悬疑片", provider: "豆瓣", kind: "movie", path: "悬疑片"),
        MediaCategory(id: "db-mv-thriller", title: "惊悚片", provider: "豆瓣", kind: "movie", path: "惊悚片"),
        MediaCategory(id: "db-mv-crime", title: "犯罪片", provider: "豆瓣", kind: "movie", path: "犯罪片"),
        MediaCategory(id: "db-mv-drama", title: "剧情片", provider: "豆瓣", kind: "movie", path: "剧情片"),
        MediaCategory(id: "db-mv-horror", title: "恐怖片", provider: "豆瓣", kind: "movie", path: "恐怖片"),
        MediaCategory(id: "db-mv-war", title: "战争片", provider: "豆瓣", kind: "movie", path: "战争片"),
        MediaCategory(id: "db-mv-fantasy", title: "奇幻片", provider: "豆瓣", kind: "movie", path: "奇幻片"),
        MediaCategory(id: "db-mv-adventure", title: "冒险片", provider: "豆瓣", kind: "movie", path: "冒险片"),
        MediaCategory(id: "db-mv-wuxia", title: "武侠片", provider: "豆瓣", kind: "movie", path: "武侠片"),
        MediaCategory(id: "db-mv-period", title: "古装片", provider: "豆瓣", kind: "movie", path: "古装片"),
        MediaCategory(id: "db-mv-family", title: "家庭片", provider: "豆瓣", kind: "movie", path: "家庭片"),
        MediaCategory(id: "db-mv-history", title: "历史片", provider: "豆瓣", kind: "movie", path: "历史片"),
        MediaCategory(id: "db-mv-music", title: "音乐片", provider: "豆瓣", kind: "movie", path: "音乐片"),
        MediaCategory(id: "db-mv-musical", title: "歌舞片", provider: "豆瓣", kind: "movie", path: "歌舞片"),
        MediaCategory(id: "db-mv-short", title: "短片", provider: "豆瓣", kind: "movie", path: "短片"),
        MediaCategory(id: "db-mv-disaster", title: "灾难片", provider: "豆瓣", kind: "movie", path: "灾难片"),
        MediaCategory(id: "db-mv-western", title: "西部片", provider: "豆瓣", kind: "movie", path: "西部片"),
        MediaCategory(id: "db-mv-doc", title: "纪录片", provider: "豆瓣", kind: "movie", path: "纪录片")
    ]
    static var categories: [MediaCategory] { tvCategories + movieCategories }
    static var categoryGroups: [DoubanCategoryGroup] {
        let discovery = Array(movieCategories.prefix(8))
        let genres = Array(movieCategories.dropFirst(8))
        return [
            DoubanCategoryGroup(id: "tv", title: "剧集", subtitle: "热门 · 国产 · 海外 · 动画 · 综艺", categories: tvCategories),
            DoubanCategoryGroup(id: "movie-discover", title: "电影 · 发现", subtitle: "热门 · 最新 · 豆瓣高分 · 地区", categories: discovery),
            DoubanCategoryGroup(id: "movie-genre", title: "电影 · 类型", subtitle: "按题材找片", categories: genres)
        ]
    }
    static func group(of id: String) -> String {
        if tvCategories.contains(where: { $0.id == id }) { return "剧集" }
        return movieCategories.prefix(8).contains(where: { $0.id == id }) ? "电影 · 发现" : "电影 · 类型"
    }
    static func category(_ id: String) -> MediaCategory {
        categories.first { $0.id == id } ?? tvCategories[0]
    }
    static func categoryIfExists(_ id: String) -> MediaCategory? {
        categories.first { $0.id == id }
    }
    /// 列表/卡片统一拿 500px 的 l 图，加载快；只有详情页大图才用 raw 原图。
    static func hdPoster(_ raw: String, detail: Bool = false) -> URL? {
        var text = raw.trimmed
        guard !text.isEmpty else { return nil }
        let replacement = detail ? "/raw/" : "/l/"
        for size in ["/s_ratio_poster/", "/m_ratio_poster/", "/l_ratio_poster/", "/s_ratio/", "/m_ratio/", "/l_ratio/"] {
            text = text.replacingOccurrences(of: size, with: replacement)
        }
        return URL.remote(text)
    }
    static func categories(for kind: String) -> [MediaCategory] {
        kind == "movie" ? movieCategories : tvCategories
    }
    static var years: [String] {
        let now = Calendar.current.component(.year, from: Date())
        return ["全部"] + (0..<12).map { "\(now - $0)" }
    }
    static let regions = ["全部", "华语", "欧美", "韩国", "日本", "中国大陆", "美国", "中国香港", "中国台湾", "英国", "法国", "德国", "印度", "泰国"]
    static let sortOptions: [FilterOption] = [FilterOption(id: "recommend", title: "综合"), FilterOption(id: "time", title: "最新"), FilterOption(id: "rank", title: "高分")]
    static func sortTitle(_ id: String) -> String { sortOptions.first { $0.id == id }?.title ?? "综合" }
    /// 真正发起豆瓣列表请求；sort=recommend 在部分标签下会返回空，自动降级到评分排序。
    static func subjects(kind: String, tag: String, sort: String = "recommend", start: Int = 0, limit: Int = 24) async throws -> [Series] {
        func request(_ sortValue: String) async throws -> [Series] {
            var parts = URLComponents(string: "https://movie.douban.com/j/search_subjects")!
            parts.queryItems = [
                URLQueryItem(name: "type", value: kind),
                URLQueryItem(name: "tag", value: tag),
                URLQueryItem(name: "sort", value: sortValue),
                URLQueryItem(name: "page_limit", value: "\(limit)"),
                URLQueryItem(name: "page_start", value: "\(start)")
            ]
            guard let url = parts.url else { throw Problem("豆瓣列表地址无效") }
            let json = try await HTTP.json(HTTP.request(url, referer: "https://movie.douban.com/", timeout: 15))
            return json.rows("subjects").compactMap { row -> Series? in
                let raw = row.text("title")
                guard !raw.isEmpty else { return nil }
                let id = row.text("id")
                return Series(title: raw.baseTitle, season: raw.seasonNumber ?? 1, poster: hdPoster(row.text("cover")),
                              douban: row.text("rate"), doubanID: id.isEmpty ? nil : id, kind: kind)
            }
        }
        let first = try await request(sort)
        if first.isEmpty && sort == "recommend" {
            return try await request("rank")
        }
        return first
    }
    static func list(category: MediaCategory, start: Int = 0, limit: Int = 24, sort: String? = nil) async throws -> [Series] {
        let value = sort ?? category.sort
        let items = try await subjects(kind: category.kind, tag: category.path, sort: value, start: start, limit: limit)
        if items.isEmpty && start == 0 { throw Problem("豆瓣「\(category.title)」暂时没有返回内容。") }
        return items
    }
    static func search(_ query: String) async throws -> [Series] {
        let text = query.trimmed
        guard !text.isEmpty else { return [] }
        var parts = URLComponents(string: "https://m.douban.com/rexxar/api/v2/search/subjects")!
        parts.queryItems = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "type", value: "movie")]
        guard let url = parts.url else { return [] }
        let json = try await HTTP.json(HTTP.request(url, referer: "https://m.douban.com/", timeout: 15))
        let items = (json["subjects"] as? JSON)?.rows("items") ?? []
        return items.compactMap { item -> Series? in
            let target = item["target"] as? JSON ?? item
            let title = target.text("title")
            let id = item.text("target_id").isEmpty ? target.text("id") : item.text("target_id")
            guard !title.isEmpty, !id.isEmpty else { return nil }
            let rawType = item.text("target_type")
            guard rawType == "movie" || rawType == "tv" else { return nil }
            let kind = rawType == "movie" ? "movie" : "tv"
            let ratingValue = (target["rating"] as? JSON)?["value"] as? Double ?? 0
            let card = target.text("card_subtitle")
            let pieces = card.components(separatedBy: " / ")
            let cover = target.text("cover_url").isEmpty ? ((target["pic"] as? JSON)?["large"] as? String ?? "") : target.text("cover_url")
            let year = target.text("year")
            return Series(title: title.baseTitle, year: year, season: title.seasonNumber ?? 1, poster: hdPoster(cover),
                          douban: ratingValue > 0 ? String(format: "%.1f", ratingValue) : "",
                          genre: pieces.count > 1 ? pieces[1] : "", doubanID: id, kind: kind)
        }
    }
    static func findID(title: String, year: String = "", kind: String? = nil, season: Int = 1) async -> String? {
        guard let results = try? await search(title), !results.isEmpty else { return nil }
        let canonical = title.baseTitle.canonical
        let seasonMatched = results.filter { $0.season == season }
        let source = seasonMatched.isEmpty ? results : seasonMatched
        let same = source.filter { $0.title.canonical == canonical || $0.title.canonical.contains(canonical) || canonical.contains($0.title.canonical) }
        let pool = same.isEmpty ? source : same
        let dated = pool.filter { !year.isEmpty && $0.year == year }
        let kinded = pool.filter { kind == nil || $0.kind == kind }
        return (dated.first ?? kinded.first ?? pool.first)?.doubanID
    }
    static func enrich(_ input: Series) async throws -> Series {
        var show = input
        var id = show.doubanID ?? ""
        let lookupTitle = show.season > 1 ? show.displayName : show.title
        if id.isEmpty {
            id = await findID(title: lookupTitle, year: show.year, kind: show.kind, season: show.season) ?? ""
            if id.isEmpty, lookupTitle != show.title {
                id = await findID(title: show.title, year: show.year, kind: show.kind, season: show.season) ?? ""
            }
        }
        guard !id.isEmpty else { throw Problem("豆瓣未找到「\(show.title)」的条目。") }
        var route = show.isMovie ? "movie" : "tv"
        func fetch(_ type: String) async throws -> JSON {
            guard let url = URL(string: "https://m.douban.com/rexxar/api/v2/\(type)/\(id)?for_mobile=1") else { throw Problem("豆瓣条目地址无效") }
            return try await HTTP.json(HTTP.request(url, referer: "https://m.douban.com/", timeout: 15))
        }
        var data: JSON
        do { data = try await fetch(route) } catch {
            route = route == "tv" ? "movie" : "tv"
            data = try await fetch(route)
            show.kind = route
        }
        if let isTV = data["is_tv"] as? Bool { route = isTV ? "tv" : "movie"; show.kind = route }
        show.doubanID = id
        let title = data.text("title")
        if !title.isEmpty { show.title = title.baseTitle }
        if !data.text("year").isEmpty { show.year = data.text("year") }
        let ratingValue = (data["rating"] as? JSON)?["value"] as? Double ?? 0
        if ratingValue > 0 { show.douban = String(format: "%.1f", ratingValue) }
        if !data.text("intro").isEmpty { show.synopsis = data.text("intro") }
        let genres = data["genres"] as? [String] ?? []
        if !genres.isEmpty { show.genre = genres.joined(separator: " · ") }
        let countries = data["countries"] as? [String] ?? []
        if !countries.isEmpty { show.area = countries.joined(separator: " / ") }
        let languages = data["languages"] as? [String] ?? []
        if !languages.isEmpty { show.language = languages.joined(separator: " / ") }
        let durations = data["durations"] as? [String] ?? []
        if let first = durations.first, !first.isEmpty { show.duration = first }
        if let total = data["episodes_count"] as? Int, total > 0 { show.totalEpisodes = total }
        let cover = data.text("cover_url").isEmpty ? ((data["pic"] as? JSON)?["large"] as? String ?? "") : data.text("cover_url")
        if let url = hdPoster(cover, detail: true) {
            let oldPoster = show.poster
            show.poster = url
            if show.backdrop == nil || show.backdrop == oldPoster { show.backdrop = url }
        }
        if show.year.isEmpty, let pub = (data["pubdate"] as? [String])?.first { show.year = String(pub.prefix(4)) }
        let directorNames = data.rows("directors").map { $0.text("name") }.filter { !$0.isEmpty }
        if !directorNames.isEmpty { show.directors = directorNames }
        if let creditsURL = URL(string: "https://m.douban.com/rexxar/api/v2/\(route)/\(id)/credits?for_mobile=1") {
            let creditData: JSON? = try? await HTTP.json(HTTP.request(creditsURL, referer: "https://m.douban.com/", timeout: 15))
            if let credits = creditData {
                let items = credits.rows("items")
                let members = items.compactMap { item -> CastMember? in
                    let name = item.text("name")
                    guard !name.isEmpty else { return nil }
                    let cid = item.text("id")
                    let avatar = URL.remote((item["avatar"] as? JSON)?.text("large") ?? (item["avatar"] as? JSON)?.text("normal"))
                    let roles = (item["roles"] as? [String] ?? []).joined(separator: " / ")
                    let simple = item.text("simple_character").replacingOccurrences(of: "饰 ", with: "")
                    let role = simple.isEmpty ? roles : simple
                    return CastMember(id: "douban:\(cid.isEmpty ? name : cid)", name: name, role: role, avatar: avatar,
                                      doubanID: cid.isEmpty ? nil : cid, professions: roles.isEmpty ? item.text("character") : roles)
                }
                if !members.isEmpty { show.cast = members }
            }
        }
        if route == "movie" {
            show.kind = "movie"
            show.seasons = []
            if show.episodes.count <= 1 {
                show.episodes = [Episode(number: 1, title: show.title, overview: show.synopsis, still: nil)]
            }
        } else {
            show.kind = "tv"
            let count = min(show.totalEpisodes ?? show.episodes.count, 300)
            if count > 0 && show.episodes.count != count {
                var list: [Episode] = []
                for number in 1...count {
                    let existing = show.episode(number)
                    list.append(Episode(number: number, title: existing.number == number ? existing.title : "",
                                        overview: existing.number == number ? existing.overview : "",
                                        still: existing.number == number ? existing.still : nil,
                                        runtime: existing.number == number ? existing.runtime : nil))
                }
                show.episodes = list
            } else if show.episodes.isEmpty {
                show.episodes = [Episode(number: 1, title: show.title, overview: show.synopsis, still: nil)]
            }
        }
        // 没有 TMDB 时也从豆瓣相册补一组本剧海报/剧照，缺失的分集剧照按集号轮换，而不是整部剧共用一张图。
        if let photosURL = URL(string: "https://m.douban.com/rexxar/api/v2/\(route)/\(id)/photos?start=0&count=12&type=R"),
           let photoData = try? await HTTP.json(HTTP.request(photosURL, referer: "https://m.douban.com/", timeout: 12)) {
            var pool: [URL] = []
            if let poster = show.poster { pool.append(poster) }
            for row in photoData.rows("photos") {
                let image = row["image"] as? JSON
                let raw = (image?["large"] as? JSON)?.text("url") ?? (image?["normal"] as? JSON)?.text("url") ?? ""
                if let url = URL.remote(raw), !pool.contains(where: { $0.absoluteString == url.absoluteString }) { pool.append(url) }
            }
            if pool.count > 1 { show.artworks = pool }
        }
        return show
    }
    static func person(_ member: CastMember) async throws -> (CastMember, [Series]) {
        guard let cid = member.doubanID, !cid.isEmpty else { throw Problem("缺少豆瓣影人 ID") }
        guard let detailURL = URL(string: "https://m.douban.com/rexxar/api/v2/celebrity/\(cid)"),
              let worksURL = URL(string: "https://m.douban.com/rexxar/api/v2/celebrity/\(cid)/works?start=0&count=24") else {
            throw Problem("影人地址无效")
        }
        async let detailTask = HTTP.json(HTTP.request(detailURL, referer: "https://m.douban.com/", timeout: 15))
        async let worksTask = HTTP.json(HTTP.request(worksURL, referer: "https://m.douban.com/", timeout: 15))
        let (detail, worksData) = try await (detailTask, worksTask)
        var person = member
        if !detail.text("title").isEmpty { person.name = detail.text("title") }
        let cover = (detail["cover"] as? JSON)?["large"] as? JSON
        person.avatar = URL.remote(cover?.text("url")) ?? person.avatar
        let extra = detail["extra"] as? JSON
        var info: [String] = []
        let infoRows = (extra?["info"] as? [[String]]) ?? []
        for pair in infoRows where pair.count >= 2 {
            let key = pair[0], value = pair[1]
            if key.contains("出生日期") { person.birthday = value }
            if key.contains("出生地") { person.birthplace = value }
            info.append("\(key)：\(value)")
        }
        let short = extra?.text("short_info") ?? ""
        if !short.isEmpty { person.professions = short.components(separatedBy: "/").first?.trimmed }
        let bio = [short, info.joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !bio.isEmpty { person.bio = bio }
        var works: [Series] = []
        var seen = Set<String>()
        for wrapper in worksData.rows("works") {
            guard let work = wrapper["work"] as? JSON else { continue }
            let title = work.text("title")
            let wid = work.text("id")
            guard !title.isEmpty, !wid.isEmpty else { continue }
            let kind = work.text("subtype") == "movie" ? "movie" : "tv"
            let year = work.text("year").isEmpty ? String(work.text("pubdate").prefix(4)) : work.text("year")
            let value = (work["rating"] as? JSON)?["value"] as? Double ?? 0
            let pic = (work["pic"] as? JSON)?["large"] as? String
            let poster = hdPoster(pic ?? work.text("cover_url"))
            let genres = (work["genres"] as? [String] ?? []).joined(separator: " · ")
            let roles = (wrapper["roles"] as? [String] ?? []).joined(separator: " / ")
            let show = Series(title: title.baseTitle, year: year, season: title.seasonNumber ?? 1, poster: poster,
                              douban: value > 0 ? String(format: "%.1f", value) : "", genre: genres,
                              doubanID: wid, kind: kind, remark: roles.isEmpty ? nil : roles)
            if seen.insert(show.id).inserted { works.append(show) }
        }
        return (person, works)
    }
}

/// 提取海报主色（按饱和度与亮度加权，压暗成适合做整屏背景的渐变底色）。
func dominantColor(of image: UIImage) -> Color {
    guard let cg = image.cgImage else { return .wine }
    let side = 20
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .wine }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
    var r = 0.0, g = 0.0, b = 0.0, weight = 0.0
    for i in stride(from: 0, to: pixels.count, by: 4) {
        let pr = Double(pixels[i]) / 255.0, pg = Double(pixels[i + 1]) / 255.0, pb = Double(pixels[i + 2]) / 255.0
        let maxC = max(pr, max(pg, pb)), minC = min(pr, min(pg, pb))
        let lum = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb
        guard lum > 0.06, lum < 0.94 else { continue }
        let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0
        let w = 0.25 + sat * 1.8 + (1 - abs(lum - 0.45)) * 0.6
        r += pr * w; g += pg * w; b += pb * w; weight += w
    }
    guard weight > 0.001 else { return .wine }
    var nr = r / weight, ng = g / weight, nb = b / weight
    let peak = max(nr, max(ng, nb), 0.001)
    nr = min(1, (nr / peak) * 0.78 + 0.04)
    ng = min(1, (ng / peak) * 0.78 + 0.04)
    nb = min(1, (nb / peak) * 0.78 + 0.04)
    return Color(red: nr, green: ng, blue: nb)
}

private func decodeArtworkImage(_ bytes: Data) -> UIImage? {
    if let source = CGImageSourceCreateWithData(bytes as CFData, nil) {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1080,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return UIImage(cgImage: cg) }
    }
    return UIImage(data: bytes)
}

/// 旧缓存 / 接口里可能还有 TMDB original 原图地址，统一降到适合手机屏幕的尺寸，避免每次拉几 MB 大图。
func optimizedArtworkURL(_ url: URL) -> URL {
    let text = url.absoluteString
    guard text.contains("/t/p/original/") else { return url }
    return URL(string: text.replacingOccurrences(of: "/t/p/original/", with: "/t/p/w780/")) ?? url
}

/// 同步内存缓存：预热完成的图片在视图创建时直接取到，避免滚动到才从磁盘/网络加载。
final class ArtworkMemoryCache {
    static let shared = ArtworkMemoryCache()
    private let cache = NSCache<NSURL, UIImage>()
    private init() { cache.totalCostLimit = 320 * 1024 * 1024 }
    func get(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }
    func set(_ image: UIImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height * 4))
    }
}

actor ImagePool {
    static let shared = ImagePool()
    private var pending: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 96 << 20, diskCapacity: 800 << 20, diskPath: "artwork")
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 16
        config.httpMaximumConnectionsPerHost = 12
        session = URLSession(configuration: config)
    }
    private static func fetch(_ candidate: URL, session: URLSession) async -> UIImage? {
        if Task.isCancelled { return nil }
        var request = HTTP.request(candidate, referer: HTTP.referer(for: candidate), timeout: 7)
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        guard let (bytes, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, bytes.count > 64,
              let image = decodeArtworkImage(bytes) else { return nil }
        return image
    }
    func image(_ url: URL) async -> UIImage? {
        let target = optimizedArtworkURL(url)
        if let cached = ArtworkMemoryCache.shared.get(target) { return cached }
        if let task = pending[target] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { [session] () -> UIImage? in
            var candidates = [target]
            let host = (target.host ?? "").lowercased()
            if host == "imagetmdb.com" {
                if let alternate = URL(string: target.absoluteString.replacingOccurrences(of: "https://imagetmdb.com", with: "https://image.tmdb.org")) { candidates.append(alternate) }
            } else if host == "image.tmdb.org" {
                if let alternate = URL(string: target.absoluteString.replacingOccurrences(of: "https://image.tmdb.org", with: "https://imagetmdb.com")) { candidates.append(alternate) }
            } else if host.contains("doubanio.com") {
                for replacement in ["img1.doubanio.com", "img9.doubanio.com"] where replacement != host {
                    if let alternate = URL(string: target.absoluteString.replacingOccurrences(of: host, with: replacement)) { candidates.append(alternate) }
                }
            }
            if candidates.count == 1 { return await Self.fetch(candidates[0], session: session) }
            // 多个候选域名同时竞速，谁先返回可用图片就用谁，不再一个域名超时后再等下一个。
            return await withTaskGroup(of: UIImage?.self) { group in
                for candidate in candidates {
                    group.addTask { await Self.fetch(candidate, session: session) }
                }
                for await result in group {
                    if let result { group.cancelAll(); return result }
                }
                return nil
            }
        }
        pending[target] = task
        let value = await task.value
        pending[target] = nil
        if let value { ArtworkMemoryCache.shared.set(value, for: target) }
        return value
    }
    /// 进页即整批预热，限制并发为 10，避免一次塞几百个请求导致排队超时。
    func warm(_ urls: [URL?], limit: Int = 24, concurrency: Int = 10) async {
        var seen = Set<String>()
        let list = urls.compactMap { $0 }.filter { seen.insert(optimizedArtworkURL($0).absoluteString).inserted }
        let queue = Array(list.prefix(limit))
        guard !queue.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var iterator = queue.makeIterator()
            var active = 0
            while active < min(max(1, concurrency), queue.count), let next = iterator.next() {
                active += 1
                group.addTask { [weak self] in _ = await self?.image(next) }
            }
            while true {
                guard let _ = await group.next() else { break }
                if Task.isCancelled { group.cancelAll(); break }
                if let next = iterator.next() {
                    group.addTask { [weak self] in _ = await self?.image(next) }
                }
            }
        }
    }
}

struct Artwork: View {
    let url: URL?
    var fallback: URL? = nil
    var wordmark: String? = nil
    /// true 时完整显示整张图（详情页 / 首页大海报用），false 时铺满裁切。
    var fit: Bool = false
    @State private var loaded: UIImage?
    @State private var key: URL?
    init(url: URL?, fallback: URL? = nil, wordmark: String? = nil, fit: Bool = false) {
        self.url = url
        self.fallback = fallback
        self.wordmark = wordmark
        self.fit = fit
        let primary = url ?? fallback
        let cached = primary.flatMap { ArtworkMemoryCache.shared.get(optimizedArtworkURL($0)) }
        _loaded = State(initialValue: cached)
        _key = State(initialValue: cached == nil ? nil : primary)
    }
    var body: some View {
        GeometryReader { size in
            ZStack {
                if let loaded, key == (url ?? fallback) {
                    Image(uiImage: loaded).resizable()
                        .aspectRatio(contentMode: (fit || wordmark != nil) ? .fit : .fill)
                        .frame(width: size.size.width, height: size.size.height, alignment: .center)
                } else if let wordmark {
                    Text(wordmark).font(.system(size: 40, weight: .heavy, design: .serif)).minimumScaleFactor(0.4).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    LinearGradient(colors: [ThemeStore.current.wine, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay(Image(systemName: "film").foregroundStyle(.secondary))
                }
            }.frame(width: size.size.width, height: size.size.height).clipped()
        }.task(id: [url?.absoluteString ?? "", fallback?.absoluteString ?? "", fit ? "fit" : "fill"]) {
            let primary = url ?? fallback
            if let primary, let cached = ArtworkMemoryCache.shared.get(optimizedArtworkURL(primary)) {
                if key != primary { loaded = cached; key = primary }
                return
            }
            var result: UIImage?
            if let url { result = await ImagePool.shared.image(url) }
            if result == nil, let fallback { result = await ImagePool.shared.image(fallback) }
            guard !Task.isCancelled else { return }
            loaded = result
            key = primary
        }
    }
}