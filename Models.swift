import Foundation
import Security

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Vault {
    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "Qinghe",
         kSecAttrAccount as String: name]
    }
    static func read(_ name: String) -> String {
        var options = query(name)
        options[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(options as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
    static func save(_ name: String, _ text: String) throws {
        var options = query(name)
        if text.isEmpty {
            let result = SecItemDelete(options as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw Problem("无法清除钥匙串记录") }
            return
        }
        let fields: [String: Any] = [kSecValueData as String: Data(text.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(options as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            options.merge(fields) { _, new in new }
            status = SecItemAdd(options as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem("钥匙串保存失败 (\(status))") }
    }
}

struct Episode: Codable, Identifiable, Hashable {
    let number: Int
    var title: String
    var overview: String = ""
    var still: URL?
    var runtime: Int?
    var id: Int { number }
    var code: String { String(format: "E%02d", number) }
    var label: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean.range(of: "(?i)^(?:第\\s*\\d+\\s*[集话]|(?:episode|ep|e)?\\s*\\d+)$", options: .regularExpression) != nil { return code }
        return code + " " + clean
    }
}

struct CastMember: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var role: String = ""
    var avatar: URL? = nil
    var tmdbID: Int? = nil
    var doubanID: String? = nil
    var bio: String? = nil
    var birthday: String? = nil
    var birthplace: String? = nil
    var professions: String? = nil
}

struct MediaCategory: Identifiable, Hashable {
    let id: String
    let title: String
    let provider: String
    let kind: String
    let path: String
    var sort: String = "recommend"
}

struct DoubanCategoryGroup: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let categories: [MediaCategory]
}

struct LinkInfo: Codable, Hashable {
    var raw: String = ""
    var size: String? = nil
    var quality: String? = nil
    var tags: [String] = []
    var path: String? = nil
    var bytes: Int64? = nil
}

struct Series: Identifiable, Codable, Hashable {
    var title: String
    var year: String = ""
    var season = 1
    var tmdb: Int?
    var poster: URL?
    var backdrop: URL?
    var logo: URL?
    var synopsis = ""
    var rating = ""
    var douban = ""
    var genre = ""
    var episodes: [Episode] = []
    var seasons: [Int] = []
    /// TMDB 每一季的真实名称（自定义季名 / 第一季 / Season 1 等）。
    var seasonNames: [Int: String]? = nil
    var cast: [CastMember]? = nil
    var directors: [String]? = nil
    var doubanID: String? = nil
    var kind: String? = nil
    var area: String? = nil
    var language: String? = nil
    var duration: String? = nil
    var totalEpisodes: Int? = nil
    var seriesEpisodes: Int? = nil
    var seasonEpisodes: Int? = nil
    var airedEpisodes: Int? = nil
    var aliases: String? = nil
    var remark: String? = nil
    var infoTags: [String]? = nil
    /// 该剧在 TMDB 抓到的多张官方海报/剧照，用于补齐缺失的分集剧照。
    var artworks: [URL]? = nil
    var id: String {
        let prefix = isMovie ? "movie" : "tv"
        return (tmdb.map { "\(prefix):\($0)" } ?? "\(title)|\(year)") + ":S\(season)"
    }
    var displayName: String { season > 1 ? "\(title) 第\(season)季" : title }
    var isMovie: Bool { kind == "movie" }
    var castMembers: [CastMember] { cast ?? [] }
    var directorNames: [String] { directors ?? [] }
    func episode(_ number: Int) -> Episode {
        episodes.first { $0.number == number } ?? Episode(number: number, title: "")
    }
    /// 选季菜单显示名：有 TMDB 季名就显示季名；特别篇固定；没有季名时回退到「第 N 季」。
    func seasonDisplayName(_ value: Int) -> String {
        if value <= 0 { return "特别篇" }
        let fallback = "第\(value)季"
        guard let raw = seasonNames?[value]?.trimmed, !raw.isEmpty else { return fallback }
        let lower = raw.lowercased()
        let compact = raw.replacingOccurrences(of: " ", with: "")
        if compact == fallback { return fallback }
        if lower == "season \(value)" || lower == "series \(value)" { return fallback }
        if raw.contains("季") || lower.contains("season") { return raw }
        return "\(fallback) · \(raw)"
    }
    /// 本剧可用的图片池：优先官方海报，再掺入背景图；用于 TMDB 没刮到分集剧照时逐集轮换。
    var artPool: [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in (artworks ?? []) + [poster, backdrop].compactMap({ $0 }) where seen.insert(url.absoluteString).inserted {
            result.append(url)
        }
        return result
    }
    /// 分集卡片图：正常用 TMDB 刮到的每集剧照；TMDB 官网没有该集剧照时，回退整剧统一的背景图/海报。
    func artwork(for episode: Episode) -> URL? {
        episode.still ?? backdrop ?? poster
    }
}

/// 单部剧在播放器里的个人偏好：退出重进、切集、自动连播整季都沿用同一套设置。
struct ShowPlaybackPrefs: Codable {
    var fill: Bool? = nil
    var danmakuOn: Bool? = nil
    var onlineSubtitleOn: Bool? = nil
    /// 内嵌字幕选择的标题；"" 表示明确关闭内嵌字幕；nil 表示还没手动选过。
    var subtitleTitle: String? = nil
    var audioTitle: String? = nil
    var rate: Float? = nil
}

enum ShowPlaybackVault {
    private static func key(_ id: String) -> String { "qinghe.playback.v1." + id }
    static func load(_ id: String) -> ShowPlaybackPrefs {
        guard let data = UserDefaults.standard.data(forKey: key(id)),
              let value = try? JSONDecoder().decode(ShowPlaybackPrefs.self, from: data) else { return ShowPlaybackPrefs() }
        return value
    }
    static func save(_ prefs: ShowPlaybackPrefs, _ id: String) {
        if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: key(id)) }
    }
}

