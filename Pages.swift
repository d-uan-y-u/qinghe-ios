import SwiftUI
import UIKit
import WebKit

struct TitleBar: View {
    let name: String
    let back: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            RoundAction(symbol: "chevron.left", title: "返回", action: back)
            Text(name).font(.title2.bold())
            Spacer()
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }
}

extension LibraryView {
    var discover: some View {
        DiscoverView(library: library, cat: cat, push: push) { show, results in
            push(.detail(show, results, nil))
        }
    }
    var grouped: [[Hit]] {
        let visible = hits.filter { siteFilter.isEmpty || $0.site.id == siteFilter }
        let key: (Hit) -> String = { $0.show.displayName.canonical + "|" + $0.show.year }
        let groups = Dictionary(grouping: visible, by: key)
        var seen = Set<String>()
        return visible.compactMap { item in seen.insert(key(item)).inserted ? groups[key(item)] : nil }
    }
    var search: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("搜索").font(.largeTitle.bold())
                Spacer()
                if busy { ProgressView() }
                RoundAction(symbol: "link", title: "播放直链") { push(.link) }
            }.padding(.horizontal, 20)
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("输入片名", text: $query).submitLabel(.search).autocorrectionDisabled()
                if !query.isEmpty { Button { withAnimation { query = "" } } label: { Image(systemName: "xmark.circle.fill") } }
            }.padding(14).panel(18).padding(.horizontal, 20)
            if !enabled.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach([Site(name: "全部", api: "")] + enabled) { site in
                            Button(site.name) { withAnimation { siteFilter = site.api } }.padding(10).panel(15, selected: siteFilter == site.api)
                        }
                    }.padding(.horizontal, 20)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !searchResults.isEmpty { searchRail("影视资料", searchResults) }
                    if !busy && grouped.isEmpty && searchResults.isEmpty {
                        Text(query.trimmed.isEmpty ? "输入片名，同时搜索豆瓣、TMDB 与已启用的猫源站点。" : "没有匹配结果，请检查站点、豆瓣或 TMDB 配置。")
                            .foregroundStyle(.secondary).padding(.horizontal, 20)
                        Button("配置服务") { push(.settings) }.foregroundStyle(Color.rose).padding(.horizontal, 20)
                    }
                    ForEach(grouped, id: \.self) { group in
                        if let first = group.first {
                            Button { push(.detail(first.show, group, nil)) } label: {
                                HStack(spacing: 14) {
                                    Artwork(url: posterFor(first.show), fallback: first.show.poster).frame(width: 92, height: 125).clipShape(RoundedRectangle(cornerRadius: 14))
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(first.show.displayName).font(.headline)
                                        Ratings(show: first.show)
                                        Text(group.map { $0.site.name }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer()
                                }.multilineTextAlignment(.leading).padding(.horizontal, 20)
                            }.transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                }.padding(.bottom, 120)
            }.scrollDismissesKeyboard(.interactively)
        }.task(id: "\(query)|\(enabled.hashValue)|\(library.token.hashValue)") { await performSearch() }
    }
    @MainActor func performSearch() async {
        let name = query.trimmed
        withAnimation { hits = []; searchResults = []; busy = !name.isEmpty; siteFilter = "" }
        guard !name.isEmpty else { return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        async let remote: Void = findShows(name)
        if let api = cat.api {
            await Lookup(api: api, sites: enabled).run(name) { batch in
                guard !Task.isCancelled, query.trimmed == name else { return }
                withAnimation(.smooth) { hits.append(contentsOf: batch) }
            }
        }
        await remote
        if !Task.isCancelled { withAnimation { busy = false } }
    }
    @MainActor func findShows(_ name: String) async {
        var merged: [Series] = []
        if let result = try? await Metadata(token: library.token).list(name), !Task.isCancelled { merged.append(contentsOf: result) }
        if let result = try? await DoubanService.search(name), !Task.isCancelled { merged.append(contentsOf: result) }
        var seen = Set<String>()
        let unique = merged.filter { seen.insert($0.id).inserted }
        if !Task.isCancelled { withAnimation { searchResults = unique } }
    }
    func posterFor(_ show: Series) -> URL? {
        let key = show.title.baseTitle.canonical
        let matched = searchResults.first {
            $0.title.baseTitle.canonical == key && ($0.season == show.season || $0.displayName == show.displayName) && $0.poster != nil
        }
        return matched?.poster ?? show.poster
    }
    func searchRail(_ title: String, _ items: [Series]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).padding(.leading, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(items) { item in
                        Button { push(.detail(item, hits.filter { $0.show.id == item.id }, nil)) } label: { Poster(show: item) }
                    }
                }.padding(.horizontal, 20)
            }
        }
    }
    func row(_ icon: String, _ name: String, _ note: String = "", _ page: Page) -> some View {
        Button { push(page) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).foregroundStyle(Color.rose).frame(width: 24)
                Text(name)
                Spacer()
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
            }.frame(minHeight: 60).padding(.horizontal, 14).panel(18)
        }
    }
    var profile: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Image("brand").resizable().frame(width: 62, height: 62).clipShape(RoundedRectangle(cornerRadius: 18))
                    Text("Qinghe映").font(.title.bold())
                    Spacer()
                    RoundAction(symbol: "slider.horizontal.3", title: "设置") { push(.settings) }
                }.padding(20)
                VStack(spacing: 10) {
                    row("heart", "我的收藏", "\(library.data.saved.count) 部", .saved)
                    row("bookmark", "待看", "\(library.data.later.count) 部", .later)
                    row("clock", "观看历史", "\(library.data.recent.count) 部", .history)
                }.padding(.horizontal, 20)
                if !library.data.recent.isEmpty { recentRail }
                VStack(spacing: 10) {
                    row("link", "打开视频直链", "MP4 · HLS", .link)
                    row("rectangle.stack", "猫源订阅", "\(enabled.count) 个站点", .subscription)
                    row("cloud", "网盘管理", "夸克 · 百度 · UC · 阿里", .drives)
                    row("gearshape", "设置", "", .settings)
                }.padding(.horizontal, 20)
            }.padding(.bottom, 110)
        }
    }
    func collection(_ page: Page) -> some View {
        VStack {
            TitleBar(name: page == .history ? "观看历史" : page == .saved ? "我的收藏" : "待看", back: back)
            ScrollView {
                if page == .history {
                    if library.data.recent.isEmpty {
                        Text("尚无观看历史").foregroundStyle(.secondary).padding(20)
                    } else {
                        // 点进「全部」后的观看历史：一行三个剧集卡片。
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 12) {
                            ForEach(library.data.recent) { item in
                                Button { resume(item) } label: { RecentTile(watch: item) }.buttonStyle(Press())
                                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in deleteWatch = item })
                                    .id(item.id)
                            }
                        }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
                        Text("长按任意卡片可删除这一条观看记录").font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                        Button {
                            withAnimation {
                                library.data.recent = []
                                library.data.positions = [:]
                                library.persist()
                            }
                        } label: {
                            Text("清空历史")
                                .font(.footnote.bold())
                                .foregroundStyle(Color.ink.opacity(0.72))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(Color.fieldFill, in: Capsule())
                                .overlay(Capsule().stroke(Color.hairline, lineWidth: 1))
                        }.buttonStyle(Press()).padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 18)
                    }
                } else {
                    let list = page == .saved ? library.data.saved : library.data.later
                    if list.isEmpty { Text("尚未添加影片").foregroundStyle(.secondary).padding(20) }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 14) {
                        ForEach(list) { item in Button { open(item) } label: { FlexPoster(show: item) }.buttonStyle(Press()) }
                    }.padding(15)
                }
            }
        }
    }
    var settings: some View {
        VStack {
            TitleBar(name: "设置", back: back)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    row("list.bullet", "猫源订阅", "\(enabled.count) 个站点", .subscription)
                    row("cloud", "网盘管理", disk, .drives)
                    row("play.circle", "播放设置", "AetherEngine · 4K / MKV / 网盘线路", .playback)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("界面外观").font(.headline)
                            Spacer()
                            Text(AppAppearance(rawValue: appearance)?.title ?? "深色").font(.caption.bold()).foregroundStyle(Color.rose)
                        }
                        HStack(spacing: 8) {
                            ForEach(AppAppearance.allCases) { option in
                                let selected = appearance == option.rawValue
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) { appearance = option.rawValue }
                                } label: {
                                    VStack(spacing: 6) {
                                        Image(systemName: option.symbol).font(.system(size: 19, weight: .semibold))
                                        Text(option.title).font(.system(size: 12, weight: .semibold))
                                    }.foregroundStyle(selected ? Color.rose : Color.ink.opacity(0.66))
                                        .frame(maxWidth: .infinity).frame(height: 64)
                                        .panel(14, selected: selected)
                                }.buttonStyle(Press())
                            }
                        }
                        Text("白色＝暖白纸面的浅色界面，深色＝原来的暗夜界面；选「跟随系统」会随手机白天/夜间自动切换。全屏播放页固定深色，字幕和控件更清楚。")
                            .font(.caption2).foregroundStyle(.secondary).lineSpacing(2)
                    }.padding(16).panel().padding(.top, 4)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("主题色彩").font(.headline)
                            Spacer()
                            Text(themeName).font(.caption.bold()).foregroundStyle(Color.rose)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                            ForEach(ThemeStore.themes) { theme in
                                Button {
                                    themeName = theme.id
                                } label: {
                                    VStack(spacing: 7) {
                                        Circle()
                                            .fill(LinearGradient(colors: theme.swatch, startPoint: .topLeading, endPoint: .bottomTrailing))
                                            .frame(width: 38, height: 38)
                                            .overlay(Circle().stroke(Color.ink.opacity(theme.id == themeName ? 0.9 : 0.18), lineWidth: theme.id == themeName ? 2.5 : 1))
                                            .overlay(alignment: .bottomTrailing) {
                                                if theme.id == themeName {
                                                    Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .bold))
                                                        .foregroundStyle(.white, Color.rose)
                                                }
                                            }
                                        Text(theme.id).font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(theme.id == themeName ? Color.ink : .secondary)
                                    }.frame(maxWidth: .infinity).padding(.vertical, 10)
                                    .panel(14, selected: theme.id == themeName)
                                }.buttonStyle(Press())
                            }
                        }
                        Text("切换后全 App 强调色、按钮、选中态和背景主色会一起更换。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.padding(16).panel().padding(.top, 4)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("界面与动效").font(.headline)
                            Spacer()
                            Text("可自由开关").font(.caption.bold()).foregroundStyle(Color.rose)
                        }
                        VStack(spacing: 12) {
                            Toggle("页面切换与弹入动画", isOn: $animPage)
                            Toggle("首页轮播海报 → 详情页共享转场", isOn: $animHero)
                            Toggle("详情页头图滚动视差与顶栏渐变", isOn: $animDetailParallax)
                            Toggle("首页卡片渐入上浮", isOn: $animListReveal)
                            Toggle("全屏控件与面板动效", isOn: $animPlayer)
                            Toggle("控制栏出现时字幕上移避让", isOn: $playerSubtitleAvoid)
                            Toggle("触感反馈（点按轻震）", isOn: $hapticsEnabled)
                            Toggle("白色模式柔和卡片阴影", isOn: $softCardShadow)
                            Toggle("首页轮播显示页码圆点", isOn: $heroDots)
                        }.tint(Color.rose)
                        Text("关闭后对应动画/效果立即停用，不影响播放与功能；字幕、弹幕样式在播放器内单独设置。")
                            .font(.caption2).foregroundStyle(.secondary).lineSpacing(2)
                    }.padding(16).panel().padding(.top, 4)
                    row("globe", "TMDB 官网信息", library.token.isEmpty ? "配置 TMDB" : "官方 API · 简体中文", .tmdb)
                    Text("首页顶部轮播与「最新国产剧 / 最新电影 / 豆瓣高分 / 冷门佳片」多分区会一起展示；点「更多」可按年份/地区/分类筛选，分类入口在主页左上角品牌处。").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                    Text("播放与续播").font(.headline).padding(.top, 14)
                    VStack(spacing: 17) {
                        Toggle("自动连播（保持当前线路，不自动换源/换清晰度）", isOn: $autoplay)
                        Toggle("保存观看进度", isOn: $history)
                    }.padding(18).panel()
                    Text("播放失败时不会自动改线路或清晰度，请在播放器里手动切换。")
                        .font(.caption2).foregroundStyle(.secondary)
                    row("link", "打开视频直链", "", .link)
                    Text("Qinghe映 1.1.0 (19) · 影视资料来自 TMDB 官网、豆瓣及所选站点。This product uses the TMDB API but is not endorsed or certified by TMDB.")
                        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 14)
                }.padding(.horizontal, 20)
            }
        }
    }
    var setup: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image("brand").resizable().frame(width: 98, height: 98).clipShape(RoundedRectangle(cornerRadius: 25)).padding(.top, 44)
                Text("欢迎使用 Qinghe映").font(.title.bold())
                row("list.bullet", "导入猫源", cat.busy ? "正在加载" : "\(cat.sites.count) 个站点", .subscription)
                row("globe", "配置 TMDB 官网 API", library.token.isEmpty ? "待配置" : "已设置", .tmdb)
                row("cloud", "网盘管理", disk, .drives)
                Button { UserDefaults.standard.set(true, forKey: "started"); back() } label: { Text("进入首页").frame(maxWidth: .infinity).primaryStyle() }
                Button("直接打开视频链接") { push(.link) }
            }.padding(20)
        }
    }
    var quarkStatusLine: String {
        let login = quarkAccounts > 0 ? "已检测到 \(quarkAccounts) 个夸克登录账号" : (quarkChecked ? "未检测到夸克 Cookie 登录" : "正在检测夸克登录状态…")
        let mode = quarkNoLogin ? "当前：免登录原画（App 已内置 HEVC 兼容补丁）" : "当前：Cookie 登录 + 转码（Cookie 失效会播不了）"
        return "\(login) · \(mode)"
    }
    @MainActor func refreshQuark() async {
        guard !quarkBusy else { return }
        guard let port = cat.port, let base = URL(string: "http://127.0.0.1:\(port)") else {
            quarkNote = "猫源尚未启动，请先在猫源订阅页完成导入。"
            return
        }
        quarkBusy = true
        defer { quarkBusy = false }
        do {
            var request = URLRequest(url: URL(string: base.absoluteString + "/website/pans/list")!)
            request.timeoutInterval = 8
            request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("1", forHTTPHeaderField: "X-CatPaw-Panel")
            let (data, _) = try await URLSession.shared.data(for: request)
            if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let list = object["data"] as? [[String: Any]],
               let quark = list.first(where: { ($0["key"] as? String) == "quark" }) {
                if let flag = quark["noLoginMode"] as? Bool { quarkNoLogin = flag }
                else if let flag = quark["noLoginMode"] as? Int { quarkNoLogin = flag != 0 }
                quarkChecked = true
            }
            var second = URLRequest(url: URL(string: base.absoluteString + "/website/quark/acceleration")!)
            second.timeoutInterval = 8
            second.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            second.setValue("1", forHTTPHeaderField: "X-CatPaw-Panel")
            let (data2, _) = try await URLSession.shared.data(for: second)
            if let object = (try? JSONSerialization.jsonObject(with: data2)) as? [String: Any],
               let payload = object["data"] as? [String: Any] {
                quarkAccounts = (payload["accounts"] as? [Any])?.count ?? 0
                quarkChecked = true
            }
        } catch {
            quarkNote = "检测夸克状态失败：\(error.localizedDescription)"
        }
    }
    @MainActor func autoFixQuark() async {
        guard cat.port != nil else { return }
        if !quarkChecked { await refreshQuark() }
        // 没登录任何夸克账号时，免登录是唯一能播的路径；自动切过去，省得用户手动找开关。
        if quarkChecked && quarkAccounts == 0 && !quarkNoLogin && !quarkBusy {
            await switchQuark(noLogin: true)
        }
    }
    @MainActor func switchQuark(noLogin: Bool) async {
        guard !quarkBusy else { return }
        guard let port = cat.port, let base = URL(string: "http://127.0.0.1:\(port)") else {
            quarkNote = "猫源尚未启动，请先在猫源订阅页完成导入。"
            return
        }
        quarkBusy = true
        defer { quarkBusy = false }
        do {
            var get = URLRequest(url: URL(string: base.absoluteString + "/website/pans/list")!)
            get.timeoutInterval = 8
            get.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            get.setValue("1", forHTTPHeaderField: "X-CatPaw-Panel")
            let (data, _) = try await URLSession.shared.data(for: get)
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let list = object["data"] as? [[String: Any]] else { throw Problem("没有读到猫源网盘配置，请确认猫源已启动。") }
            var next: [[String: Any]] = []
            var found = false
            for item in list {
                var copy = item
                copy.removeValue(forKey: "pic")
                if (copy["key"] as? String) == "quark" {
                    found = true
                    copy["noLoginMode"] = noLogin
                    copy["noSaveMode"] = false
                }
                next.append(copy)
            }
            guard found else { throw Problem("猫源配置里没有夸克网盘，请重新导入含夸克支持的猫源订阅。") }
            var request = URLRequest(url: URL(string: base.absoluteString + "/website/pans/list")!)
            request.httpMethod = "PUT"
            request.timeoutInterval = 12
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("1", forHTTPHeaderField: "X-CatPaw-Panel")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["list": next])
            let (responseData, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else {
                let text = String(decoding: responseData, as: UTF8.self)
                throw Problem("保存夸克配置失败（HTTP \(code)）：\(text.prefix(80))")
            }
            quarkNoLogin = noLogin
            quarkChecked = true
            if noLogin {
                quarkNote = "已开启夸克免登录：夸克原画 4K 也能播放，返回播放页重试夸克线路即可。"
            } else {
                quarkNote = "已切换为夸克 Cookie 登录 + 转码：若仍提示登录失效，请在下方配置页重新扫码登录或粘贴 Cookie。"
            }
            driveReload += 1
            driveLoaded = false
            driveError = ""
        } catch {
            quarkNote = error.localizedDescription
        }
    }
    var quarkFixCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").foregroundStyle(Color.orange)
                Text("夸克网盘播不了？在这里一键修复").font(.footnote.bold())
                Spacer(minLength: 4)
                if quarkBusy { ProgressView().controlSize(.small) }
            }
            Text(quarkStatusLine).font(.caption2).foregroundStyle(Color.ink.opacity(0.64)).lineLimit(2)
            HStack(spacing: 8) {
                Button { Task { await switchQuark(noLogin: true) } } label: {
                    Text(quarkNoLogin ? "免登录已开启 · 重新应用" : "一键开启夸克免登录")
                        .font(.caption.bold()).foregroundStyle(quarkNoLogin ? Color.ink : .white)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(quarkNoLogin ? Color.ink.opacity(0.10) : Color.rose, in: Capsule())
                }.buttonStyle(Press()).disabled(quarkBusy)
                Button { Task { await refreshQuark() } } label: {
                    Text("检测状态").font(.caption.bold()).padding(.horizontal, 10).frame(height: 32).panel(16)
                }.buttonStyle(Press()).disabled(quarkBusy)
                Button { Task { await switchQuark(noLogin: false) } } label: {
                    Text("用登录转码").font(.caption.bold()).padding(.horizontal, 10).frame(height: 32).panel(16)
                }.buttonStyle(Press()).disabled(quarkBusy)
            }
            if !quarkNote.isEmpty {
                Text(quarkNote).font(.caption2).foregroundStyle(Color.orange).lineLimit(3)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).panel(16)
    }
    var drivePage: some View {
        VStack(spacing: 0) {
            TitleBar(name: "网盘管理", back: back)
            if nativeDriveOK == true, let port = cat.port {
                VStack(alignment: .leading, spacing: 8) {
                    configCenterCard
                    Picker("首选网盘", selection: $disk) {
                        ForEach(["智能", "夸克", "百度", "UC", "阿里"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                }.padding(.horizontal, 16).padding(.bottom, 6)
                PanAccountSheet(port: port, embedded: true) {
                    Task { await refreshQuark() }
                    driveReload += 1
                }
                .id("\(port)-\(driveReload)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        configCenterCard
                        VStack(alignment: .leading, spacing: 8) {
                            Text("首选网盘（选好后详情页与播放器优先选它的线路）").font(.caption).foregroundStyle(.secondary)
                            Picker("首选网盘", selection: $disk) {
                                ForEach(["智能", "夸克", "百度", "UC", "阿里"], id: \.self) { Text($0) }
                            }.pickerStyle(.segmented)
                        }
                        if cat.port != nil {
                            if nativeDriveOK == false {
                                nativeUnavailableCard
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在检测当前猫源的网盘登录方式…").font(.footnote).foregroundStyle(.secondary)
                                }.padding(.vertical, 8)
                            }
                        } else {
                            Text("猫源尚未启动，请先导入并启动猫源订阅，再登录网盘。").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
                            Button("管理猫源") { push(.subscription) }.foregroundStyle(Color.rose)
                        }
                    }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 24)
                }
            }
            HStack(spacing: 10) {
                Text("登录完成后返回播放页，点重试或换源即可播放网盘线路。")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("登录完成，返回") { back() }.font(.footnote.bold()).foregroundStyle(Color.rose)
            }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
        }
        .task(id: "\(cat.port ?? 0)|\(cat.configPage)") {
            await MainActor.run { driveReload += 1 }
            await refreshQuark()
            await probeNativeDriveAPI()
        }
        .sheet(isPresented: $showCatConfig) {
            if let url = cat.configCenterURL {
                ConfigCenterSheet(title: "猫源配置中心", url: url) {
                    configProbeNote = "已从配置中心网页返回：网页里保存的登录信息会立刻用于解析网盘线路，回播放页重试即可。"
                    cat.syncCurrentToCache()
                    Task { await refreshQuark(); await probeNativeDriveAPI() }
                    driveReload += 1
                }
            }
        }
    }
    private var configCenterCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape.2.fill").foregroundStyle(Color.rose)
                Text("猫源配置中心（网页）").font(.footnote.bold())
                Spacer(minLength: 4)
                if configProbeBusy { ProgressView().controlSize(.small) }
                Text(cat.configPage.isEmpty ? "未检测到" : cat.configPage)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.ink.opacity(0.6)).lineLimit(1)
            }
            Text("扫码登录或填写网盘 Token / Cookie 都在猫源自带的配置中心网页里完成：猫源会自己识别、保存，并直接用于解析网盘线路（上下游同一套凭据），保存后回播放页重试就能播。")
                .font(.caption2).foregroundStyle(Color.ink.opacity(0.66)).lineSpacing(2)
            Button { Task { await openConfigCenter() } } label: {
                HStack(spacing: 7) {
                    Image(systemName: "safari.fill").font(.system(size: 14, weight: .bold))
                    Text(cat.configPage.isEmpty ? "检测并打开配置中心" : "打开猫源配置中心").font(.system(size: 15, weight: .bold))
                }
                .frame(maxWidth: .infinity).frame(height: 46)
                .background(LinearGradient(colors: [.rose, .rose.opacity(0.72)], startPoint: .leading, endPoint: .trailing), in: Capsule())
            }.buttonStyle(Press()).disabled(configProbeBusy || cat.port == nil).opacity(cat.port == nil ? 0.5 : 1)
            if !configProbeNote.isEmpty {
                Text(configProbeNote).font(.caption2).foregroundStyle(.orange).lineSpacing(2)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).panel(16)
    }
    private var nativeUnavailableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill").foregroundStyle(Color.orange)
                Text("当前猫源用配置中心网页登录网盘").font(.footnote.bold())
            }
            Text("这个猫源没有旧版的原生网盘接口（/website/…/qrcode、/cookie 会返回 404），所以不再显示会报错的扫码框。点上面「打开猫源配置中心」，在网页里扫码或粘贴 Token / Cookie，保存后猫源直接把它用于播放。")
                .font(.caption2).foregroundStyle(Color.ink.opacity(0.64)).lineSpacing(2)
            Button("打开配置中心网页") { Task { await openConfigCenter() } }
                .font(.footnote.bold()).foregroundStyle(Color.rose)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).panel(16)
    }
    @MainActor func openConfigCenter() async {
        guard cat.port != nil else { configProbeNote = "猫源尚未启动，请先在猫源订阅页导入并启动。"; return }
        guard !configProbeBusy else { return }
        configProbeBusy = true
        defer { configProbeBusy = false }
        configProbeNote = ""
        if cat.configPage.isEmpty { _ = await cat.detectConfigPage() }
        guard !cat.configPage.isEmpty else {
            configProbeNote = "没有探测到配置中心网页（试过 /website、/config、/settings 等路由）。如果这个猫源没有网页配置中心，请在猫源订阅页重新导入或换源。"
            return
        }
        showCatConfig = true
    }
    @MainActor func probeNativeDriveAPI() async {
        guard let port = cat.port, let url = URL(string: "http://127.0.0.1:\(port)/website/quark/cookie") else {
            nativeDriveOK = nil
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-CatPaw-Panel")
        if let (_, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse {
            nativeDriveOK = (200...299).contains(http.statusCode)
        } else {
            nativeDriveOK = false
        }
    }
}

struct SourcePanel: UIViewRepresentable {
    let url: URL
    var reloadToken: Int = 0
    var onState: (String?, Bool) -> Void = { _, _ in }
    func makeCoordinator() -> Coordinator { Coordinator(url: url, token: reloadToken, onState: onState) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.customUserAgent = HTTP.userAgent
        web.scrollView.keyboardDismissMode = .interactive
        web.backgroundColor = .clear
        web.isOpaque = false
        context.coordinator.web = web
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        web.load(request)
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onState = onState
        if context.coordinator.url != url || context.coordinator.token != reloadToken {
            context.coordinator.url = url
            context.coordinator.token = reloadToken
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
            uiView.load(request)
        }
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var web: WKWebView?
        var url: URL
        var token: Int
        var onState: (String?, Bool) -> Void
        init(url: URL, token: Int, onState: @escaping (String?, Bool) -> Void) {
            self.url = url
            self.token = token
            self.onState = onState
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { onState(nil, false) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onState(nil, true) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { report(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { report(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
        private func report(_ error: Error) {
            let message = (error as NSError).localizedDescription
            onState(message.isEmpty ? "配置页加载失败，请点重新加载。" : message, false)
        }
    }
}

/// 猫源自带「配置中心」网页：内嵌 WKWebView 直接打开猫源本机服务上的页面（默认 /website），
/// 扫码登录 / 粘贴 Token 都由猫源网页自己保存并立刻用于解析，点「完成」返回网盘管理。
struct ConfigCenterSheet: View {
    let title: String
    let url: URL
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reloadToken = 0
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).font(.headline)
                Spacer()
                Button { reloadToken += 1 } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 15, weight: .bold))
                        .frame(width: 36, height: 36).panel(18)
                }.buttonStyle(Press()).accessibilityLabel("刷新配置中心")
                Button("完成") { onDone(); dismiss() }
                    .font(.footnote.bold()).foregroundStyle(Color.rose)
                    .padding(.horizontal, 14).frame(height: 36).panel(12).buttonStyle(Press())
            }.padding(.horizontal, 16).padding(.vertical, 10)
            if let message {
                Text(message).font(.caption).foregroundStyle(Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 6)
            }
            SourcePanel(url: url, reloadToken: reloadToken) { msg, _ in message = msg }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.canvasDeep)
        }
        .background(LinearGradient(colors: [.wine, Color.canvasDeep], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }
}

struct SubscriptionPage: View {
    @ObservedObject var cat: Subscription
    @ObservedObject var library: Shelf
    let back: () -> Void
    @State private var address = ""
    @State private var renameTarget: CatSource?
    @State private var renameText = ""
    @State private var deleteTarget: CatSource?
    var body: some View {
        VStack {
            TitleBar(name: "猫源订阅", back: back)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    SecureField("https://…/index.js.md5", text: $address).textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding().panel()
                    Button {
                        let input = address
                        Task { await cat.install(input) }
                    } label: { Text(cat.busy ? "处理中…" : "添加猫源 / 更新缓存").frame(maxWidth: .infinity).primaryStyle() }.disabled(cat.busy || address.trimmed.isEmpty)
                    Text(cat.status).font(.footnote).foregroundStyle(.secondary).contentTransition(.opacity)
                    if !cat.health.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(cat.health).font(.footnote).foregroundStyle(Color.orange)
                        }
                    }
                    if cat.sources.isEmpty {
                        Text("还没有添加猫源。可以连续添加多个订阅地址，每个猫源都会在本地单独缓存脚本、配置和版本信息，可随时切换。")
                            .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
                    } else {
                        Text("已添加的猫源 · \(cat.sources.count) 个").font(.headline).padding(.top, 4)
                        Text("每个猫源有独立的本地缓存（脚本 + 配置 + MD5 + 站点数 + 更新时间）；点「切换」使用对应缓存启动，不用重新下载；点「更新缓存」重新拉取该源最新版本。")
                            .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
                        ForEach(cat.sources) { source in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(source.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                                            if source.active {
                                                Text("当前使用").font(.caption2.bold()).foregroundStyle(Color.rose)
                                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                                    .background(Color.rose.opacity(0.16), in: Capsule())
                                            } else if !source.cached {
                                                Text("未缓存").font(.caption2.bold()).foregroundStyle(.orange)
                                            }
                                        }
                                        Text(source.address).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer(minLength: 4)
                                    HStack(spacing: 6) {
                                        Button { renameTarget = source; renameText = source.name } label: {
                                            Text("改名").font(.caption.bold()).foregroundStyle(Color.ink.opacity(0.78))
                                                .padding(.horizontal, 10).frame(height: 28).panel(10)
                                        }.buttonStyle(Press()).disabled(cat.busy)
                                        Button { deleteTarget = source } label: {
                                            Image(systemName: "trash").font(.caption.bold()).foregroundStyle(Color.ink.opacity(0.78))
                                                .frame(width: 30, height: 28).panel(10)
                                        }.buttonStyle(Press()).disabled(cat.busy)
                                    }
                                }
                                HStack(spacing: 8) {
                                    Label("\(source.siteCount) 个站点", systemImage: "square.stack.3d.up")
                                    Label(catSizeText(source.size), systemImage: "internaldrive")
                                    Label(source.md5.isEmpty ? "MD5 —" : "MD5 \(source.md5.prefix(8))…", systemImage: "checkmark.seal")
                                    Label(catDateText(source.updatedAt), systemImage: "clock")
                                }.font(.caption2).foregroundStyle(Color.ink.opacity(0.6)).lineLimit(1)
                                HStack(spacing: 8) {
                                    if source.active {
                                        Button { Task { await cat.install(source.address) } } label: {
                                            Text("更新缓存").font(.caption.bold()).padding(.horizontal, 12).frame(height: 32).panel(11, selected: false)
                                        }.buttonStyle(Press()).disabled(cat.busy)
                                    } else {
                                        Button { Task { await cat.activate(source) } } label: {
                                            Text("切换并启用").font(.caption.bold()).padding(.horizontal, 12).frame(height: 32).panel(11, selected: true)
                                        }.buttonStyle(Press()).disabled(cat.busy)
                                        Button { Task { await cat.install(source.address) } } label: {
                                            Text("更新缓存").font(.caption.bold()).padding(.horizontal, 12).frame(height: 32).panel(11)
                                        }.buttonStyle(Press()).disabled(cat.busy)
                                    }
                                }
                            }.padding(12).panel(16)
                        }
                    }
                    Text("已启动的猫源支持后台热更新：导入新订阅后会自动切换端口与站点，不需要重启 App；脚本异常也不会再让猫源直接掉线。")
                        .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
                    Text("订阅脚本与配套配置会在本机运行，请使用可信的订阅地址。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(cat.sites) { site in
                        Toggle(site.name, isOn: Binding(get: { !library.data.disabled.contains(site.id) }, set: { on in
                            if on { library.data.disabled.remove(site.id) } else { library.data.disabled.insert(site.id) }
                            library.persist()
                        })).padding().panel()
                    }
                }.padding(20).animation(.smooth, value: cat.status)
            }
        }.onAppear { address = Vault.read("subscription") }
        .alert("修改猫源名称", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("猫源名称", text: $renameText)
            Button("保存") {
                if let target = renameTarget { cat.rename(target, to: renameText) }
                renameTarget = nil
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        } message: { Text("留空会恢复默认的域名名称，最多 24 个字。") }
        .confirmationDialog(
            deleteTarget?.active == true ? "删除正在使用的猫源？" : "删除猫源？",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { source in
            Button("删除猫源", role: .destructive) {
                cat.remove(source)
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: { source in
            Text(source.active
                 ? "「\(source.name)」正在使用。删除后会尝试切换到其他已缓存猫源；如果没有其他猫源，将停用并清空猫源状态。"
                 : "将删除「\(source.name)」的本地缓存和记录。")
        }
    }
    private func catSizeText(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 KB" }
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", Double(bytes) / 1024.0 / 1024.0) }
        return String(format: "%.0f KB", Double(bytes) / 1024.0)
    }
    private func catDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

struct TokenPage: View {
    @ObservedObject var library: Shelf
    let back: () -> Void
    @State private var input = ""
    @State private var status = ""
    @State private var busy = false
    @State private var unverified: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TitleBar(name: "TMDB 官网 API", back: back)
            VStack(alignment: .leading, spacing: 14) {
                Text("填写 TMDB 官网申请的 API Read Access Token（或 v3 API Key）。保存后分类、搜索、详情与演员资料会直接请求官方 API（api.themoviedb.org / image.tmdb.org），连接失败时自动切换备用镜像。")
                    .font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
                SecureField("API Key 或 API Read Access Token", text: $input).textInputAutocapitalization(.never).autocorrectionDisabled().padding().panel()
                    .disabled(busy)
                    .onChange(of: input) { _, _ in unverified = nil; status = "" }
                Button {
                    let key = Metadata.normalizedToken(input)
                    unverified = nil
                    status = ""
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            if !key.isEmpty { try await Metadata(token: key).validate() }
                            save(key)
                        } catch {
                            if !key.isEmpty { unverified = key }
                            status = Metadata.describe(error)
                        }
                    }
                } label: { Text(busy ? "校验中…" : input.isEmpty ? "清除配置" : "校验并保存").frame(maxWidth: .infinity).primaryStyle() }.disabled(busy)
                Text(status).font(.footnote).foregroundStyle(.secondary)
                if let unverified, !unverified.isEmpty {
                    Button("暂存凭据，稍后校验") { save(unverified) }.font(.footnote.bold()).foregroundStyle(Color.rose)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Link(destination: URL(string: "https://www.themoviedb.org/")!) {
                        Label("打开 TMDB 官网", systemImage: "safari").font(.footnote.bold()).foregroundStyle(Color.rose)
                    }
                    Link(destination: URL(string: "https://www.themoviedb.org/settings/api")!) {
                        Label("申请 TMDB API 凭据", systemImage: "key.fill").font(.footnote.bold()).foregroundStyle(Color.rose)
                    }
                }.padding(.top, 4)
            }.padding(.horizontal, 20).animation(.smooth, value: busy)
            Spacer()
        }.onAppear { input = library.token }
    }
    private func save(_ key: String) {
        do {
            try Vault.save("tmdb", key)
            library.token = key
            back()
        } catch { status = error.localizedDescription }
    }
}

