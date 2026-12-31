import SwiftUI
import UIKit

final class OrientationGate {
    static var mask: UIInterfaceOrientationMask = .portrait
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationGate.mask
    }
}

@MainActor enum InterfaceOrientation {
    static func lock(_ mask: UIInterfaceOrientationMask, completion: (() -> Void)? = nil) {
        OrientationGate.mask = mask
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            completion?()
            return
        }
        let windows = scene.windows
        if let root = (windows.first(where: { $0.isKeyWindow }) ?? windows.first)?.rootViewController {
            root.setNeedsUpdateOfSupportedInterfaceOrientations()
            root.presentedViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
        guard let completion else {
            scene.requestGeometryUpdate(preferences) { _ in }
            return
        }
        var finished = false
        let finish: () -> Void = {
            guard !finished else { return }
            finished = true
            completion()
        }
        // 旋转真正完成（或系统拒绝旋转）后再执行回调；超时兜底避免播放器退不出去。
        scene.requestGeometryUpdate(preferences) { _ in
            DispatchQueue.main.async(execute: finish)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { finish() }
    }
}

@main
struct QingheApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("themeName") private var themeName = "玫瑰红"
    @AppStorage("appearance") private var appearance = "dark"
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .id(themeName)
                .preferredColorScheme(AppAppearance(rawValue: appearance)?.scheme)
                .tint(.rose)
                .buttonStyle(Press())
        }
    }
}

@MainActor final class Shelf: ObservableObject {
    @Published var data = LibraryData.load()
    @Published var error: String?
    @Published var token = Vault.read("tmdb")
    @Published var playback: PlaybackSession?
    private let writer = DispatchQueue(label: "Qinghe.library", qos: .utility)
    func persist() {
        let snapshot = data
        writer.async {
            do { try snapshot.save() }
            catch { DispatchQueue.main.async { self.error = "播放记录保存失败" } }
        }
    }
    func recent(_ show: Series) -> Watch? { data.recent.first { $0.id == show.id } }
    /// 长按删除一条观看记录：连同该剧保存的播放进度一起清掉，避免重新打开又恢复旧进度。
    func removeRecent(_ watch: Watch) {
        let prefixes = [watch.id + ":", watch.show.id + ":"]
        let doomed = data.positions.keys.filter { key in prefixes.contains { key.hasPrefix($0) } }
        withAnimation(.snappy) {
            data.recent.removeAll { $0.id == watch.id }
            for key in doomed { data.positions.removeValue(forKey: key) }
        }
        persist()
    }
    func remember(_ watch: Watch) {
        guard UserDefaults.standard.object(forKey: "history") as? Bool != false else { return }
        data.positions[watch.id + ":" + watch.episode.code] = watch.duration > 0 && watch.seconds >= watch.duration - 3 ? 0 : watch.seconds
        data.recent.removeAll { $0.id == watch.id }
        data.recent.insert(watch, at: 0)
        if data.recent.count > 100 { data.recent.removeLast() }
        persist()
    }
    func position(_ show: Series, _ number: Int) -> Double {
        guard UserDefaults.standard.object(forKey: "history") as? Bool != false else { return 0 }
        let key = show.id + ":" + show.episode(number).code
        if let saved = data.positions[key], saved > 0 { return saved }
        // 补剧集资料后 id 可能从「片名|年份」变成 tmdb id；用片名+年份+集号兜底，历史进度不丢。
        return data.recent.first {
            $0.episode.number == number && $0.show.year == show.year
                && $0.show.title.baseTitle.canonical == show.title.baseTitle.canonical
        }?.seconds ?? 0
    }
    func toggle(_ show: Series, _ path: WritableKeyPath<LibraryData, [Series]>) {
        withAnimation(.snappy) {
            if data[keyPath: path].contains(where: { $0.id == show.id }) { data[keyPath: path].removeAll { $0.id == show.id } }
            else { data[keyPath: path].insert(show, at: 0) }
        }
        persist()
    }
    func begin(_ session: PlaybackSession) {
        if AppMotion.player {
            withAnimation(.smooth(duration: 0.36)) { playback = session }
        } else {
            playback = session
        }
    }
    func endPlayback() {
        if AppMotion.player {
            withAnimation(.easeOut(duration: 0.2)) { playback = nil }
        } else {
            playback = nil
        }
    }
}

