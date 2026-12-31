import Foundation
import CryptoKit
import SwiftUI
import UIKit


/// 猫源配置里自带的弹幕接口（由 Runtime 读取猫源 /config 里的 danmaku 字段回传给 App）。
struct CatDanmaku: Codable, Hashable, Identifiable {
    var name: String = "猫源弹幕"
    var url: String = ""
    var id: String { name + "|" + url }
}

struct CatSource: Codable, Identifiable, Hashable {
    var id: String
    var address: String
    var name: String = "猫源"
    var md5: String = ""
    var siteCount: Int = 0
    var size: Int64 = 0
    var updatedAt: Date = Date()
    var active: Bool = false
    var cached: Bool = true
}

/// 修复猫源自带的百度网盘代理：代理请求上游 pan.baidu.com 时只带了 UA/Referer，
/// 没有带用户刚保存的百度 Cookie，导致百度 dlink 直接 403。
/// 新版猫源下载后（以及 App 启动已有猫源时）注入 Cookie 到代理 header。
enum CatBundlePatcher {
    private static let rules: [(String, String)] = [
        ("o={...qXt(\"\",KXt)},c={...qXt()}",
         "o={...qXt(n.baidu_cookie,KXt)},c={...qXt(n.baidu_cookie)}"),
        ("VXt(t,d.dlink,Yti(),",
         "VXt(t,d.dlink,{...Yti(),...(n.baidu_cookie?{Cookie:n.baidu_cookie}:{})},")
    ]
    static func patch(_ text: String) -> String {
        var value = text
        for (old, new) in rules where !value.contains(new) {
            value = value.replacingOccurrences(of: old, with: new)
        }
        return value
    }
    static func apply(to file: URL) {
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { return }
        let patched = patch(text)
        guard patched != text else { return }
        try? Data(patched.utf8).write(to: file, options: .atomic)
    }
    static func applyAll(root: URL) {
        for name in ["current", "pending", "previous"] {
            apply(to: root.appendingPathComponent(name, isDirectory: true).appendingPathComponent("index.js"))
        }
    }
}