struct LinkPage: View {
    @ObservedObject var library: Shelf
    let back: () -> Void
    @State private var address = ""
    @State private var name = ""
    @State private var tmdb = ""
    @State private var season = 1
    @State private var number = 1
    @State private var busy = false
    @State private var error = ""
    var body: some View {
        VStack {
            TitleBar(name: "打开视频直链", back: back)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TextField("HTTPS 视频地址 · MP4 / HLS", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding().panel()
                    TextField("剧名（可选）", text: $name).padding().panel()
                    TextField("TMDB 剧集 ID（可选）", text: $tmdb).keyboardType(.numberPad).padding().panel()
                    Stepper("第 \(season) 季", value: $season, in: 0...999)
                    Stepper("第 \(number) 集", value: $number, in: 1...9999)
                    Button { Task { await start() } } label: {
                        Text(busy ? "正在读取…" : "播放").frame(maxWidth: .infinity).primaryStyle()
                    }.disabled(busy)
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }.padding(20).animation(.smooth, value: busy)
            }
        }
    }
    @MainActor func start() async {
        guard let url = URL(string: address.trimmed), url.scheme == "https", url.host != nil else { error = "请输入有效的 HTTPS 视频地址。"; return }
        busy = true
        defer { busy = false }
        var show = Series(title: name.trimmed.isEmpty ? url.deletingPathExtension().lastPathComponent : name.trimmed, season: season, tmdb: Int(tmdb))
        if !library.token.isEmpty && (!name.isEmpty || show.tmdb != nil) {
            show = (try? await Metadata(token: library.token).enrich(show)) ?? show
        }
        let key = "direct:\(UUID().uuidString)"
        let line = Line(site: Site(name: "直连", api: key), flag: "直连", drive: "直连", items: [number: url.absoluteString], art: show.poster, direct: true)
        do { try Vault.save(line.id, url.absoluteString) } catch { self.error = error.localizedDescription; return }
        library.begin(PlaybackSession(show: show, lines: [line], start: number, preferred: line.id))
    }
}