struct Watch: Identifiable, Codable, Hashable {
    var show: Series
    var episode: Episode
    var seconds: Double
    var duration: Double
    var source: String
    var id: String { show.id }
    var fraction: Double { duration > 0 ? min(1, seconds / duration) : 0 }
}

struct Site: Codable, Identifiable, Hashable {
    let name, api: String
    var id: String { api }
}

struct Hit: Identifiable, Hashable {
    var show: Series
    let site: Site
    let key: String
    var id: String { site.id + "|" + key }
}

struct Line: Identifiable, Hashable {
    let site: Site
    let flag: String
    let drive: String
    let items: [Int: String]
    var labels: [Int: String] = [:]
    var art: URL?
    var direct = false
    var infos: [Int: LinkInfo] = [:]
    /// 浏览器嗅探出的直链需要的请求头（Referer / User-Agent 等）。
    var headers: [String: String] = [:]
    var id: String { site.id + "|" + flag }
    /// 猫源接口 vod_play_from 里的原始选项名（例如「百度」「百度无限」「夸克」），不再折叠成网盘类型。
    var optionTitle: String {
        let name = flag.trimmed
        if !name.isEmpty { return name }
        let fallback = drive.trimmed
        return fallback.isEmpty ? "线路" : fallback
    }
    func optionDetail(episode: Int? = nil) -> String {
        var pieces: [String] = []
        let title = optionTitle
        if !drive.trimmed.isEmpty, drive.trimmed != title { pieces.append(drive.trimmed) }
        let info = episode.flatMap { infos[$0] }
        let q = (info?.quality ?? quality).trimmed
        if !q.isEmpty, q != title { pieces.append(q) }
        if let size = info?.size?.trimmed, !size.isEmpty, size != title { pieces.append(size) }
        if let info {
            let extras = info.tags.filter { !["4K", "1080P", "720P"].contains($0) && $0 != q && $0 != title }
            pieces.append(contentsOf: extras.prefix(2))
        }
        return pieces.joined(separator: " · ")
    }
    var quality: String {
        let value = flag.uppercased()
        if value.contains("2160") || value.contains("4K") { return "4K" }
        if value.contains("1080") { return "1080P" }
        if value.contains("720") { return "720P" }
        let tags = infos.values.flatMap { $0.tags }
        if tags.contains("4K") { return "4K" }
        if tags.contains("1080P") { return "1080P" }
        if tags.contains("720P") { return "720P" }
        return infos.values.compactMap { $0.quality }.first { !$0.isEmpty } ?? ""
    }
}

struct StreamSource: Hashable {
    var url: URL
    var headers: [String: String] = [:]
    var label: String = ""
}

struct Stream {
    var sources: [StreamSource]
    var quality = ""
    var info: LinkInfo? = nil
    var primary: StreamSource? { sources.first }
}

struct TrackChoice: Identifiable, Hashable {
    let id: Int
    let title: String
    let detail: String
}