@MainActor final class Subscription: ObservableObject {
    @Published var sites: [Site] = []
    @Published var danmaku: [CatDanmaku] = []
    /// 猫源自带的「配置中心」网页路径（例如 /website），由 Runtime 探测后随握手/live.json 回传。
    @Published var configPage = ""
    /// 猫源配置里名字带「配置/设置」或 api 带 baseset 的配置中心站点条目。
    @Published var configSites: [Site] = []
    @Published var status = "尚未导入订阅"
    @Published var busy = false
    @Published var port: Int?
    @Published var health = ""
    @Published var sources: [CatSource] = []
    private(set) var generation = 0
    private var started = false
    private let root = URL.applicationSupportDirectory.appendingPathComponent("Cat", isDirectory: true)
    private var startupMarker: URL { root.appendingPathComponent("startup-in-progress") }
    private var liveURL: URL { root.appendingPathComponent("live.json") }
    private var reloadRequestURL: URL { root.appendingPathComponent("reload-request") }
    private var reloadResultURL: URL { root.appendingPathComponent("reload-result.json") }
    private var restartRequestURL: URL { root.appendingPathComponent("restart-request") }
    private var restartResultURL: URL { root.appendingPathComponent("restart-result.json") }
    private var sourcesURL: URL { root.appendingPathComponent("sources.json") }
    private var sourcesRoot: URL { root.appendingPathComponent("sources", isDirectory: true) }
    private var watchTask: Task<Void, Never>?
    private var watchFailures = 0
    private var recovering = false
    private var lastRecovery = Date.distantPast
    private struct Handshake: Decodable {
        var sites: [Site]?
        var danmaku: [CatDanmaku]?
        var configPage: String?
        var configSites: [Site]?
        var port: Int?
        var fallback: Bool?
        var error: String?
        var exitCode: Int?
        var generation: Int?
        var reloaded: Bool?
    }
    private struct LiveState: Decodable {
        var sites: [Site]?
        var danmaku: [CatDanmaku]?
        var configPage: String?
        var configSites: [Site]?
        var port: Int?
        var generation: Int?
    }
    private struct ReloadResult: Decodable {
        var ok: Bool?
        var message: String?
        var generation: Int?
    }
    private struct RestartResult: Decodable {
        var ok: Bool?
        var message: String?
        var generation: Int?
        var port: Int?
    }
    var api: CatAPI? {
        guard let port else { return nil }
        let origin = "http://127.0.0.1:\(port)"
        // 猫源配置里有些弹幕地址是相对路径（如 /danmusearch），补全成本机端口地址后再交给播放器。
        let list = danmaku.map { item -> CatDanmaku in
            var copy = item
            let value = copy.url.trimmed
            if value.hasPrefix("//") { copy.url = "http:" + value }
            else if value.hasPrefix("/") { copy.url = origin + value }
            return copy
        }
        return CatAPI(port: port, danmaku: list)
    }
    /// 猫源自带配置中心网页的完整地址（例如 http://127.0.0.1:端口/website）。
    var configCenterURL: URL? {
        guard let port, !configPage.isEmpty, let url = URL(string: "http://127.0.0.1:\(port)\(configPage)") else { return nil }
        return url
    }
    /// 主动探测猫源配置中心网页：优先用猫源配置里「配置/设置」站点的 api，再依次试 /website、/config 等常见路由。
    /// 只认返回 HTML 的地址，找到后写入 configPage，供网盘管理页内嵌网页打开。
    func detectConfigPage() async -> String? {
        guard let port else { return nil }
        let base = "http://127.0.0.1:\(port)"
        var candidates: [String] = []
        func add(_ raw: String) {
            var value = raw.trimmed
            guard !value.isEmpty else { return }
            let lower = value.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                guard let url = URL(string: value), let host = url.host?.lowercased(),
                      ["127.0.0.1", "localhost", "::1"].contains(host) else { return }
                value = url.path + (url.query.map { "?" + $0 } ?? "")
            }
            if !value.hasPrefix("/") { value = "/" + value }
            guard value.count <= 180, !candidates.contains(value) else { return }
            candidates.append(value)
        }
        for site in configSites {
            if site.api.hasPrefix("/") || site.api.lowercased().hasPrefix("http") { add(site.api) }
        }
        for path in ["/website", "/config", "/settings", "/setting", "/admin", "/baseset", "/panel", "/configcenter", "/config-center", "/manage", "/"] { add(path) }
        let list = Array(candidates.prefix(14))
        let checks = await withTaskGroup(of: (Int, String).self) { group -> [(Int, String)] in
            for (index, path) in list.enumerated() {
                group.addTask {
                    guard let url = URL(string: base + path) else { return (index, "") }
                    var request = URLRequest(url: url, timeoutInterval: 4)
                    request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
                    request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
                    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          let http = response as? HTTPURLResponse, http.statusCode == 200 else { return (index, "") }
                    let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                    let head = String(decoding: data.prefix(1200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let html = type.contains("text/html") || head.hasPrefix("<!doctype") || head.hasPrefix("<html")
                    return (index, html ? path : "")
                }
            }
            var results: [(Int, String)] = []
            for await item in group { results.append(item) }
            return results
        }
        let found = checks.sorted { $0.0 < $1.0 }.first { !$1.isEmpty }?.1 ?? ""
        if !found.isEmpty, found != configPage { configPage = found }
        return found.isEmpty ? nil : found
    }
    func boot() async {
        let fm = FileManager.default
        if started { syncLive(); return }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        // 清理上次 App 被系统杀掉 / 崩溃遗留的启动标记，避免永久卡在“已暂停自动启动”。
        try? fm.removeItem(at: startupMarker)
        CatBundlePatcher.applyAll(root: root)
        loadSources()
        guard !busy, ["current", "pending", "previous"].contains(where: {
            fm.fileExists(atPath: root.appendingPathComponent($0).path)
        }) else { return }
        busy = true
        defer { busy = false }
        do {
            try await launch()
            registerCurrentIfNeeded()
            startWatch()
        } catch {
            started = false
            status = error.localizedDescription
        }
    }
    private func launch() async throws {
        guard !started else { return }
        guard let script = Bundle.main.url(forResource: "start", withExtension: "cjs", subdirectory: "Runtime") else {
            throw Problem("缺少 Runtime/start.cjs")
        }
        let fm = FileManager.default
        try Data([1]).write(to: startupMarker, options: .atomic)
        started = true
        status = "正在启动本机猫源…"
        let file = root.appendingPathComponent("status-\(UUID().uuidString).json")
        QHStart(script.path, root.path, file.path)
        for _ in 0..<400 {
            try await Task.sleep(for: .milliseconds(200))
            guard let bytes = try? Data(contentsOf: file), let reply = try? JSONDecoder().decode(Handshake.self, from: bytes) else { continue }
            try? fm.removeItem(at: startupMarker)
            try? fm.removeItem(at: file)
            guard let list = reply.sites, let value = reply.port, !list.isEmpty else {
                started = false
                let reason = switch reply.error {
                case "runtime": "猫源网络兼容层加载失败"
                case "engine-memory": "无法为猫源引擎分配启动内存"
                case "engine-exit": "猫源引擎提前退出（\(reply.exitCode ?? -1)）"
                case "config": "读取猫源配置失败"
                case "script": "加载猫源脚本失败"
                case "listen": "猫源没有启动本机服务"
                case "sites": "猫源没有返回可用站点"
                default: "猫源启动失败"
                }
                throw Problem("\(reason)，可在猫源订阅页重新导入。")
            }
            apply(sites: list, port: value)
            if let d = reply.danmaku { danmaku = d }
            if let page = reply.configPage, page != configPage { configPage = page }
            if let cs = reply.configSites, cs != configSites { configSites = cs }
            if let g = reply.generation { generation = g }
            status = reply.fallback == true ? "更新加载失败，已恢复上次可用版本" : "本机运行中 · \(sites.count) 个站点"
            syncLive()
            return
        }
        try? fm.removeItem(at: startupMarker)
        started = false
        throw Problem("本机脚本启动超时，请点「重试启动」。")
    }
    private func apply(sites list: [Site], port value: Int) {
        var seen = Set<String>()
        let clean = list.filter { seen.insert($0.api).inserted }
        if sites.map(\.api) != clean.map(\.api) { sites = clean }
        if port != value { port = value }
    }
    /// 读取 Node 热更新写出的 live.json；端口或站点变化时自动切换，无需重启 App。
    private func syncLive() {
        guard started else { return }
        guard let data = try? Data(contentsOf: liveURL), let live = try? JSONDecoder().decode(LiveState.self, from: data),
              let list = live.sites, let value = live.port, !list.isEmpty else { return }
        let changed = value != port || (live.generation != nil && live.generation != generation)
        apply(sites: list, port: value)
        if let d = live.danmaku, d != danmaku { danmaku = d }
        if let page = live.configPage, page != configPage { configPage = page }
        if let cs = live.configSites, cs != configSites { configSites = cs }
        if let g = live.generation { generation = g }
        if changed && !busy && health.isEmpty {
            status = "本机运行中 · \(sites.count) 个站点"
        }
    }
    private func startWatch() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6))
                guard let self else { return }
                await self.watchTick()
            }
        }
    }
    /// App 回到前台时立刻探活；若本地服务已失效，不等下一次轮询，直接重启本机猫源服务并恢复端口。
    func appBecameActive() async {
        guard started else { return }
        syncLive()
        await watchTick()
        if watchFailures > 0 {
            try? await Task.sleep(for: .seconds(1))
            await watchTick()
            if watchFailures >= 2 { await recoverCatRuntime() }
        }
    }
    private func probeHealth() async -> Bool {
        guard let value = port, let url = URL(string: "http://127.0.0.1:\(value)/config") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 只要能收到 HTTP 响应就说明本机猫源服务还活着：/config 偶发 4xx/5xx 不该被误判成“断连”然后被重启。
            return code > 0
        } catch { return false }
    }
    private func watchTick() async {
        guard UIApplication.shared.applicationState == .active else { return }
        syncLive()
        guard port != nil else { return }
        let ok = await probeHealth()
        if ok {
            watchFailures = 0
            if !health.isEmpty { health = "" }
            return
        }
        watchFailures += 1
        if watchFailures >= 5 {
            health = "猫源服务暂未响应，正在自动恢复…"
            await recoverCatRuntime()
        }
    }
    /// 不重启 App、不打断 Node 进程：让 start.cjs 停掉旧服务并重新加载 current/index.js，换新端口后写回 live.json。
    private func recoverCatRuntime() async {
        guard !recovering else { return }
        guard Date().timeIntervalSince(lastRecovery) >= 12 else { return }
        recovering = true
        lastRecovery = Date()
        defer { recovering = false }
        let fm = FileManager.default
        let oldGeneration = generation
        let oldPort = port
        health = "猫源服务暂未响应，正在自动恢复…"
        try? fm.removeItem(at: restartResultURL)
        try? Data("\(Date().timeIntervalSince1970)".utf8).write(to: restartRequestURL, options: .atomic)
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(300))
            if let data = try? Data(contentsOf: restartResultURL), let result = try? JSONDecoder().decode(RestartResult.self, from: data) {
                if result.ok == true {
                    syncLive()
                    if let value = result.port, value != port { port = value }
                    if let g = result.generation { generation = g }
                    try? fm.removeItem(at: restartRequestURL)
                    // 等新端口真正可响应再清掉提示。
                    for _ in 0..<40 {
                        if await probeHealth() {
                            watchFailures = 0
                            health = ""
                            status = "本机运行中 · \(sites.count) 个站点（已自动恢复）"
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    health = "猫源服务已重启，正在等待恢复响应…"
                    return
                }
                try? fm.removeItem(at: restartRequestURL)
                health = "猫源自动恢复失败，稍后会自动重试…"
                return
            }
            if let data = try? Data(contentsOf: liveURL), let live = try? JSONDecoder().decode(LiveState.self, from: data),
               let g = live.generation, g != oldGeneration, let value = live.port, let list = live.sites, !list.isEmpty {
                apply(sites: list, port: value)
                if let d = live.danmaku { danmaku = d }
                if let page = live.configPage { configPage = page }
                if let cs = live.configSites { configSites = cs }
                generation = g
                if value != oldPort { try? fm.removeItem(at: restartRequestURL) }
                if await probeHealth() {
                    watchFailures = 0
                    health = ""
                    status = "本机运行中 · \(sites.count) 个站点（已自动恢复）"
                    return
                }
            }
        }
        health = "猫源自动恢复超时，将继续自动重试…"
    }
    /// 运行中下载完新订阅后调用：由 Node 先启动新版本，成功再切换，失败保留旧版本。
    private func hotReload() async throws {
        let fm = FileManager.default
        let pending = root.appendingPathComponent("pending", isDirectory: true)
        guard fm.fileExists(atPath: pending.path) else { throw Problem("没有待更新的猫源文件，请重新导入。") }
        try? fm.removeItem(at: reloadResultURL)
        let oldGeneration = generation
        let oldPort = port
        status = "正在热更新猫源…"
        try Data("\(Date().timeIntervalSince1970)".utf8).write(to: reloadRequestURL, options: .atomic)
        let deadline = Date().addingTimeInterval(85)
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(300))
            if let data = try? Data(contentsOf: reloadResultURL), let result = try? JSONDecoder().decode(ReloadResult.self, from: data) {
                if result.ok == true {
                    if let g = result.generation { generation = g }
                    syncLive()
                    if port == oldPort && generation == oldGeneration {
                        // 极少数情况下 live.json 尚未落盘，等下一拍同步。
                        try? await Task.sleep(for: .milliseconds(350))
                        syncLive()
                    }
                    status = "猫源已热更新 · \(sites.count) 个站点"
                    return
                }
                try? fm.removeItem(at: reloadRequestURL)
                let reason = result.message?.trimmed ?? ""
                throw Problem(reason.isEmpty ? "更新失败，继续使用旧版本。" : "更新失败，继续使用旧版本：\(reason)")
            }
            if let data = try? Data(contentsOf: liveURL), let live = try? JSONDecoder().decode(LiveState.self, from: data),
               let g = live.generation, g != oldGeneration {
                if let next = live.generation { generation = next }
                syncLive()
                status = "猫源已热更新 · \(sites.count) 个站点"
                return
            }
        }
        throw Problem("热更新超时，继续使用旧版本；稍后会自动重试同步。")
    }
    func install(_ address: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            guard var parts = URLComponents(string: address.trimmed), parts.scheme == "https", parts.host != nil,
                  parts.path.hasSuffix("index.js.md5") || parts.path.hasSuffix("index.js") else { throw Problem("请输入 HTTPS 的 index.js.md5 或 index.js 订阅地址。") }
            let auth = parts.user.map { "Basic " + Data(($0 + ":" + (parts.password ?? "")).utf8).base64EncodedString() }
            parts.user = nil
            parts.password = nil
            let folder = (parts.path as NSString).deletingLastPathComponent
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            func download(_ name: String, optional: Bool = false) async throws -> Data {
                var location = parts
                location.path = (folder == "/" ? "" : folder) + "/" + name
                guard let url = location.url else { throw Problem("无效订阅路径") }
                var request = URLRequest(url: url, timeoutInterval: 90)
                request.setValue(auth, forHTTPHeaderField: "Authorization")
                let (body, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode
                if optional && code == 404 { return Data() }
                guard code == 200, !body.isEmpty else { throw Problem("\(name) 下载失败，HTTP \(code ?? 0)") }
                return body
            }
            status = "检查订阅版本…"
            let expected = String(decoding: try await download("index.js.md5"), as: UTF8.self).trimmed.lowercased()
            guard expected.count == 32 && expected.allSatisfy({ $0.isHexDigit }) else { throw Problem("订阅返回的 MD5 格式无效") }
            status = "正在下载猫源…"
            let js = try await download("index.js")
            let checksum = Insecure.MD5.hash(data: js).map { String(format: "%02x", $0) }.joined()
            guard checksum == expected else { throw Problem("文件校验失败，保留原版本。") }
            let config = try await download("index.config.js", optional: true)
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let stage = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let pending = root.appendingPathComponent("pending", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }
            let patchedJS = Data(CatBundlePatcher.patch(String(decoding: js, as: UTF8.self)).utf8)
            try patchedJS.write(to: stage.appendingPathComponent("index.js"), options: .completeFileProtectionUntilFirstUserAuthentication)
            if !config.isEmpty { try config.write(to: stage.appendingPathComponent("index.config.js"), options: .completeFileProtectionUntilFirstUserAuthentication) }
            let sid = Self.sourceID(address.trimmed)
            let cache = sourcesRoot.appendingPathComponent(sid, isDirectory: true)
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            try patchedJS.write(to: cache.appendingPathComponent("index.js"), options: .completeFileProtectionUntilFirstUserAuthentication)
            if !config.isEmpty { try config.write(to: cache.appendingPathComponent("index.config.js"), options: .completeFileProtectionUntilFirstUserAuthentication) }
            try Data(expected.utf8).write(to: cache.appendingPathComponent("index.js.md5"), options: .atomic)
            let previous = sources.first { $0.id == sid }
            var entry = previous ?? CatSource(id: sid, address: address.trimmed, name: Self.sourceName(address.trimmed))
            entry.address = address.trimmed
            // 更新缓存 / 重新导入保留用户自定义的名称，只有没名字时才用域名兜底。
            if entry.name.trimmed.isEmpty { entry.name = Self.sourceName(address.trimmed) }
            entry.md5 = expected
            entry.size = Int64(patchedJS.count + config.count)
            entry.siteCount = sites.count
            entry.updatedAt = Date()
            entry.cached = true
            entry.active = true
            for i in sources.indices where sources[i].id != sid { sources[i].active = false }
            if let i = sources.firstIndex(where: { $0.id == sid }) { sources[i] = entry } else { sources.append(entry) }
            saveSources()
            try Vault.save("subscription", address.trimmed)
            if fm.fileExists(atPath: pending.path) { try fm.removeItem(at: pending) }
            try fm.moveItem(at: stage, to: pending)
            if started {
                try await hotReload()
            } else {
                try await launch()
                startWatch()
            }
            registerCurrentIfNeeded()
        } catch { status = error.localizedDescription }
    }

    // MARK: - 多个猫源订阅与本地缓存
    static func sourceID(_ address: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(address.trimmed.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(digest.prefix(12))
    }
    static func sourceName(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host else { return "猫源" }
        let folder = url.deletingLastPathComponent().lastPathComponent
        return folder.isEmpty || folder == "/" ? host : host
    }
    private func loadSources() {
        if let data = try? Data(contentsOf: sourcesURL), let list = try? JSONDecoder().decode([CatSource].self, from: data) {
            sources = list
        }
    }
    private func saveSources() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(sources) { try? data.write(to: sourcesURL, options: .atomic) }
    }
    private func registerCurrentIfNeeded() {
        guard !sites.isEmpty else { return }
        let address = Vault.read("subscription").trimmed
        guard !address.isEmpty else { return }
        let sid = Self.sourceID(address)
        if let i = sources.firstIndex(where: { $0.id == sid }) {
            sources[i].siteCount = sites.count
            sources[i].active = true
            for j in sources.indices where j != i { sources[j].active = false }
            saveSources()
            return
        }
        let js = root.appendingPathComponent("current/index.js")
        let attrs = try? FileManager.default.attributesOfItem(atPath: js.path)
        let size = ((attrs?[.size] as? NSNumber)?.int64Value) ?? 0
        for i in sources.indices { sources[i].active = false }
        sources.append(CatSource(id: sid, address: address, name: Self.sourceName(address), md5: "", siteCount: sites.count, size: size, updatedAt: Date(), active: true))
        saveSources()
    }
    /// 切换已缓存猫源：复制其本地缓存到 pending，再热更新或启动。
    func activate(_ source: CatSource) async {
        guard !busy else { return }
        if !FileManager.default.fileExists(atPath: sourcesRoot.appendingPathComponent(source.id).appendingPathComponent("index.js").path) {
            await install(source.address)
            return
        }
        busy = true
        defer { busy = false }
        let fm = FileManager.default
        let cache = sourcesRoot.appendingPathComponent(source.id, isDirectory: true)
        let pending = root.appendingPathComponent("pending", isDirectory: true)
        do {
            let stage = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }
            // 整目录搬过去：除脚本和配置外，也带上配置中心网页/猫咪登录后写进工作目录的凭据文件。
            let cached = (try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? []
            for item in cached { try fm.copyItem(at: item, to: stage.appendingPathComponent(item.lastPathComponent)) }
            if fm.fileExists(atPath: pending.path) { try fm.removeItem(at: pending) }
            try fm.moveItem(at: stage, to: pending)
            try Vault.save("subscription", source.address)
            for i in sources.indices {
                sources[i].active = sources[i].id == source.id
                if sources[i].id == source.id { sources[i].updatedAt = Date() }
            }
            saveSources()
            if started {
                try await hotReload()
            } else {
                try await launch()
                startWatch()
            }
        } catch {
            status = "切换猫源失败：\(error.localizedDescription)"
        }
    }
    /// 配置中心网页里保存的凭据/配置落在 current 工作目录；同步回当前猫源缓存，
    /// 这样切换猫源再切回来扫码结果还在，网盘线路依然能播（上下游共用同一份凭据）。
    func syncCurrentToCache() {
        let fm = FileManager.default
        let current = root.appendingPathComponent("current", isDirectory: true)
        guard let active = sources.first(where: { $0.active }) else { return }
        let cache = sourcesRoot.appendingPathComponent(active.id, isDirectory: true)
        guard fm.fileExists(atPath: current.path) else { return }
        try? fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let items = (try? fm.contentsOfDirectory(at: current, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent != "index.js" {
            let target = cache.appendingPathComponent(item.lastPathComponent)
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: item, to: target)
        }
    }
    /// 给猫源改一个自己喜欢的名字；留空则恢复默认的域名名称。
    func rename(_ source: CatSource, to raw: String) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        let clean = String(raw.trimmed.prefix(24))
        sources[index].name = clean.isEmpty ? Self.sourceName(sources[index].address) : clean
        saveSources()
    }
    func remove(_ source: CatSource) {
        let fm = FileManager.default
        let wasActive = source.active || sources.first(where: { $0.id == source.id })?.active == true
        try? fm.removeItem(at: sourcesRoot.appendingPathComponent(source.id, isDirectory: true))
        sources.removeAll { $0.id == source.id }
        saveSources()
        guard wasActive else { return }
        // 删掉的是当前使用的猫源：优先自动切到其他已缓存的猫源；一个都不剩就停用并清空状态。
        let cached = sources.filter {
            fm.fileExists(atPath: sourcesRoot.appendingPathComponent($0.id, isDirectory: true).appendingPathComponent("index.js").path)
        }
        if let next = cached.first ?? sources.first {
            status = "正在切换到「\(next.name)」…"
            Task { await activate(next) }
        } else {
            resetSource()
        }
    }
    private func resetSource() {
        let fm = FileManager.default
        for name in ["current", "pending", "previous"] {
            try? fm.removeItem(at: root.appendingPathComponent(name, isDirectory: true))
        }
        for file in ["live.json", "reload-request", "reload-result.json", "restart-request", "restart-result.json", "status.json"] {
            try? fm.removeItem(at: root.appendingPathComponent(file))
        }
        try? Vault.save("subscription", "")
        sites = []
        danmaku = []
        configPage = ""
        configSites = []
        port = nil
        health = ""
        watchFailures = 0
        status = "尚未导入订阅"
    }
}