struct DiscoverView: View {
    @ObservedObject var library: Shelf
    @ObservedObject var cat: Subscription
    let push: (Page) -> Void
    let openShow: (Series, [Hit]) -> Void
    @AppStorage("discoverProvider") var provider = "豆瓣"
    @AppStorage("gridPerRow") var gridPerRow = 4
    @AppStorage("gridCardSize") var cardSize = "中"
    @State private var doubanKind = "tv"
    @State private var doubanTag = "热门"
    @State private var doubanYear = "全部"
    @State private var doubanRegion = "全部"
    @State private var doubanSort = "recommend"
    @State private var tmdbCategory = "tmdb-hot"
    @State private var catSiteID = ""
    @State private var catClassID = ""
    @State private var catClasses: [CatClass] = []
    @State private var classesSite = ""
    @State private var items: [Series] = []
    @State private var hits: [Hit] = []
    @State private var status = ""
    @State private var busy = false
    @State private var page = 1
    @State private var canLoadMore = true
    @State private var loadingMore = false
    @State private var moreError = ""
    @State private var refreshToken = UUID()
    @State private var catReload = UUID()
    let providers = ["豆瓣", "TMDB", "猫源"]

    var enabled: [Site] { cat.sites.filter { !library.data.disabled.contains($0.id) } }
    var usableSites: [Site] { enabled.filter { !$0.name.contains("配置") && !$0.api.contains("baseset") && !$0.name.contains("「设」") } }
    var taskKey: String {
        "\(provider)|\(doubanKind)|\(doubanTag)|\(doubanYear)|\(doubanRegion)|\(doubanSort)|\(tmdbCategory)|\(catReload.uuidString)|\(refreshToken.uuidString)|\(cat.port ?? 0)|\(library.token.hashValue)|\(library.data.disabled.hashValue)"
    }
    var currentSiteName: String { usableSites.first { $0.id == catSiteID }?.name ?? usableSites.first?.name ?? "" }
    var currentClassName: String { catClasses.first { $0.id == catClassID }?.name ?? catClasses.first?.name ?? "" }
    var doubanEffectiveTag: String {
        if doubanYear != "全部" { return doubanYear }
        if doubanRegion != "全部" { return doubanRegion }
        return doubanTag
    }
    var doubanSelectedCategoryID: String {
        if doubanYear != "全部" || doubanRegion != "全部" { return "" }
        return DoubanService.categories(for: doubanKind).first { $0.path == doubanTag }?.id ?? ""
    }
    var doubanFilterSummary: String {
        var pieces = ["豆瓣", doubanKind == "movie" ? "电影" : "剧集"]
        if doubanYear != "全部" { pieces.append(doubanYear) }
        else if doubanRegion != "全部" { pieces.append(doubanRegion) }
        else { pieces.append(doubanTag) }
        if doubanSort != "recommend" { pieces.append(DoubanService.sortTitle(doubanSort)) }
        return pieces.joined(separator: " · ")
    }
    var columns: [GridItem] {
        let count = max(3, min(4, gridPerRow))
        return Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: count)
    }
    var gridSpacing: CGFloat {
        cardSize == "大" ? 18 : (cardSize == "小" ? 10 : 14)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("发现").font(.largeTitle.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                RoundAction(symbol: "arrow.clockwise", title: "刷新") { refreshToken = UUID() }
            }.padding(.horizontal, 20).padding(.top, 6)
            Picker("推荐来源", selection: $provider) { ForEach(providers, id: \.self) { Text($0) } }
                .pickerStyle(.segmented).padding(.horizontal, 20).padding(.top, 8)
            categoryBar.padding(.top, 8)
            GridLayoutControls().padding(.top, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !status.isEmpty { statusBox }
                    if items.isEmpty && !busy && status.isEmpty {
                        Text("该分类暂无内容，请切换其它分类、年份或来源。").font(.subheadline).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.top, 18)
                    }
                    LazyVGrid(columns: columns, spacing: gridSpacing) {
                        ForEach(items) { item in
                            Button { openItem(item) } label: { FlexPoster(show: item, cardSize: cardSize) }.buttonStyle(Press())
                        }
                    }.padding(.horizontal, 20).padding(.top, 6)
                    if !items.isEmpty {
                        VStack(spacing: 8) {
                            if !moreError.isEmpty { Text(moreError).font(.caption).foregroundStyle(.secondary) }
                            if canLoadMore {
                                Button { Task { await loadMore() } } label: {
                                    HStack(spacing: 8) {
                                        if loadingMore { ProgressView().controlSize(.small) }
                                        Text(loadingMore ? "加载中…" : "加载更多")
                                    }.frame(maxWidth: .infinity).frame(height: 44).panel(16)
                                }.disabled(loadingMore)
                            } else {
                                Text("已加载全部内容").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.horizontal, 20).padding(.top, 6)
                    }
                }.padding(.bottom, 110)
            }
        }.task(id: taskKey) { await load(reset: true) }
    }

    @ViewBuilder private var categoryBar: some View {
        if provider == "豆瓣" {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(["movie", "tv"], id: \.self) { key in
                        Button {
                            guard doubanKind != key else { return }
                            doubanKind = key
                            doubanTag = key == "movie" ? "最新" : "热门"
                            doubanYear = "全部"
                            doubanRegion = "全部"
                            doubanSort = "recommend"
                        } label: {
                            Text(key == "movie" ? "电影" : "剧集").font(.footnote.bold())
                                .foregroundStyle(doubanKind == key ? Color.ink : Color.ink.opacity(0.66))
                                .frame(width: 62, height: 32)
                                .panel(11, selected: doubanKind == key)
                        }.buttonStyle(Press())
                    }
                    Spacer()
                    Text(doubanFilterSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.horizontal, 20)
                CategoryChips(categories: DoubanService.categories(for: doubanKind), selectedID: doubanSelectedCategoryID) { category in
                    doubanTag = category.path
                    doubanSort = category.sort
                    doubanYear = "全部"
                    doubanRegion = "全部"
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilterMenuChip(title: "年份", value: doubanYear, options: DoubanService.years.map { FilterOption(id: $0, title: $0) }) { value in
                            doubanYear = value
                            if value != "全部" { doubanRegion = "全部" }
                        }
                        FilterMenuChip(title: "地区", value: doubanRegion, options: DoubanService.regions.map { FilterOption(id: $0, title: $0) }) { value in
                            doubanRegion = value
                            if value != "全部" { doubanYear = "全部" }
                        }
                        FilterMenuChip(title: "排序", value: doubanSort, options: DoubanService.sortOptions) { value in
                            doubanSort = value
                        }
                        if doubanYear != "全部" || doubanRegion != "全部" {
                            Button("清除日期/地区") {
                                doubanYear = "全部"
                                doubanRegion = "全部"
                            }.font(.caption.bold()).foregroundStyle(Color.rose).padding(.horizontal, 6)
                        }
                    }.padding(.horizontal, 20).padding(.vertical, 2)
                }
                Text("豆瓣列表同一时间只能用一个标签：选了年份/地区会覆盖上面的分类，点「清除日期/地区」可恢复分类。")
                    .font(.system(size: 10)).foregroundStyle(Color.ink.opacity(0.5)).lineLimit(2)
                    .padding(.horizontal, 20)
            }
        } else if provider == "TMDB" {
            CategoryChips(categories: Metadata.tmdbCategories, selectedID: tmdbCategory) { category in
                guard category.id != tmdbCategory else { return }
                tmdbCategory = category.id
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if usableSites.isEmpty {
                    HStack {
                        Text("还没有可用的猫源站点").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("管理猫源") { push(.subscription) }.font(.footnote.bold()).foregroundStyle(Color.rose)
                    }.padding(.horizontal, 20)
                } else {
                    TextChipRow(items: usableSites.map { ChipItem(id: $0.id, title: $0.name) },
                                selectedID: catSiteID.isEmpty ? (usableSites.first?.id ?? "") : catSiteID) { id in
                        catSiteID = id
                        catClassID = ""
                        catClasses = []
                        classesSite = ""
                        catReload = UUID()
                    }
                    if catClasses.isEmpty {
                        HStack(spacing: 8) {
                            if busy { ProgressView().controlSize(.small) }
                            Text("正在读取站点分类…").font(.caption).foregroundStyle(.secondary)
                        }.padding(.horizontal, 20)
                    } else {
                        TextChipRow(items: catClasses.map { ChipItem(id: $0.id, title: $0.name) }, selectedID: catClassID) { id in
                            catClassID = id
                            catReload = UUID()
                        }
                    }
                    Text("站点：\(currentSiteName) · 分类：\(currentClassName.isEmpty ? "—" : currentClassName) · 已加载 \(items.count) 部")
                        .font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 20)
                }
            }
        }
    }

    private var statusBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(status).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
            HStack(spacing: 20) {
                Button("重试") { refreshToken = UUID() }
                Button("配置 TMDB") { push(.tmdb) }
                Button("猫源管理") { push(.subscription) }
            }.font(.footnote.bold()).foregroundStyle(Color.rose)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).panel(16)
            .padding(.horizontal, 20).padding(.top, 10)
    }

    @MainActor func load(reset: Bool) async {
        busy = true
        status = ""
        moreError = ""
        loadingMore = false
        canLoadMore = true
        page = 1
        items = []
        hits = []
        do {
            switch provider {
            case "豆瓣":
                let list = try await DoubanService.subjects(kind: doubanKind, tag: doubanEffectiveTag, sort: doubanSort, start: 0, limit: 24)
                guard !Task.isCancelled else { return }
                items = unique(list)
            case "TMDB":
                let category = Metadata.tmdbCategory(tmdbCategory)
                let list = try await Metadata(token: library.token).browse(category, page: 1)
                guard !Task.isCancelled else { return }
                items = unique(list)
            default:
                guard let api = cat.api else { throw Problem("请先导入并启动猫源订阅。") }
                let sites = usableSites
                guard !sites.isEmpty else { throw Problem("请先导入并启用猫源站点。") }
                let site = sites.first { $0.id == catSiteID } ?? sites[0]
                var available = catClasses
                if classesSite != site.id || available.isEmpty {
                    available = try await api.classes(site)
                    guard !Task.isCancelled else { return }
                    catClasses = available
                    classesSite = site.id
                }
                guard let cls = available.first(where: { $0.id == catClassID }) ?? available.first else {
                    throw Problem("站点「\(site.name)」没有可用分类。")
                }
                let batch = try await api.category(site, classID: cls.id, page: 1)
                guard !Task.isCancelled else { return }
                catSiteID = site.id
                catClassID = cls.id
                hits = batch
                items = unique(batch.map(\.show))
            }
            busy = false
        } catch {
            guard !Task.isCancelled else { return }
            busy = false
            status = error.localizedDescription
        }
    }

    @MainActor func loadMore() async {
        guard !loadingMore, !busy, canLoadMore else { return }
        loadingMore = true
        moreError = ""
        let next = page + 1
        do {
            switch provider {
            case "豆瓣":
                let list = try await DoubanService.subjects(kind: doubanKind, tag: doubanEffectiveTag, sort: doubanSort, start: next * 24, limit: 24)
                guard !Task.isCancelled else { loadingMore = false; return }
                if list.isEmpty { canLoadMore = false }
                else { let added = uniqueAppend(list); page = next; if added == 0 && list.count < 12 { canLoadMore = false } }
            case "TMDB":
                let category = Metadata.tmdbCategory(tmdbCategory)
                let list = try await Metadata(token: library.token).browse(category, page: next)
                guard !Task.isCancelled else { loadingMore = false; return }
                if list.isEmpty { canLoadMore = false }
                else { let added = uniqueAppend(list); page = next; if added == 0 && list.count < 12 { canLoadMore = false } }
            default:
                guard let api = cat.api,
                      let site = usableSites.first(where: { $0.id == catSiteID }) ?? usableSites.first,
                      let cls = catClasses.first(where: { $0.id == catClassID }) ?? catClasses.first else {
                    throw Problem("分类已失效，请重新选择站点和分类。")
                }
                let batch = try await api.category(site, classID: cls.id, page: next)
                guard !Task.isCancelled else { loadingMore = false; return }
                if batch.isEmpty {
                    canLoadMore = false
                } else {
                    var seenHits = Set(hits.map(\.id))
                    var seenShows = Set(items.map(\.id))
                    hits.append(contentsOf: batch.filter { seenHits.insert($0.id).inserted })
                    let fresh = batch.map(\.show).filter { seenShows.insert($0.id).inserted }
                    items.append(contentsOf: fresh)
                    page = next
                }
            }
            loadingMore = false
        } catch {
            loadingMore = false
            moreError = error.localizedDescription
        }
    }
    @MainActor private func unique(_ list: [Series]) -> [Series] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }
    @MainActor private func uniqueAppend(_ list: [Series]) -> Int {
        var seen = Set(items.map(\.id))
        let fresh = list.filter { seen.insert($0.id).inserted }
        items.append(contentsOf: fresh)
        return fresh.count
    }
    private func openItem(_ show: Series) {
        openShow(show, hits.filter { $0.show.id == show.id })
    }
}