struct SkipProfile: Codable, Equatable {
    var introOn = true
    var introStart = 0.0
    var introEnd = 0.0
    var outroOn = true
    var outroStart = 0.0
    var hasIntro: Bool { introEnd > introStart + 0.5 }
    var hasOutro: Bool { outroStart > 0.5 }
}

enum SkipVault {
    private static func key(_ id: String) -> String { "qinghe.skip." + id }
    static func load(_ id: String) -> SkipProfile {
        guard let data = UserDefaults.standard.data(forKey: key(id)),
              let value = try? JSONDecoder().decode(SkipProfile.self, from: data) else { return SkipProfile() }
        return value
    }
    static func save(_ profile: SkipProfile, _ id: String) {
        if let data = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(data, forKey: key(id)) }
    }
}

extension URL {
    static func remote(_ raw: String?) -> URL? {
        guard var value = raw?.trimmed, !value.isEmpty, value.lowercased() != "null" else { return nil }
        if value.hasPrefix("//") { value = "https:" + value }
        else if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            guard value.contains(".") else { return nil }
            value = "https://" + value
        }
        if let url = URL(string: value) { return url }
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        return URL(string: encoded)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var plainText: String {
        var value = self
        value = value.replacingOccurrences(of: "\\[a=[^\\]]*\\]|\\[/a\\]", with: "", options: .regularExpression)
        value = value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&quot;": "\"", "&#39;": "'", "&lt;": "<", "&gt;": ">"]
        for (key, replacement) in entities { value = value.replacingOccurrences(of: key, with: replacement) }
        return value.trimmed
    }
    func capture(_ regex: String) -> String? {
        guard let pattern = try? NSRegularExpression(pattern: regex, options: [.caseInsensitive]),
              let match = pattern.firstMatch(in: self, range: NSRange(startIndex..<endIndex, in: self)),
              let range = Range(match.range(at: 1), in: self) else { return nil }
        return String(self[range])
    }
    var canonical: String {
        lowercased().replacingOccurrences(of: "[\\s·.\\-_:：]+", with: "", options: .regularExpression)
    }
    var seasonNumber: Int? {
        capture("(?:第\\s*([零〇一二两三四五六七八九十百\\d]+)\\s*季)").flatMap(Self.numeric) ?? capture("(?:^|[^a-z])s(\\d{1,2})(?:e|\\b)").flatMap(Int.init)
    }
    var baseTitle: String {
        replacingOccurrences(of: "(?i)\\s*(?:第\\s*[零〇一二两三四五六七八九十百\\d]+\\s*季|S\\d{1,2})\\s*$", with: "", options: .regularExpression).trimmed
    }
    static func numeric(_ input: String) -> Int? {
        if let number = Int(input) { return number }
        let digits = Array("零一二三四五六七八九")
        var total = 0, digit = 0
        for char in input {
            if char == "十" || char == "百" {
                total += Swift.max(1, digit) * (char == "十" ? 10 : 100)
                digit = 0
            } else if let index = digits.firstIndex(of: char == "两" ? "二" : char == "〇" ? "零" : char) {
                digit = digit * 10 + index
            } else { return nil }
        }
        return total + digit
    }
    var episodeNumber: Int? {
        let name = replacingOccurrences(of: "(?i)\\b(?:720|1080|2160|4320)p?|\\b[48]k\\b|\\b(?:19|20)\\d\\d\\b|[hx]\\.?26[45]", with: " ", options: .regularExpression)
        if name.range(of: "预告|花絮|特辑|幕后|番外|trailer", options: [.regularExpression,.caseInsensitive]) != nil { return nil }
        if let cn = name.capture("第\\s*([零〇一二两三四五六七八九十百\\d]{1,6})\\s*[集话期]") { return Self.numeric(cn) }
        for regex in ["(?:s\\d+\\s*)?ep?[._ -]*(\\d{1,4})(?!\\d)", "^\\s*(\\d{1,3})(?!\\d)", "(?:^|[^0-9])(\\d{1,3})(?:集|话|期|\\s|\\.|$)"] {
            if let value = name.capture(regex) { return Int(value) }
        }
        return nil
    }
}

struct LibraryData: Codable {
    var recent: [Watch] = []
    var saved: [Series] = []
    var later: [Series] = []
    var disabled: Set<String> = []
    var positions: [String: Double] = [:]
    var matches: [String: Int] = [:]
    static let url = URL.applicationSupportDirectory.appendingPathComponent("Library.json")
    static func load() -> LibraryData {
        guard let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return LibraryData() }
        return decoded
    }
    func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