struct CatClass: Identifiable, Hashable, Codable {
    let id: String
    let name: String
}

struct CatMeta: Hashable {
    var actors: [String] = []
    var directors: [String] = []
    var synopsis: String = ""
    var year: String = ""
    var remark: String = ""
    var poster: URL? = nil
}

struct CatDetail {
    var lines: [Line]
    var meta: CatMeta
}

private struct ResolveChoice {
    var name: String
    var url: String
    var headers: [String: String]
    var priority: Int
}

struct CatAPI {
    let port: Int
    var danmaku: [CatDanmaku] = []
    var base: String { "http://127.0.0.1:\(port)" }
    private func post(_ site: Site, _ action: String, _ params: JSON) async throws -> JSON {
        guard site.api.hasPrefix("/"), let url = URL(string: base + site.api + "/" + action) else { throw Problem("无效站点") }
        let timeout: TimeInterval = action == "play" ? 40 : (action == "detail" ? 30 : 35)
        let body = try JSONSerialization.data(withJSONObject: params)
        var attempt = 0
        while true {
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = body
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let object = (try? JSONSerialization.jsonObject(with: data)) as? JSON
                guard (200...299).contains(code) else {
                    let detail = object?.text("message") ?? object?.text("msg") ?? object?.text("error") ?? ""
                    let clean = detail.replacingOccurrences(of: "失败，请稍后重试", with: "").trimmed
                    if !clean.isEmpty { throw Problem(clean) }
                    if code == 401 || code == 403 { throw Problem("网盘登录状态失效，请重新配置 Cookie。") }
                    throw Problem("站点返回 HTTP \(code)，请稍后重试或换源。")
                }
                guard let result = object else { throw Problem("站点没有返回有效数据") }
                return result
            } catch let error as URLError {
                // 空闲后 URLSession 可能复用了 Node 已关闭的长连接，POST 不会自动重试；这里立刻重发一次。
                if attempt == 0, [.networkConnectionLost, .cannotConnectToHost].contains(error.code) {
                    attempt += 1
                    try? await Task.sleep(for: .milliseconds(200))
                    continue
                }
                if error.code == .timedOut { throw Problem("猫源响应超时，请稍后重试或换一个站点。") }
                if [.networkConnectionLost, .cannotConnectToHost].contains(error.code) { throw Problem("猫源连接中断，请再点一次重试。") }
                throw error
            }
        }
    }
    private func hit(_ row: JSON, site: Site) -> Hit? {
        let title = row.text("vod_name"), key = row.text("vod_id")
        guard !title.isEmpty, !key.isEmpty else { return nil }
        let poster = URL.remote(row.text("vod_pic"))
        let remark = row.text("vod_remarks")
        let show = Series(title: title.baseTitle, year: row.text("vod_year"), season: title.seasonNumber ?? 1,
                          poster: poster, synopsis: row.text("vod_content").plainText, genre: row.text("vod_class"),
                          remark: remark.isEmpty ? nil : remark)
        return Hit(show: show, site: site, key: key)
    }
    func search(_ site: Site, _ name: String) async throws -> [Hit] {
        _ = try? await post(site, "init", [:])
        try Task.checkCancellation()
        let response = try await post(site, name.isEmpty ? "home" : "search", ["wd": name, "page": 1, "quick": false, "filter": false])
        return response.rows("list").compactMap { hit($0, site: site) }
    }
    func classes(_ site: Site) async throws -> [CatClass] {
        let response = try await post(site, "home", [:])
        return response.rows("class").compactMap { row in
            let id = row.text("type_id")
            let name = row.text("type_name")
            guard !id.isEmpty, !name.isEmpty, !name.contains("配置") else { return nil }
            return CatClass(id: id, name: name)
        }
    }
    func category(_ site: Site, classID: String, page: Int = 1) async throws -> [Hit] {
        _ = try? await post(site, "init", [:])
        try Task.checkCancellation()
        let response = try await post(site, "category", ["id": classID, "page": page, "filters": [:]])
        return response.rows("list").compactMap { hit($0, site: site) }
    }
    static func driveName(_ flag: String) -> String {
        let value = flag.lowercased()
        if value.contains("夸克") || value.contains("quark") { return "夸克" }
        if value.contains("百度") || value.contains("baidu") || value.contains("bdpan") { return "百度" }
        if value.contains("优视") || value.range(of: "(^|[^a-z])uc([^a-z]|$)|ucpan|ucdrive|uc_", options: .regularExpression) != nil { return "UC" }
        if value.contains("阿里") || value.contains("aliyun") || value.contains("alipan") { return "阿里" }
        if value.contains("115") { return "115" }
        if value.contains("123") { return "123" }
        if value.contains("天翼") || value.contains("cloud189") { return "天翼" }
        if value.contains("移动") || value.contains("139") { return "移动" }
        if value.contains("迅雷") || value.contains("xunlei") { return "迅雷" }
        if value.contains("pikpak") { return "PikPak" }
        if value.contains("直连") || value.contains("直連") || value.contains("直链") || value.trimmed.isEmpty { return "直连" }
        return "直连"
    }
    private static let netdiskDrives: Set<String> = ["夸克", "百度", "UC", "阿里", "115", "123", "天翼", "移动", "迅雷", "PikPak"]
    private static func groups(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return [] }
        return (0..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
    private static func makeInfo(label: String, url: String, flag: String, drive: String) -> LinkInfo {
        var info = LinkInfo(raw: label)
        let sizeGroups = groups("(\\d+(?:\\.\\d+)?)\\s*(TB|GB|MB|G|M)(?![A-Za-z])", in: label)
        if sizeGroups.count >= 3, let number = Double(sizeGroups[1]) {
            var unit = sizeGroups[2].uppercased()
            if unit == "G" { unit = "GB" }
            if unit == "M" { unit = "MB" }
            info.size = String(format: number >= 100 ? "%.0f %@" : "%.2f %@", number, unit)
        }
        if let mark = url.range(of: "***") {
            var encoded = String(url[mark.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "#?& "))
            encoded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let remainder = encoded.count % 4
            if remainder > 0 { encoded += String(repeating: "=", count: 4 - remainder) }
            if let data = Data(base64Encoded: encoded),
               let payload = try? JSONSerialization.jsonObject(with: data) as? JSON {
                if let pieces = payload["path"] as? [String], !pieces.isEmpty {
                    info.path = pieces.joined(separator: "/")
                }
                if let number = payload["size"] as? NSNumber {
                    let bytes = number.int64Value
                    info.bytes = bytes
                    if info.size == nil, bytes > 0 {
                        let gb = Double(bytes) / 1_073_741_824
                        info.size = gb >= 1 ? String(format: "%.2f GB", gb) : String(format: "%.0f MB", Double(bytes) / 1_048_576)
                    }
                }
            }
        }
        let haystack = [label, info.path ?? "", flag, url].joined(separator: " ").uppercased()
        var tags: [String] = []
        func add(_ tag: String, _ keys: [String]) {
            if keys.contains(where: { haystack.contains($0) }), !tags.contains(tag) { tags.append(tag) }
        }
        if haystack.contains("4K") || haystack.contains("2160") { tags.append("4K") }
        else if haystack.contains("1080") { tags.append("1080P") }
        else if haystack.contains("720") { tags.append("720P") }
        add("HDR", ["HDR"])
        add("杜比视界", ["杜比", "DOLBY VISION", "DOLBYVISION"])
        add("60帧", ["60帧", "60FPS", "60 FPS"])
        add("高码", ["高码", "高码率"])
        add("REMUX", ["REMUX"])
        add("10bit", ["10BIT"])
        add("H.265", ["HEVC", "H.265", "H265", "X265"])
        add("H.264", ["H.264", "H264", "X264", "AVC"])
        add("MKV", [".MKV"])
        add("MP4", [".MP4"])
        if info.quality == nil { info.quality = tags.first { ["4K", "1080P", "720P"].contains($0) } }
        info.tags = tags
        return info
    }
    func detailInfo(_ hit: Hit, season: Int) async throws -> CatDetail {
        let result = try await post(hit.site, "detail", ["id": hit.key])
        guard let row = result.rows("list").first else { return CatDetail(lines: [], meta: CatMeta()) }
        let actors = row.text("vod_actor").plainText.components(separatedBy: CharacterSet(charactersIn: ",，、/")).map { $0.trimmed }.filter { !$0.isEmpty }
        let directors = row.text("vod_director").plainText.components(separatedBy: CharacterSet(charactersIn: ",，、/")).map { $0.trimmed }.filter { !$0.isEmpty }
        var seenActors = Set<String>()
        var seenDirectors = Set<String>()
        let uniqueActors = actors.filter { seenActors.insert($0).inserted }
        let uniqueDirectors = directors.filter { seenDirectors.insert($0).inserted }
        let meta = CatMeta(actors: Array(uniqueActors.prefix(30)),
                           directors: Array(uniqueDirectors.prefix(8)),
                           synopsis: row.text("vod_content").plainText, year: row.text("vod_year"),
                           remark: row.text("vod_remarks"), poster: URL.remote(row.text("vod_pic")) ?? hit.show.poster)
        let flags = row.text("vod_play_from").components(separatedBy: "$$$")
        let groups = row.text("vod_play_url").components(separatedBy: "$$$")
        let lines = zip(flags, groups).compactMap { pair -> Line? in
            let flag = pair.0
            let entries = pair.1
            let flagName = flag.trimmed
            guard !flagName.isEmpty, !flagName.contains("配置") else { return nil }
            let drive = Self.driveName(flagName)
            var map: [Int: String] = [:], names: [Int: String] = [:], infos: [Int: LinkInfo] = [:]
            let files = entries.split(separator: "#")
            for entry in files {
                let parts = entry.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let label = String(parts[0]).trimmed
                let address = String(parts[1]).trimmed
                guard !address.isEmpty else { continue }
                if let explicit = label.seasonNumber, explicit != season { continue }
                guard let episode = label.episodeNumber ?? (files.count == 1 ? 1 : nil), episode > 0 else { continue }
                guard map[episode] == nil else { continue }
                map[episode] = address
                names[episode] = label
                infos[episode] = Self.makeInfo(label: label, url: address, flag: flagName, drive: drive)
            }
            if map.isEmpty, files.count > 1,
               !files.contains(where: { entry in
                   let parts = entry.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                   return parts.count == 2 && String(parts[0]).trimmed.seasonNumber != nil
               }) {
                var number = 0
                for entry in files {
                    let parts = entry.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2 else { continue }
                    let label = String(parts[0]).trimmed
                    let address = String(parts[1]).trimmed
                    guard !address.isEmpty else { continue }
                    number += 1
                    map[number] = address
                    names[number] = label
                    infos[number] = Self.makeInfo(label: label.isEmpty ? "第\(number)段" : label, url: address, flag: flagName, drive: drive)
                }
            }
            guard !map.isEmpty else { return nil }
            return Line(site: hit.site, flag: flagName, drive: drive, items: map, labels: names,
                        art: meta.poster ?? hit.show.poster, direct: drive == "直连" || !Self.netdiskDrives.contains(drive), infos: infos)
        }
        return CatDetail(lines: lines, meta: meta)
    }
    func detail(_ hit: Hit, season: Int) async throws -> [Line] {
        try await detailInfo(hit, season: season).lines
    }
    private static func looksPlayable(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.contains(".m3u8") || lower.contains(".mp4") || lower.contains(".mkv") || lower.contains(".flv") || lower.contains(".ts")
    }
    private static func headerMap(_ value: Any?) -> [String: String] {
        if let dict = value as? [String: Any] {
            var result: [String: String] = [:]
            for (key, raw) in dict {
                if let text = raw as? String { result[key] = text }
                else if let number = raw as? NSNumber { result[key] = number.stringValue }
            }
            return result
        }
        if let text = value as? String, let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return headerMap(obj)
        }
        return [:]
    }
    private static func pathQualityLabel(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("/trans/4k/") { return "4K" }
        if lower.contains("/trans/2k/") { return "2K" }
        if lower.contains("/trans/qhd/") { return "4K QHD" }
        if lower.contains("/trans/fhd/") { return "1080P FHD" }
        if lower.contains("/trans/hd/") { return "720P HD" }
        if lower.contains("/trans/sd/") { return "480P SD" }
        if lower.contains("/trans/ld/") { return "360P LD" }
        if lower.contains("/trans/super/") { return "超清" }
        if lower.contains("/trans/high/") { return "高清" }
        if lower.contains("/trans/low/") { return "标清" }
        if lower.contains("/trans/normal/") { return "普画" }
        if lower.contains("/trans/") { return "转码" }
        return nil
    }
    private static func qualityRank(_ label: String) -> Int {
        let upper = label.uppercased()
        if upper.contains("4K") || upper.contains("2160") || upper.contains("8K") || upper.contains("4320") || label.contains("原画") { return 0 }
        if upper.contains("2K") || upper.contains("1440") || upper.contains("蓝光") || upper.contains("超清") { return 1 }
        if upper.contains("1080") || upper.contains("高清") { return 2 }
        if upper.contains("720") || upper.contains("标清") { return 3 }
        return 4
    }
    /// AetherEngine 已支持 MKV / HEVC 10bit / 4K / 网盘直链与请求头透传，因此默认优先「原画」直链，
    /// 其次「代理」中转；用户也可在「播放设置 → 清晰度偏好」里切为代理优先。转码/HLS 只做兜底。
    private static func choiceScore(name: String, url raw: String, priority: Int) -> Int {
        let lower = raw.lowercased()
        let path = URL(string: raw)?.path.lowercased() ?? lower
        let label = name.lowercased()
        let hls = path.hasSuffix(".m3u8") || lower.contains(".m3u8")
        let mp4 = path.hasSuffix(".mp4") || path.hasSuffix(".m4v") || path.hasSuffix(".mov")
        let trans = lower.contains("/trans/")
        let unsupported = path.hasSuffix(".mkv") || path.hasSuffix(".flv") || path.hasSuffix(".ts")
        let isOriginal = name.contains("原画") || label.contains("original") || label.contains("raw") || label.contains("4k") || name.uppercased().contains("2160")
        let isProxy = name.contains("代理") || label.contains("proxy")
        let proxyFirst = (UserDefaults.standard.string(forKey: "qualityPreference") ?? "原画优先") == "代理优先"
        let base: Int
        if isProxy {
            base = proxyFirst ? -70 : -40
        } else if isOriginal {
            base = proxyFirst ? -55 : -70
        } else if hls {
            base = -20
        } else if trans {
            base = lower.contains("/trans/super/") || lower.contains("/trans/fhd/") ? -12 : -8
        } else if mp4 {
            base = -4
        } else if unsupported {
            base = -2
        } else {
            base = 0
        }
        return base - priority
    }

    func resolve(_ line: Line, _ number: Int) async throws -> Stream {
        guard let key = line.items[number] else { throw Problem("该线路缺少这集") }
        let info = line.infos[number]
        func directStream() -> Stream? {
            guard let url = URL.remote(key), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let label = info?.quality ?? line.quality
            return Stream(sources: [StreamSource(url: url, headers: line.headers, label: label)], quality: label, info: info)
        }
        if line.direct, let stream = directStream() { return stream }
        var choices: [ResolveChoice] = []
        var requestError: Error?
        var note = ""
        do {
            let response = try await post(line.site, "play", ["flag": line.flag, "id": key, "parser": ""])
            note = ["msg", "message"].map { response.text($0).trimmed }.first { !$0.isEmpty } ?? ""
            let parseFlag = (response["parse"] as? Int) ?? Int(response.text("parse")) ?? 0
            if parseFlag != 0 {
                throw Problem(note.isEmpty ? "这条线路返回的是网页解析地址，当前播放器需要视频流，请切换其他线路。" : note)
            }
            let topHeaders = Self.headerMap(response["header"] ?? response["headers"])
            let fallbackQuality = response.text("quality").isEmpty ? (info?.quality ?? line.quality) : response.text("quality")
            func append(_ rawURL: String, name: String, headers: [String: String] = [:], priority: Int = 0) {
                let value = rawURL.trimmed
                guard !value.isEmpty, value != "null" else { return }
                let derived = Self.pathQualityLabel(value) ?? (name.isEmpty ? fallbackQuality : name)
                choices.append(ResolveChoice(name: derived.isEmpty ? fallbackQuality : derived, url: value,
                                      headers: headers.isEmpty ? topHeaders : topHeaders.merging(headers) { _, new in new }, priority: priority))
            }
            func parseObjects(_ items: [Any]) {
                var pendingName = ""
                for raw in items {
                    if let text = raw as? String {
                        let value = text.trimmed
                        if value.lowercased().hasPrefix("http") || value.hasPrefix("/") {
                            append(value, name: pendingName.isEmpty ? fallbackQuality : pendingName)
                            pendingName = ""
                        } else if !value.isEmpty {
                            pendingName = value
                        }
                    } else if let item = raw as? JSON {
                        let address = item.text("url").isEmpty ? item.text("src") : item.text("url")
                        if !address.isEmpty {
                            let name = item.text("name").isEmpty ? (item.text("label").isEmpty ? (item.text("quality").isEmpty ? fallbackQuality : item.text("quality")) : item.text("label")) : item.text("name")
                            let headers = Self.headerMap(item["headers"] ?? item["header"])
                            let priority = (item["priority"] as? Int) ?? (item["priority"] as? NSNumber)?.intValue ?? 0
                            append(address, name: name, headers: headers, priority: priority)
                        }
                    }
                }
            }
            if let single = response["url"] as? String { append(single, name: fallbackQuality) }
            if let list = response["url"] as? [Any] { parseObjects(list) }
            if let list = response["urls"] as? [Any] { parseObjects(list) }
            if let map = response["urls"] as? [String: Any] {
                for (name, raw) in map {
                    if let address = raw as? String { append(address, name: name) }
                    else if let item = raw as? JSON, !item.text("url").isEmpty {
                        append(item.text("url"), name: item.text("name").isEmpty ? name : item.text("name"), headers: Self.headerMap(item["headers"] ?? item["header"]))
                    }
                }
            }
            if let data = response["data"] as? JSON {
                if let list = data["urls"] as? [Any] { parseObjects(list) }
                else if let list = data["url"] as? [Any] { parseObjects(list) }
                else if let single = data["url"] as? String { append(single, name: data.text("quality").isEmpty ? fallbackQuality : data.text("quality")) }
            }
            let ordered = choices.enumerated().sorted { lhs, rhs in
                let a = Self.choiceScore(name: lhs.element.name, url: lhs.element.url, priority: lhs.element.priority)
                let b = Self.choiceScore(name: rhs.element.name, url: rhs.element.url, priority: rhs.element.priority)
                if a != b { return a < b }
                return lhs.offset < rhs.offset
            }.map(\.element)
            var sources: [StreamSource] = []
            var seenURL = Set<String>()
            var labelCount: [String: Int] = [:]
            for choice in ordered {
                guard seenURL.insert(choice.url).inserted else { continue }
                let address = choice.url.hasPrefix("/") ? base + choice.url : choice.url
                guard let url = URL.remote(address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
                let rawLabel = choice.name.isEmpty ? (info?.quality ?? line.quality) : choice.name
                let label = rawLabel.isEmpty ? "默认线路" : rawLabel
                let count = (labelCount[label] ?? 0) + 1
                labelCount[label] = count
                let uniqueLabel = count > 1 ? "\(label) · \(count)" : label
                sources.append(StreamSource(url: url, headers: choice.headers, label: uniqueLabel))
            }
            if !sources.isEmpty {
                return Stream(sources: sources, quality: sources[0].label, info: info)
            }
            if !note.isEmpty { throw Problem(note) }
        } catch { requestError = error }
        if let requestError {
            let lower = requestError.localizedDescription.lowercased()
            let authKeys = ["登录", "cookie", "unauthorized", "401", "授权", "失效", "credential"]
            if authKeys.contains(where: { lower.contains($0) }) {
                let msg = requestError.localizedDescription
                if line.drive.contains("夸克") || line.flag.contains("夸克") {
                    throw Problem(msg + " 请到「我的 → 网盘管理」点「开启夸克免登录」，或重新登录夸克 Cookie。")
                }
                throw requestError
            }
        }
        if let stream = directStream() { return stream }
        if let requestError { throw requestError }
        throw Problem("站点未返回可播放地址，请检查网盘登录状态或切换线路。")
    }
}

struct Lookup {
    let api: CatAPI
    let sites: [Site]
    func run(_ query: String, update: @MainActor @escaping ([Hit]) -> Void) async {
        let usable = sites.filter { !$0.name.contains("配置") && !$0.api.contains("baseset") && !$0.name.contains("「设」") }
        guard !usable.isEmpty else { return }
        if query.trimmed.isEmpty {
            // 猫源首页由分类接口提供内容；普通搜索仍走 /search。
            return
        }
        await withTaskGroup(of: [Hit].self) { group in
            var iterator = usable.makeIterator()
            func enqueue(_ site: Site) {
                group.addTask { (try? await api.search(site, query)) ?? [] }
            }
            for _ in 0..<6 { if let site = iterator.next() { enqueue(site) } }
            for await batch in group {
                if Task.isCancelled { group.cancelAll(); break }
                if !batch.isEmpty { await update(batch) }
                if let next = iterator.next() { enqueue(next) }
            }
        }
    }
}