/// 首页每个豆瓣分区「更多 >」进入的筛选列表页：年份 / 地区 / 分类 / 排序 / 每排 3~4 个 / 大中小布局。
struct DoubanCatalogPage: View {
    let title: String
    let library: Shelf
    let back: () -> Void
    let openShow: (Series) -> Void
    @AppStorage("gridPerRow") var gridPerRow = 4
    @AppStorage("gridCardSize") var cardSize = "中"
    @State private var kind: String
    @State private var selectedTag: String
    @State private var year = "全部"
    @State private var region = "全部"
    @State private var sort = "recommend"
    @State private var items: [Series] = []
    @State private var status = ""
    @State private var busy = false
    @State private var page = 1
    @State private var canLoadMore = true
    @State private var loadingMore = false
    @State private var moreError = ""
    @State private var refreshToken = UUID()

    init(title: String, kind: String, tag: String, sort: String = "recommend", library: Shelf, back: @escaping () -> Void, openShow: @escaping (Series) -> Void) {
        self.title = title
        self.library = library
        self.back = back
        self.openShow = openShow
        _kind = State(initialValue: kind)
        _selectedTag = State(initialValue: tag)
        _sort = State(initialValue: sort)
    }
    private var effectiveTag: String {
        if year != "全部" { return year }
        if region != "全部" { return region }
        return selectedTag
    }
    private var selectedCategoryID: String {
        if year != "全部" || region != "全部" { return "" }
        return DoubanService.categories(for: kind).first { $0.path == selectedTag }?.id ?? ""
    }
    private var summary: String {
        var pieces = [kind == "movie" ? "电影" : "剧集"]
        if year != "全部" { pieces.append(year) }
        else if region != "全部" { pieces.append(region) }
        else { pieces.append(selectedTag) }
        if sort != "recommend" { pieces.append(DoubanService.sortTitle(sort)) }
        return pieces.joined(separator: " · ")
    }
    private var columns: [GridItem] {
        let count = max(3, min(4, gridPerRow))
        return Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: count)
    }
    private var gridSpacing: CGFloat { cardSize == "大" ? 18 : (cardSize == "小" ? 10 : 14) }
    private var taskKey: String { "\(kind)|\(selectedTag)|\(year)|\(region)|\(sort)|\(refreshToken.uuidString)" }

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(name: title, back: back)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(["movie", "tv"], id: \.self) { key in
                        Button {
                            guard kind != key else { return }
                            kind = key
                            selectedTag = key == "movie" ? "最新" : "热门"
                            year = "全部"
                            region = "全部"
                            sort = "recommend"
                        } label: {
                            Text(key == "movie" ? "电影" : "剧集").font(.footnote.bold())
                                .foregroundStyle(kind == key ? Color.ink : Color.ink.opacity(0.66))
                                .frame(width: 62, height: 32)
                                .panel(11, selected: kind == key)
                        }.buttonStyle(Press())
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.horizontal, 20)
                CategoryChips(categories: DoubanService.categories(for: kind), selectedID: selectedCategoryID) { category in
                    selectedTag = category.path
                    year = "全部"
                    region = "全部"
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilterMenuChip(title: "年份", value: year, options: DoubanService.years.map { FilterOption(id: $0, title: $0) }) { value in
                            year = value
                            if value != "全部" { region = "全部" }
                        }
                        FilterMenuChip(title: "地区", value: region, options: DoubanService.regions.map { FilterOption(id: $0, title: $0) }) { value in
                            region = value
                            if value != "全部" { year = "全部" }
                        }
                        FilterMenuChip(title: "排序", value: sort, options: DoubanService.sortOptions) { value in
                            sort = value
                        }
                        if year != "全部" || region != "全部" {
                            Button("清除日期/地区") {
                                year = "全部"
                                region = "全部"
                            }.font(.caption.bold()).foregroundStyle(Color.rose).padding(.horizontal, 6)
                        }
                        Button {
                            refreshToken = UUID()
                        } label: {
                            Label("刷新", systemImage: "arrow.clockwise").font(.caption.bold())
                                .padding(.horizontal, 10).frame(height: 34).panel(12)
                        }.buttonStyle(Press())
                    }.padding(.horizontal, 20).padding(.vertical, 2)
                }
                Text("豆瓣同一时间只能用一个标签：选日期/地区会覆盖上方分类；清除后回到分类。")
                    .font(.system(size: 10)).foregroundStyle(Color.ink.opacity(0.5)).lineLimit(2)
                    .padding(.horizontal, 20)
            }.padding(.bottom, 4)
            GridLayoutControls().padding(.top, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !status.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(status).font(.subheadline).foregroundStyle(.secondary)
                            Button("重试") { refreshToken = UUID() }.font(.footnote.bold()).foregroundStyle(Color.rose)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).panel(16).padding(.horizontal, 20).padding(.top, 8)
                    }
                    if items.isEmpty && !busy && status.isEmpty {
                        Text("没有找到内容，试试切换年份、地区或分类。").font(.subheadline).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.top, 18)
                    }
                    LazyVGrid(columns: columns, spacing: gridSpacing) {
                        ForEach(items) { item in
                            Button { openShow(item) } label: { FlexPoster(show: item, cardSize: cardSize) }.buttonStyle(Press())
                        }
                    }.padding(.horizontal, 20).padding(.top, 6)
                    if !items.isEmpty {
                        VStack(spacing: 8) {
                            if !moreError.isEmpty { Text(moreError).font(.caption).foregroundStyle(.secondary) }
                            if canLoadMore {
                                Button { Task { await loadMore() } } label: {
                                    HStack(spacing: 8) {
                                        if loadingMore { ProgressView().controlSize(.small) }
                                        Text(loadingMore ? "加载中…" : "加载更多")
                                    }.frame(maxWidth: .infinity).frame(height: 44).panel(16)
                                }.disabled(loadingMore)
                            } else {
                                Text("已加载全部内容").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.horizontal, 20).padding(.top, 6)
                    }
                }.padding(.bottom, 48)
            }
        }.task(id: taskKey) { await load() }
    }

    @MainActor private func load() async {
        busy = true
        status = ""
        moreError = ""
        loadingMore = false
        canLoadMore = true
        page = 1
        items = []
        do {
            let list = try await DoubanService.subjects(kind: kind, tag: effectiveTag, sort: sort, start: 0, limit: 24)
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            items = list.filter { seen.insert($0.id).inserted }
            busy = false
        } catch {
            guard !Task.isCancelled else { return }
            busy = false
            status = error.localizedDescription
        }
    }
    @MainActor private func loadMore() async {
        guard !loadingMore, !busy, canLoadMore else { return }
        loadingMore = true
        moreError = ""
        let next = page + 1
        do {
            let list = try await DoubanService.subjects(kind: kind, tag: effectiveTag, sort: sort, start: next * 24, limit: 24)
            guard !Task.isCancelled else { loadingMore = false; return }
            if list.isEmpty {
                canLoadMore = false
            } else {
                var seen = Set(items.map(\.id))
                let fresh = list.filter { seen.insert($0.id).inserted }
                items.append(contentsOf: fresh)
                page = next
                if fresh.isEmpty && list.count < 12 { canLoadMore = false }
            }
            loadingMore = false
        } catch {
            loadingMore = false
            moreError = error.localizedDescription
        }
    }
}