enum Page: Hashable {
    case detail(Series, [Hit], Int?)
    case person(CastMember)
    case catalog(String, String, String, String)
    case settings, playback, subscription, tmdb, drives, link, setup, saved, later, history
}

struct HomeSectionState: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let category: MediaCategory
    var items: [Series]
}

struct HomePoster: View {
    let show: Series
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(Artwork(url: show.poster ?? show.backdrop))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.ink.opacity(0.08), lineWidth: 0.6))
            // 主页海报不再叠加白字标题，剧名直接看海报自带的 logo/片名。
            HStack(spacing: 3) {
                if !show.year.isEmpty { Text(show.year) }
                if !show.douban.isEmpty {
                    if !show.year.isEmpty { Text("·") }
                    Text("豆 \(show.douban)")
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

struct LibraryView: View {
    @StateObject var library = Shelf()
    @StateObject var cat = Subscription()
    @StateObject var browser = BrowserModel()
    @Environment(\.scenePhase) private var scenePhase
    @State var stack: [Page] = UserDefaults.standard.bool(forKey: "started") ? [] : [.setup]
    @State var tab = 0
    @State var lastTab = 0
    @State var sections: [HomeSectionState] = []
    @State var homeStatus = ""
    @State var deleteWatch: Watch?
    @State var hero = 0
    @State var heroTint: Color = .wine
    @State var showPanLogin = false
    @State var query = ""
    @State var siteFilter = ""
    @State var hits: [Hit] = []
    @State var searchResults: [Series] = []
    @State var busy = false
    @State var retry = 0
    @AppStorage("homePinnedCategory") var homePinnedCategory = ""
    @State var showCategories = false
    @State var driveReload = 0
    @State var driveLoaded = false
    @State var driveError = ""
    @State var showCatConfig = false
    @State var configProbeBusy = false
    @State var configProbeNote = ""
    @State var nativeDriveOK: Bool? = nil
    @State var quarkNoLogin = false
    @State var quarkAccounts = 0
    @State var quarkChecked = false
    @State var quarkBusy = false
    @State var quarkNote = ""
    @AppStorage("autoplay") var autoplay = true
    @AppStorage("history") var history = true
    @AppStorage("disk") var disk = "智能"
    @AppStorage("themeName") var themeName = "玫瑰红"
    @AppStorage("appearance") var appearance = "dark"
    @AppStorage("animPage") var animPage = true
    @AppStorage("animHero") var animHero = true
    @AppStorage("animDetailParallax") var animDetailParallax = true
    @AppStorage("animListReveal") var animListReveal = true
    @AppStorage("animPlayer") var animPlayer = true
    @AppStorage("playerSubtitleAvoid") var playerSubtitleAvoid = true
    @AppStorage("hapticsEnabled") var hapticsEnabled = true
    @AppStorage("softCardShadow") var softCardShadow = true
    @AppStorage("heroDots") var heroDots = false
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNS
    @Namespace private var heroNS
    @State private var heroFlightKey: String? = nil
    @State private var heroFlightShowID: String? = nil
    let tabs = ["首页", "发现", "浏览", "搜索", "我的"]
    let symbols = ["house", "safari", "globe", "magnifyingglass", "person"]
    var enabled: [Site] { cat.sites.filter { !library.data.disabled.contains($0.id) } }
    var homeTaskKey: String {
        "douban|\(homePinnedCategory)|\(retry)"
    }
    var body: some View {
        ZStack(alignment: .bottom) {
            homeBackdrop.ignoresSafeArea()
            ZStack(alignment: .top) {
                // 首页常驻不销毁：切到发现/搜索/我的再回来时，海报、滚动位置和轮播都不会重建跳动。
                home
                    .opacity(tab == 0 ? 1 : 0)
                    .allowsHitTesting(tab == 0)
                    .accessibilityHidden(tab != 0)
                browserPage
                    .opacity(tab == 2 ? 1 : 0)
                    .allowsHitTesting(tab == 2)
                    .accessibilityHidden(tab != 2)
                    .zIndex(1)
                if tab != 0 && tab != 2 {
                    otherRoot
                        .transition(.opacity)
                        .zIndex(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(BackEdges(active: tab != 0 && tab != 2 && stack.isEmpty, back: back))
                .allowsHitTesting(stack.isEmpty).accessibilityHidden(!stack.isEmpty)
            if stack.isEmpty && tab != 2 { tabBar.transition(.opacity) }
            if let page = stack.last {
                destination(page).id(page).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(colors: [.wine, Color.canvas], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
                    .modifier(BackEdges(active: page != .setup, back: back))
                    .transition(animPage ? .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985)),
                                                       removal: .opacity) : .identity)
                    .zIndex(2)
            }
            if let playback = library.playback {
                Cinema(session: playback, api: cat.api, library: library, openDrives: { drive in
                    if ["UC", "百度", "夸克", "阿里"].contains(drive) { disk = drive }
                    library.endPlayback()
                    if animPage { withAnimation(.snappy(duration: 0.26)) { stack.append(.drives) } }
                    else { stack.append(.drives) }
                }, close: {
                    library.endPlayback()
                }).id(playback.id).ignoresSafeArea()
                    .transition(animPlayer ? .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985)),
                                                         removal: .opacity) : .identity)
                    .zIndex(3)
            }
        }.statusBarHidden(library.playback != nil).persistentSystemOverlays(.automatic)
        .task {
            migrateHomeCategory()
            await cat.boot()
            await autoFixQuark()
        }
        .onChange(of: scenePhase) { _, state in
            guard state == .active else { return }
            Task { await cat.appBecameActive() }
        }
        .onChange(of: tab) { _, value in
            if value != 2 { browser.pauseWebMedia() }
        }
        .task(id: homeTaskKey) { await loadHome() }
        .alert("Qinghe映", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("好") { library.error = nil }
        } message: { Text(library.error ?? "") }
        .confirmationDialog("删除观看记录", isPresented: Binding(get: { deleteWatch != nil }, set: { if !$0 { deleteWatch = nil } }), titleVisibility: .visible, presenting: deleteWatch) { watch in
            Button("删除这条记录", role: .destructive) {
                library.removeRecent(watch)
                deleteWatch = nil
            }
            Button("取消", role: .cancel) { deleteWatch = nil }
        } message: { watch in
            Text("将从继续观看中删除《\(watch.show.displayName)》，并清除已保存的播放进度。")
        }
        .sheet(isPresented: $showCategories) {
            CategoryPickerSheet(groups: DoubanService.categoryGroups, selectedID: homePinnedCategory) { category in
                selectCategory(category)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPanLogin) {
            PanAccountSheet(port: cat.port) {
                Task {
                    await refreshQuark()
                    driveReload += 1
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }
    /// 主页整屏底色：跟随当前大海报主色，由顶部主色自然渐变到酒红/深色（白色模式渐变到暖白纸面）。
    @ViewBuilder private var homeBackdrop: some View {
        let onHome = tab == 0 && stack.isEmpty
        if colorScheme == .light {
            LinearGradient(stops: [
                .init(color: (onHome ? heroTint : Color.rose).opacity(onHome ? 0.20 : 0.08), location: 0),
                .init(color: Color(red: 0.985, green: 0.977, blue: 0.985), location: 0.30),
                .init(color: Color(red: 0.966, green: 0.956, blue: 0.968), location: 0.72),
                .init(color: Color.canvas, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        } else {
            LinearGradient(stops: [
                .init(color: (onHome ? heroTint : .wine).opacity(onHome ? 0.96 : 0.85), location: 0),
                .init(color: (onHome ? heroTint : .wine).opacity(onHome ? 0.55 : 0.35), location: 0.24),
                .init(color: .wine, location: 0.52),
                .init(color: .wine, location: 0.72),
                .init(color: Color.canvas, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
    }
    @ViewBuilder private var browserPage: some View {
        BrowserPage(model: browser, library: library, isActive: tab == 2 && stack.isEmpty, exitToHome: { select(0) })
    }
    @ViewBuilder var root: some View {
        switch tab {
        case 0: home
        case 1: discover
        case 2: browserPage
        case 3: search
        default: profile
        }
    }
    @ViewBuilder var otherRoot: some View {
        switch tab {
        case 1: discover
        case 3: search
        default: profile
        }
    }
    @ViewBuilder func destination(_ page: Page) -> some View {
        switch page {
        case let .detail(show, results, resume):
            Details(seed: show, hits: results, resume: resume, library: library, cat: cat, back: back, push: push,
                    heroNS: (animHero && heroFlightShowID == show.id) ? heroNS : nil,
                    heroID: (animHero && heroFlightShowID == show.id) ? heroFlightKey : nil)
        case .person(let member):
            PersonPage(member: member, library: library, back: back, push: push)
        case let .catalog(title, kind, tag, sort):
            DoubanCatalogPage(title: title, kind: kind, tag: tag, sort: sort, library: library, back: back) { show in self.open(show) }
        case .settings: settings
        case .playback: PlaybackSettingsPage(back: back)
        case .setup: setup
        case .subscription: SubscriptionPage(cat: cat, library: library, back: back)
        case .tmdb: TokenPage(library: library, back: back)
        case .drives: drivePage
        case .link: LinkPage(library: library, back: back)
        case .saved, .later, .history: collection(page)
        }
    }
    func push(_ page: Page) {
        let animate = animPage || (animHero && heroFlightKey != nil)
        if animate {
            withAnimation(animPage ? .snappy(duration: 0.28) : .smooth(duration: 0.38)) { stack.append(page) }
        } else {
            stack.append(page)
        }
    }
    func back() {
        let returningHero = stack.count == 1 && heroFlightShowID != nil
        let animate = animPage || returningHero
        Haptics.selection()
        if animate {
            withAnimation(returningHero ? .snappy(duration: 0.34) : .snappy(duration: 0.26)) {
                if !stack.isEmpty { stack.removeLast() }
                else { tab = lastTab; lastTab = 0 }
                if stack.isEmpty { heroFlightShowID = nil; heroFlightKey = nil }
            }
        } else {
            if !stack.isEmpty { stack.removeLast() }
            else { tab = lastTab; lastTab = 0 }
            if stack.isEmpty { heroFlightShowID = nil; heroFlightKey = nil }
        }
    }
    func select(_ index: Int) {
        guard tab != index else { return }
        Haptics.selection()
        if animPage {
            withAnimation(.snappy(duration: 0.26)) {
                lastTab = tab
                tab = index
            }
        } else {
            lastTab = tab
            tab = index
        }
    }
    func openFromHero(_ show: Series) {
        if animHero {
            heroFlightKey = "hero-\(show.id)"
            heroFlightShowID = show.id
            push(.detail(show, [], nil))
        } else {
            open(show)
        }
    }
    func open(_ show: Series) {
        heroFlightShowID = nil
        heroFlightKey = nil
        push(.detail(show, [], nil))
    }
    func selectCategory(_ category: MediaCategory) {
        // 再点一次当前置顶分类即可取消置顶，恢复「最新电影 / 豆瓣高分 / 冷门佳片」默认三分区。
        homePinnedCategory = homePinnedCategory == category.id ? "" : category.id
    }
    func migrateHomeCategory() {
        if homePinnedCategory.isEmpty,
           let old = UserDefaults.standard.string(forKey: "homeDoubanCategory"),
           !old.isEmpty, old != "db-tv-hot" {
            homePinnedCategory = old
        }
    }
    func resume(_ watch: Watch) {
        if watch.source.hasPrefix("direct:") {
            let url = Vault.read(watch.source)
            if !url.isEmpty {
                let line = Line(site: Site(name: "直连", api: String(watch.source.dropLast("|直连".count))), flag: "直连", drive: "直连", items: [watch.episode.number: url], art: watch.episode.still, direct: true)
                library.begin(PlaybackSession(show: watch.show, lines: [line], start: watch.episode.number, preferred: line.id))
                return
            }
        }
        push(.detail(watch.show, [], watch.episode.number))
    }
    var tabBar: some View {
        HStack(spacing: 5) {
            ForEach(tabs.indices, id: \.self) { i in
                Button {
                    select(i)
                } label: {
                    VStack(spacing: 4) {
                        tabIcon(i)
                        Text(tabs[i]).font(.caption2.weight(i == tab ? .bold : .medium))
                    }.frame(maxWidth: .infinity).frame(height: 56)
                        .foregroundStyle(i == tab ? Color.rose : Color.ink.opacity(0.72))
                        .background {
                            if i == tab {
                                Capsule().fill(LinearGradient(colors: [Color.rose.opacity(0.24), Color.ink.opacity(colorScheme == .dark ? 0.08 : 0.04)], startPoint: .top, endPoint: .bottom))
                                    .overlay(Capsule().stroke(Color.ink.opacity(colorScheme == .dark ? 0.24 : 0.12), lineWidth: 0.8))
                                    .matchedGeometryEffect(id: animPage ? "tabPill" : "tabPill-\(i)", in: tabNS)
                            }
                        }
                        .scaleEffect(animPage && i == tab ? 1.0 : 0.96)
                }.buttonStyle(Press())
            }
        }.padding(6).glassDock()
            .padding(.horizontal, 18).padding(.bottom, -4)
    }
    @ViewBuilder private func tabIcon(_ i: Int) -> some View {
        let base = Image(systemName: symbols[i])
            .font(.system(size: 22, weight: i == tab ? .semibold : .regular))
            .symbolVariant(i == tab ? .fill : .none)
        if animPage {
            base.symbolEffect(.bounce, options: .nonRepeating, value: i == tab)
        } else {
            base
        }
    }
var homeCategoryList: [MediaCategory] {
        var list: [MediaCategory] = []
        for id in ["db-tv-cn-new", "db-mv-new", "db-mv-top", "db-mv-cold"] {
            if let category = DoubanService.categoryIfExists(id) { list.append(category) }
        }
        if !homePinnedCategory.isEmpty, let pinned = DoubanService.categoryIfExists(homePinnedCategory), !list.contains(where: { $0.id == pinned.id }) {
            list.insert(pinned, at: 0)
        }
        return list
    }
    @MainActor func loadHome() async {
        let cats = homeCategoryList
        guard !cats.isEmpty else { return }
        var seed: [HomeSectionState] = []
        for category in cats {
            let cache = URL.cachesDirectory.appendingPathComponent("feed-douban-v2-\(category.id).json")
            let cached = (try? Data(contentsOf: cache)).flatMap { try? JSONDecoder().decode([Series].self, from: $0) } ?? []
            let subtitle = category.sort == "time" ? "豆瓣 · 按最新排序" : "豆瓣精选"
            seed.append(HomeSectionState(id: category.id, title: category.title, subtitle: subtitle, category: category, items: cached))
        }
        if sections.isEmpty || sections.map(\.id) != seed.map(\.id) { sections = seed }
        if sections.contains(where: { !$0.items.isEmpty }) {
            homeStatus = ""
        } else {
            homeStatus = "正在加载…"
        }
        var failures = 0
        await withTaskGroup(of: (String, [Series]?, String?).self) { group in
            for category in cats {
                group.addTask {
                    do {
                        let list = try await DoubanService.list(category: category, start: 0, limit: 9)
                        return (category.id, list, nil)
                    } catch {
                        return (category.id, nil, error.localizedDescription)
                    }
                }
            }
            for await result in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                let id = result.0
                if let list = result.1, !list.isEmpty {
                    var seen = Set<String>()
                    let unique = list.filter { seen.insert($0.id).inserted }
                    let cache = URL.cachesDirectory.appendingPathComponent("feed-douban-v2-\(id).json")
                    try? JSONEncoder().encode(unique).write(to: cache, options: .atomic)
                    if let index = sections.firstIndex(where: { $0.id == id }) {
                        sections[index].items = unique
                    } else if let category = cats.first(where: { $0.id == id }) {
                        let subtitle = category.sort == "time" ? "豆瓣 · 按最新排序" : "豆瓣精选"
                        sections.append(HomeSectionState(id: id, title: category.title, subtitle: subtitle, category: category, items: unique))
                    }
                } else {
                    failures += 1
                }
            }
        }
        guard !Task.isCancelled else { return }
        if sections.contains(where: { !$0.items.isEmpty }) {
            homeStatus = ""
            // 新图统一是 500px 小图，提前并发预热三列海报和 12 张轮播大图，滚动到哪都直接出图。
            let posters = sections.flatMap { $0.items.prefix(9).map(\.poster) }
            let heroes = heroItems.prefix(12).map { $0.poster ?? $0.backdrop }
            await ImagePool.shared.warm(posters + heroes, limit: 56, concurrency: 10)
        } else if failures == cats.count {
            homeStatus = "豆瓣加载失败，请检查网络后重试。"
        }
    }
    var heroItems: [Series] {
        var seen = Set<String>()
        var list: [Series] = []
        for section in sections {
            for item in section.items where seen.insert(item.id).inserted {
                list.append(item)
                if list.count >= 12 { return list }
            }
        }
        return list
    }
    var home: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if !heroItems.isEmpty { heroCarousel }
                    if !library.data.recent.isEmpty {
                        recentRail
                            .revealOnAppear()
                            .padding(.top, 12)
                            .zIndex(2)
                    }
                    if !homeStatus.isEmpty { statusView.padding(.top, 24) }
                    ForEach(sections) { section in
                        if !section.items.isEmpty { homeSection(section).revealOnAppear().padding(.top, 24) }
                    }
                    if !library.data.saved.isEmpty { savedRail.revealOnAppear().padding(.top, 24) }
                }.padding(.top, 0).padding(.bottom, 132)
            }
            .ignoresSafeArea(edges: .top)
            .refreshable { await loadHome() }
            homeHeader
        }
    }
    var heroCarousel: some View {
        let items = heroItems
        let currentID = items.indices.contains(hero) ? items[hero].id : ""
        return VStack(spacing: 0) {
            TabView(selection: $hero) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, show in
                    heroPage(show).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: heroBoxHeight)
            .task(id: currentID) {
                guard items.indices.contains(hero) else { return }
                let show = items[hero]
                let url = show.poster ?? show.backdrop
                guard let url, let image = await ImagePool.shared.image(url) else { return }
                let tint = dominantColor(of: image)
                guard !Task.isCancelled, items.indices.contains(hero), items[hero].id == currentID else { return }
                withAnimation(.easeInOut(duration: 0.55)) { heroTint = tint }
            }
            .task(id: items.count) {
                guard items.count > 1 else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(8)) } catch { break }
                    guard tab == 0, stack.isEmpty, library.playback == nil else { continue }
                    withAnimation(.smooth(duration: 0.5)) { hero = (hero + 1) % items.count }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if heroDots && items.count > 1 {
                HStack(spacing: 5) {
                    ForEach(items.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == hero ? Color.white : Color.white.opacity(0.36))
                            .frame(width: index == hero ? 16 : 6, height: 6)
                            .animation(animPage ? .snappy(duration: 0.22) : nil, value: hero)
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(Color.black.opacity(0.28), in: Capsule())
                .padding(.bottom, 12)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: items.count) { _, count in
            if hero >= max(count, 1) { hero = 0 }
        }
    }
    /// 首页轮播区高度：全屏铺满式大海报。
    private var heroBoxHeight: CGFloat { max(520, min(680, UIScreen.main.bounds.height * 0.68)) }
    @ViewBuilder private func heroPosterArtwork(_ show: Series) -> some View {
        let art = Artwork(url: show.poster ?? show.backdrop, fallback: show.backdrop)
        if animHero {
            if heroFlightShowID == show.id && !stack.isEmpty {
                art.opacity(0)
            } else {
                art.matchedGeometryEffect(id: "hero-\(show.id)", in: heroNS)
            }
        } else {
            art
        }
    }
    func heroPage(_ show: Series) -> some View {
        ZStack(alignment: .bottom) {
            // 纯海报：首页轮播只铺满海报原图，不叠加播放按钮、收藏加号、评分或任何文字；点整张海报进入详情页。
            heroPosterArtwork(show)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.74),
                .init(color: .black.opacity(0.20), location: 0.90),
                .init(color: .wine.opacity(0.92), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { openFromHero(show) }
    }
    var homeHeader: some View {
        Button { showCategories = true } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("Qinghe映").font(.title3.bold())
                HStack(spacing: 3) {
                    Text(homePinnedCategory.isEmpty ? "豆瓣精选 · 高清海报" : "豆瓣 · \(DoubanService.category(homePinnedCategory).title)")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
                }.font(.caption2.bold()).foregroundStyle(Color.ink.opacity(0.66)).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .contentShape(Rectangle())
            .glassCapsule()
        }.buttonStyle(Press())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 8)
    }
    func homeSection(_ section: HomeSectionState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(section.title).font(.title2.bold())
                Text(section.subtitle).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { push(.catalog(section.category.title, section.category.kind, section.category.path, section.category.sort)) } label: {
                    HStack(spacing: 2) {
                        Text("更多")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }.font(.footnote.bold()).foregroundStyle(Color.ink.opacity(0.64))
                }.buttonStyle(Press())
            }.padding(.horizontal, 20)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3), spacing: 18) {
                ForEach(section.items.prefix(9)) { item in
                    Button { open(item) } label: { HomePoster(show: item) }.buttonStyle(Press())
                }
            }.padding(.horizontal, 16)
        }
    }
    var recentRail: some View {
        // 首页保持原来的横向滑动小卡片（一行可看到两三张、可左右滑）；三列网格只用在点进「全部」后的观看历史页。
        let recent = Array(library.data.recent.prefix(12))
        return VStack(alignment: .leading, spacing: 10) {
            Button { push(.history) } label: { HStack { Text("继续观看").font(.title3.bold()); Spacer(); Text("全部 〉").font(.footnote).foregroundStyle(.secondary) } }.padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(recent) { watch in
                        Button { resume(watch) } label: { RecentWideTile(watch: watch) }.buttonStyle(Press())
                            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in deleteWatch = watch })
                    }
                }.padding(.horizontal, 16).padding(.bottom, 4)
            }
        }
    }
    var savedRail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的追剧").font(.title3.bold())
                Spacer()
                Button("全部 〉") { push(.saved) }.font(.footnote).foregroundStyle(.secondary)
            }.padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(library.data.saved) { item in
                        Button { open(item) } label: { HomePoster(show: item).frame(width: 92) }.buttonStyle(Press())
                    }
                }.padding(.horizontal, 20)
            }
        }
    }
    var statusView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if homeStatus == "正在加载…" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载豆瓣精选…").font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Text(homeStatus).font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 20) {
                    Button("重试") { retry += 1 }
                    Button("换分类") { showCategories = true }
                    Button("打开直链") { push(.link) }
                }.font(.footnote.bold()).foregroundStyle(Color.rose)
            }
        }.padding(.horizontal, 20)
    }
}

extension View {
    func primaryStyle() -> some View {
        font(.headline).padding(.horizontal, 24).frame(height: 50).background(LinearGradient(colors: [.rose, .red], startPoint: .leading, endPoint: .trailing), in: Capsule())
    }
}

@MainActor func collectionButtons(_ show: Series, _ library: Shelf) -> some View {
    let saved = library.data.saved.contains { $0.id == show.id }
    let later = library.data.later.contains { $0.id == show.id }
    return HStack {
        RoundAction(symbol: later ? "checkmark" : "plus", title: "待看", selected: later) { library.toggle(show, \.later) }
        RoundAction(symbol: saved ? "heart.fill" : "heart", title: "收藏", selected: saved) { library.toggle(show, \.saved) }
    }
}