struct PersonPage: View {
    let member: CastMember
    @ObservedObject var library: Shelf
    let back: () -> Void
    let push: (Page) -> Void
    @State private var person: CastMember
    @State private var works: [Series] = []
    @State private var loading = true
    @State private var issue = ""
    @State private var reload = 0
    init(member: CastMember, library: Shelf, back: @escaping () -> Void, push: @escaping (Page) -> Void) {
        self.member = member
        self.library = library
        self.back = back
        self.push = push
        _person = State(initialValue: member)
    }
    private var facts: String {
        [person.birthday ?? "", person.birthplace ?? ""].map { $0.trimmed }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        VStack(spacing: 0) {
            TitleBar(name: "演职员", back: back)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        ZStack {
                            Circle().fill(LinearGradient(colors: [Color.rose.opacity(0.35), .wine], startPoint: .topLeading, endPoint: .bottomTrailing))
                            Artwork(url: person.avatar).frame(width: 104, height: 104).clipShape(Circle())
                                .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 1))
                        }.frame(width: 108, height: 108)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(person.name).font(.title2.bold()).lineLimit(2)
                            if !person.role.isEmpty { Text(person.role).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                            if let job = person.professions?.trimmed, !job.isEmpty {
                                InfoChip(text: job, tint: Color.rose.opacity(0.22))
                            }
                            if !facts.isEmpty { Text(facts).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            if let url = Metadata.officialLink(person) {
                                Link(destination: url) {
                                    Label(person.tmdbID != nil ? "查看 TMDB 官网" : "查看豆瓣主页", systemImage: "safari").font(.footnote.bold()).foregroundStyle(Color.rose)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if let bio = person.bio?.trimmed, !bio.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("简介").font(.headline)
                            Text(bio).font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
                        }
                    }
                    if loading {
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text("正在加载影人资料与作品…").font(.footnote).foregroundStyle(.secondary) }
                    } else if !issue.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(issue).font(.footnote).foregroundStyle(.secondary)
                            HStack(spacing: 18) {
                                Button("重试") { reload += 1 }
                                Button("配置 TMDB") { push(.tmdb) }
                                Button("返回") { back() }
                            }.font(.footnote.bold()).foregroundStyle(Color.rose)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).panel(16)
                    } else if works.isEmpty {
                        Text("暂未获取到这位影人的作品列表。").font(.footnote).foregroundStyle(.secondary)
                    }
                    if !works.isEmpty {
                        Text("代表作品（\(works.count)）").font(.title3.bold())
                        // 带图片的作品列表统一一行 3 列，不再用一行两个大图。
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 14) {
                            ForEach(works) { work in
                                Button { push(.detail(work, [], nil)) } label: { FlexPoster(show: work, cardSize: "小") }.buttonStyle(Press())
                            }
                        }
                    }
                }.padding(18).padding(.bottom, 60)
            }
        }.task(id: "\(member.id)|\(library.token.hashValue)|\(reload)") { await load() }
    }
    @MainActor func load() async {
        loading = true
        issue = ""
        do {
            let result = try await Metadata(token: library.token).person(member)
            guard !Task.isCancelled else { return }
            person = result.0
            works = result.1
            loading = false
            // 进入影人页就把头像和全部作品海报一起预热，不等滑到哪才加载哪。
            let posters = works.map(\.poster) + works.map(\.backdrop)
            let avatar = person.avatar
            Task(priority: .utility) {
                await ImagePool.shared.warm([avatar] + posters, limit: 90, concurrency: 10)
            }
        } catch {
            guard !Task.isCancelled else { return }
            issue = error.localizedDescription
            loading = false
        }
    }
}
// MARK: - AetherEngine 播放设置（1.1.0 build9）

struct PlaybackSettingsPage: View {
    let back: () -> Void
    @AppStorage("hardwareDecode") var hardwareDecode = true
    @AppStorage("forwardBufferSeconds") var forwardBufferSeconds = 40
    @AppStorage("cacheBudgetMB") var cacheBudgetMB = 512
    @AppStorage("qualityPreference") var qualityPreference = "原画优先"
    @AppStorage("kernelMode") var kernelMode = "auto"
    @AppStorage("panelPlacement") var panelPlacement = "bottom"
    @AppStorage("hudPosition") var hudPosition = "topRight"
    @AppStorage("scrubSpanSeconds") var scrubSpanSeconds = 18
    @AppStorage("jumpStepSeconds") var jumpStepSeconds = 10
    @AppStorage("holdRate") var holdRate = 2.0

    private let bufferChoices = [16, 30, 40, 60, 120, 180, 300, 600]
    private let cacheChoices = [0, 256, 512, 1024, 2048, 4096, 8192]

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(name: "播放设置", back: back)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("解码").font(.headline).padding(.horizontal, 4)
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("默认播放内核").font(.system(size: 17, weight: .semibold))
                            Spacer()
                            Text("AetherEngine 播放器").foregroundStyle(Color.rose).font(.system(size: 16, weight: .semibold))
                        }
                        Divider().overlay(Color.hairline)
                        Text("当前系统使用开源 AetherEngine 内核（FFmpeg 解封装 + VideoToolbox 硬件解码），支持 MP4 / MKV / FLV / TS / HLS、HEVC 10bit、4K、多音轨与内嵌字幕；网盘原画、代理线路与本地猫源代理均带请求头直接播放，不再依赖系统 AVPlayer 对 MKV 的限制。")
                            .font(.footnote).foregroundStyle(Color.ink.opacity(0.7)).lineSpacing(3)
                        HStack {
                            Text("播放内核").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("播放内核", selection: Binding(get: { kernelMode }, set: { value in
                                kernelMode = value
                                UserDefaults.standard.set(value != "software", forKey: "hardwareDecode")
                            })) {
                                Text("Aether 自动").tag("auto")
                                Text("硬件优先").tag("hardware")
                                Text("软件解码").tag("software")
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        Text("全屏播放页右上角「设置」里也能随时切换内核、前向缓存、HUD 显示项、灰条长度与手势参数；切换会热重载并保留当前播放进度。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(16).panel(18)

                    Text("缓存与流畅度").font(.headline).padding(.horizontal, 4).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 14) {
                        Text("滑动快进依赖前向缓存池与磁盘缓存。前向缓存越大，拖动进度条后越快恢复到可播画面；网络一般时建议 40–64 秒，Wi-Fi 下可用 96–128 秒。").font(.footnote).foregroundStyle(Color.ink.opacity(0.7)).lineSpacing(3)
                        HStack {
                            Text("向前缓存大小").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("向前缓存大小", selection: $forwardBufferSeconds) {
                                ForEach(bufferChoices, id: \.self) { Text("\($0) 秒").tag($0) }
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        HStack {
                            Text("磁盘缓存上限").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("磁盘缓存上限", selection: $cacheBudgetMB) {
                                ForEach(cacheChoices, id: \.self) { mb in
                                    Text(mb == 0 ? "自动（约 2 GB）" : (mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB")).tag(mb)
                                }
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        Divider().overlay(Color.hairline)
                        HStack {
                            Text("清晰度偏好").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("清晰度偏好", selection: $qualityPreference) {
                                Text("原画优先").tag("原画优先")
                                Text("代理优先").tag("代理优先")
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        Text("播放页底部「画质」里仍可随时在 原画 / 代理 / 转码 之间手动切换；原画走直链，代理走猫源本机中转，两者都由 AetherEngine 出画面。")
                            .font(.caption).foregroundStyle(.secondary).lineSpacing(2)
                    }.padding(16).panel(18)

                    Text("全屏显示与手势").font(.headline).padding(.horizontal, 4).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("选源 / 设置面板位置").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("面板位置", selection: $panelPlacement) {
                                Text("底部").tag("bottom")
                                Text("右侧").tag("right")
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        HStack {
                            Text("HUD 显示位置").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("HUD 位置", selection: $hudPosition) {
                                Text("左上").tag("topLeft")
                                Text("右上").tag("topRight")
                                Text("左下").tag("bottomLeft")
                                Text("右下").tag("bottomRight")
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        HStack {
                            Text("滑动快进区间").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("滑动快进区间", selection: $scrubSpanSeconds) {
                                ForEach([10, 18, 30, 45, 60], id: \.self) { Text("整屏 \($0) 秒").tag($0) }
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        HStack {
                            Text("点按快进步长").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("点按快进步长", selection: $jumpStepSeconds) {
                                ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) 秒").tag($0) }
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        HStack {
                            Text("长按倍速").font(.system(size: 16, weight: .semibold))
                            Spacer()
                            Picker("长按倍速", selection: $holdRate) {
                                Text("1.5×").tag(1.5)
                                Text("2×").tag(2.0)
                                Text("3×").tag(3.0)
                                Text("4×").tag(4.0)
                            }.labelsHidden().pickerStyle(.menu).tint(.rose)
                        }
                        Text("全屏右上角「设置」还能逐项开关 HUD：下载速度、缓冲时长、分辨率、清晰度、播放时间、当前线路。")
                            .font(.caption).foregroundStyle(.secondary).lineSpacing(2)
                    }.padding(16).panel(18)

                    Text("内核信息").font(.headline).padding(.horizontal, 4).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 8) {
                        Label("AetherEngine 7.87 · FFmpeg 7/8 解码栈 · FFmpegBuild 动态库", systemImage: "cpu")
                        Label("支持 MKV / MP4 / MOV / FLV / TS / HLS 与 HEVC 10bit 4K", systemImage: "film.stack")
                        Label("支持猫源本机代理、夸克 / UC / 百度 / 阿里网盘直链与请求头透传", systemImage: "externaldrive.connected.to.line.below")
                        Label("音轨 / 内嵌字幕切换、2 倍速长按、自动连播与断点续播", systemImage: "captions.bubble")
                    }.font(.footnote).foregroundStyle(Color.ink.opacity(0.74)).padding(16).frame(maxWidth: .infinity, alignment: .leading).panel(18)

                    Text("Qinghe映 1.1.0 (19) · AetherEngine is licensed under LGPL-3.0 with App Store exception.")
                        .font(.caption2).foregroundStyle(.secondary).padding(.vertical, 10).padding(.horizontal, 4)
                }.padding(.horizontal, 20)
            }
        }
    }
}

struct PanDrive: Identifiable {
    let id: String
    let title: String
    let cache: String
}

@MainActor
struct PanAccountSheet: View {
    let port: Int?
    var embedded = false
    var onSaved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    private let drives: [PanDrive] = [
        PanDrive(id: "quark", title: "夸克", cache: "cookie"),
        PanDrive(id: "uc", title: "UC", cache: "cookie"),
        PanDrive(id: "baidu", title: "百度", cache: "cookie"),
        PanDrive(id: "ali", title: "阿里", cache: "token")
    ]

    @State private var selected = "quark"
    @State private var cookie = ""
    @State private var loadedKey = ""
    @State private var busy = false
    @State private var note = ""
    @State private var qrImage: UIImage? = nil
    @State private var qrStatus = ""
    @State private var pollTask: Task<Void, Never>? = nil

    private var drive: PanDrive { drives.first { $0.id == selected } ?? drives[0] }
    private var root: String? { port.map { "http://127.0.0.1:\($0)/website" } }

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                TitleBar(name: "网盘账号登录", back: { dismiss() })
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("登录信息直接写入本机猫源配置（与猫源自带配置页使用同一套接口），保存后立即生效，不需要重启 App。").font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
                    Picker("网盘", selection: $selected) {
                        ForEach(drives) { item in Text(item.title).tag(item.id) }
                    }.pickerStyle(.segmented)

                    if root == nil {
                        Text("猫源尚未启动，请先导入并启动猫源订阅。").font(.footnote).foregroundStyle(.orange).padding(16).frame(maxWidth: .infinity, alignment: .leading).panel(16)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Image(systemName: "qrcode").foregroundStyle(Color.rose)
                                Text("\(drive.title) 扫码登录").font(.headline)
                                Spacer()
                                if busy { ProgressView().controlSize(.small) }
                            }
                            ZStack {
                                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white)
                                if let qrImage {
                                    Image(uiImage: qrImage).interpolation(.none).resizable().scaledToFit().padding(12)
                                } else {
                                    VStack(spacing: 8) {
                                        Image(systemName: "qrcode.viewfinder").font(.system(size: 38)).foregroundStyle(Color.black.opacity(0.25))
                                        Text("点下方按钮获取二维码").font(.caption).foregroundStyle(Color.black.opacity(0.45))
                                    }
                                }
                            }.frame(width: 214, height: 214).frame(maxWidth: .infinity)
                            Button { Task { await startQR() } } label: {
                                Text(qrImage == nil ? "获取登录二维码" : "刷新二维码").frame(maxWidth: .infinity).primaryStyle()
                            }.buttonStyle(Press()).disabled(busy)
                            if !qrStatus.isEmpty {
                                Text(qrStatus).font(.footnote).foregroundStyle(Color.orange).frame(maxWidth: .infinity, alignment: .center).multilineTextAlignment(.center)
                            }
                            Text("用手机 \(drive.title) App 扫描二维码并在手机上确认；成功后会自动把凭据入库。")
                                .font(.caption2).foregroundStyle(.secondary)
                        }.padding(14).panel(18)

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("或粘贴 \(drive.cache == "token" ? "Token" : "Cookie")").font(.headline)
                                Spacer()
                                Text(cookie.trimmed.isEmpty ? "未配置" : "已填写").font(.caption).foregroundStyle(cookie.trimmed.isEmpty ? Color.secondary : Color.green)
                            }
                            ZStack(alignment: .topLeading) {
                                if cookie.isEmpty {
                                    Text("粘贴 \(drive.title) 的 \(drive.cache == "token" ? "Token" : "Cookie")…").foregroundStyle(.secondary).font(.footnote).padding(.top, 10).padding(.leading, 13)
                                }
                                TextEditor(text: $cookie)
                                    .font(.system(size: 13, design: .monospaced))
                                    .scrollContentBackground(.hidden)
                                    .frame(height: 108)
                                    .padding(6)
                            }.background(Color.fieldFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            HStack(spacing: 10) {
                                Button { Task { await saveCookie() } } label: {
                                    Text("保存并立即生效").frame(maxWidth: .infinity).primaryStyle()
                                }.buttonStyle(Press()).disabled(busy || cookie.trimmed.isEmpty)
                                Button { Task { await clearCookie() } } label: {
                                    Text("清空").font(.subheadline.bold()).padding(.horizontal, 18).frame(height: 50).panel(25)
                                }.buttonStyle(Press()).disabled(busy)
                            }
                            if !note.isEmpty {
                                Text(note).font(.footnote).foregroundStyle(note.contains("失败") ? Color.orange : Color.green).lineSpacing(2)
                            }
                        }.padding(14).panel(18)
                    }
                    Text("提示：扫码接口临时不可用时，直接在下方粘贴 \(drive.cache == "token" ? "Token" : "Cookie") 也能保存；这里是原生面板，不再依赖网页版，所以不会再出现空白看不到登录入口的问题。")
                        .font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 4)
                }.padding(.horizontal, 18).padding(.bottom, 28)
            }.scrollDismissesKeyboard(.interactively)
        }
        .task(id: selected) { await loadCurrent() }
        .onDisappear { pollTask?.cancel(); pollTask = nil }
    }

    private func absolute(_ path: String) -> URL? {
        guard let root else { return nil }
        return URL(string: root + "/" + path)
    }

    private func rawRequest(_ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: Double = 15) async throws -> (Data, HTTPURLResponse) {
        guard let url = absolute(path) else { throw Problem("猫源尚未启动") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-CatPaw-Panel")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Problem("无效的服务器响应") }
        guard (200...299).contains(http.statusCode) else {
            let text = String(decoding: data, as: UTF8.self)
            throw Problem("请求失败（HTTP \(http.statusCode)）：\(text.prefix(80))")
        }
        return (data, http)
    }

    private func envelope(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Any? {
        let (data, _) = try await rawRequest(path, method: method, body: body)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Problem("服务器返回格式无法解析")
        }
        if let code = object["code"] as? Int, code != 0 {
            let message = (object["message"] as? String) ?? (object["msg"] as? String) ?? "猫源返回错误 \(code)"
            throw Problem(message)
        }
        return object["data"]
    }

    private func loadCurrent() async {
        pollTask?.cancel(); pollTask = nil
        qrImage = nil; qrStatus = ""; note = ""; cookie = ""
        loadedKey = ""
        guard root != nil else { return }
        let target = selected
        do {
            let value = try await envelope("\(drive.id)/\(drive.cache)")
            guard target == selected else { return }
            cookie = (value as? String) ?? ""
            loadedKey = target
            if !cookie.trimmed.isEmpty { note = "已读取到该网盘已保存的登录凭据" }
        } catch {
            if target == selected { note = "读取已保存凭据失败：\(error.localizedDescription)" }
        }
    }

    private func saveCookie() async {
        guard root != nil, !busy else { return }
        pollTask?.cancel(); pollTask = nil
        busy = true; defer { busy = false }
        do {
            let target = selected
            _ = try await envelope("\(drive.id)/\(drive.cache)", method: "PUT", body: ["cookie": cookie.trimmed])
            guard target == selected else { return }
            note = "已保存到猫源，立即生效；返回播放页重试网盘线路即可"
            qrImage = nil; qrStatus = ""
            onSaved()
        } catch {
            note = "保存失败：\(error.localizedDescription)"
        }
    }

    private func clearCookie() async {
        guard root != nil, !busy else { return }
        pollTask?.cancel(); pollTask = nil
        busy = true; defer { busy = false }
        do {
            _ = try await envelope("\(drive.id)/\(drive.cache)", method: "PUT", body: ["cookie": ""])
            cookie = ""
            qrImage = nil; qrStatus = ""
            note = "已清空该网盘的登录凭据"
            onSaved()
        } catch {
            note = "清空失败：\(error.localizedDescription)"
        }
    }

    private func startQR() async {
        guard root != nil, !busy else { return }
        pollTask?.cancel(); pollTask = nil
        busy = true
        defer { busy = false }
        qrImage = nil
        qrStatus = "正在向猫源申请登录二维码…"
        let target = selected
        do {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let (data, http) = try await rawRequest("\(drive.id)/qrcode?t=\(stamp)", timeout: 25)
            guard target == selected else { return }
            guard let image = UIImage(data: data) else { throw Problem("二维码不是有效图片") }
            guard let session = http.value(forHTTPHeaderField: "X-Session-Key"), !session.isEmpty else {
                throw Problem("猫源没有返回 sessionKey，请改用 Cookie 粘贴")
            }
            qrImage = image
            qrStatus = "请用手机 \(drive.title) App 扫码"
            pollQR(key: target, cacheKey: drive.cache, title: drive.title, session: session)
        } catch {
            qrStatus = "获取二维码失败：\(error.localizedDescription)"
        }
    }

    private func pollQR(key: String, cacheKey: String, title: String, session: String) {
        pollTask?.cancel()
        pollTask = Task {
            for _ in 0..<60 {
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                if Task.isCancelled { return }
                do {
                    let (data, _) = try await rawRequest("\(key)/check-status", method: "POST", body: ["sessionKey": session], timeout: 15)
                    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                    if let code = object["code"] as? Int, code != 0 { continue }
                    guard let payload = object["data"] as? [String: Any] else { continue }
                    let status = (payload["status"] as? String ?? "").uppercased()
                    switch status {
                    case "SCANNED":
                        qrStatus = "已扫码，请在手机上确认登录"
                    case "CONFIRMED":
                        let value = payload["cookie"] as? String ?? ""
                        if value.isEmpty {
                            qrStatus = "扫码成功但未返回凭据，请改用 Cookie 粘贴"
                            qrImage = nil
                            return
                        }
                        _ = try await envelope("\(key)/\(cacheKey)", method: "PUT", body: ["cookie": value])
                        guard key == selected else { return }
                        cookie = value
                        qrImage = nil
                        qrStatus = "\(title) 登录成功，已自动入库并生效"
                        note = "登录成功，已自动保存到猫源；返回播放页重试网盘线路即可"
                        onSaved()
                        return
                    case "EXPIRED", "CANCELED":
                        qrStatus = "二维码已过期，请重新获取"
                        qrImage = nil
                        return
                    default:
                        break
                    }
                } catch {
                    // 网络抖动时继续轮询，直到超时
                }
            }
            if !Task.isCancelled { qrStatus = "二维码等待超时，请重新获取" }
        }
    }
}