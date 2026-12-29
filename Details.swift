import SwiftUI

private struct DetailScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct SiteGroup: Identifiable {
    let site: Site
    var lines: [Line]
    var id: String { site.id }
}

private func displayedSeason(_ show: Series) -> Int {
    let base = show.title.baseTitle
    if let tail = base.capture("(?:^|[^0-9])([0-9]{1,2}|[一二两三四五六七八九十]{1,2})$"),
       let value = Int(tail) ?? String.numeric(tail), value > 0, value < 100 {
        return value
    }
    return show.season
}

private func catalogMatches(_ candidate: Series, _ target: Series, strictYear: Bool = true) -> Bool {
    let targetKey = target.title.baseTitle.canonical
    let targetFull = target.displayName.canonical
    let candidateKey = candidate.title.baseTitle.canonical
    let candidateFull = candidate.displayName.canonical
    guard !targetKey.isEmpty, !candidateKey.isEmpty else { return false }
    let titleOK = candidateKey == targetKey || candidateFull == targetFull || candidateKey.hasPrefix(targetKey) || targetKey.hasPrefix(candidateKey)
    guard titleOK else { return false }
    let season = displayedSeason(candidate)
    guard season == target.season || candidateFull == targetFull else { return false }
    if !strictYear || target.season > 1 || target.year.isEmpty || candidate.year.isEmpty { return true }
    return candidate.year == target.year
}


/// 线路类型：原画 / 代理 / 代码（解析、转码、HLS 等），用于详情页「源 → 网盘 → 类型」三级选择。
func lineKindName(_ line: Line) -> String {
    let value = line.flag.lowercased()
    if value.contains("原画") || value.contains("original") || value.contains("4k") || value.contains("2160") || value.contains("raw") { return "原画" }
    if value.contains("代理") || value.contains("proxy") { return "代理" }
    if value.contains("代码") || value.contains("code") || value.contains("解析") || value.contains("转码") || value.contains("trans") || value.contains("hls") { return "代码" }
    let quality = line.quality.trimmed
    return quality.isEmpty ? "默认" : quality
}

/// 从猫源备注（如「更新至第12集」「全24集」「12集全」）兜底解析总集数/已更新集数，
/// 当 TMDB 没有匹配到或未配置 TMDB 时，详情页仍能显示片源完整度。
func parseEpisodeProgress(_ raw: String) -> (total: Int?, aired: Int?) {
    let text = raw.replacingOccurrences(of: " ", with: "")
    var total: Int? = nil
    var aired: Int? = nil
    if let m = text.capture("(?:全|共)([0-9]{1,4})集") { total = Int(m) }
    if let m = text.capture("更新至?第?([0-9]{1,4})集") { aired = Int(m) }
    if aired == nil, let m = text.capture("第([0-9]{1,4})集") { aired = Int(m) }
    if let a = aired, let t = total, a > t { total = a }
    if total == nil, let a = aired { total = a }
    if aired == nil, let t = total { aired = t }
    return (total, aired)
}

private struct EpisodeRange: Identifiable {
    let id: Int
    let first: Int
    let last: Int
    var title: String { first == last ? "\(first)" : "\(first)-\(last)" }
}

/// 按真实集号自动分级：以 20 集为一档（1-20、21-40…），档内标题取实际存在的首尾集号。
/// 例如片源从 170 集开始，则第一档自动显示 170-180 / 170-189，绝不会硬套 1-20。
private func episodeRanges(_ episodes: [Episode], unit: Int = 20) -> [EpisodeRange] {
    let numbers = Array(Set(episodes.map(\.number))).sorted()
    guard !numbers.isEmpty else { return [] }
    var buckets: [Int: [Int]] = [:]
    for number in numbers {
        let key = max(0, (number - 1) / max(1, unit))
        buckets[key, default: []].append(number)
    }
    return buckets.keys.sorted().compactMap { key in
        guard let list = buckets[key]?.sorted(), let first = list.first, let last = list.last else { return nil }
        return EpisodeRange(id: key, first: first, last: last)
    }
}

struct Details: View {
    @Environment(\.colorScheme) private var colorScheme
    let seed: Series
    let hits: [Hit]
    let resume: Int?
    @ObservedObject var library: Shelf
    @ObservedObject var cat: Subscription
    let back: () -> Void
    let push: (Page) -> Void
    var heroNS: Namespace.ID? = nil
    var heroID: String? = nil
    @State private var enriched: Series? = nil
    @State private var catMeta = CatMeta()
    @State private var lines: [Line] = []
    @State private var selectedSite = ""
    @State private var selectedLine = ""
    @State private var manualChoice = false
    @State private var loading = true
    @State private var matching = false
    @State private var manualID = ""
    @State private var manualKind: String? = nil
    @State private var issue = ""
    @State private var seriesNumber: Int? = nil
    @State private var reload = 0
    @State private var attempted = false
    @State private var expanded = false
    @State private var rawNames = false
    @State private var showSourcePicker = false
    @State private var episodeJump: Int? = nil
    @State private var activeRange: Int? = nil
    @State private var locateToken = 0
    @State private var heroScroll: CGFloat = 0
    @State private var heroEntered = false
    @AppStorage("disk") var disk = "智能"
    @AppStorage("animDetailParallax") private var detailParallax = true
    @AppStorage("animHero") private var animHero = true

    var show: Series {
        var value = enriched ?? seed
        if value.synopsis.trimmed.isEmpty && !catMeta.synopsis.isEmpty { value.synopsis = catMeta.synopsis }
        if value.year.isEmpty && !catMeta.year.isEmpty { value.year = catMeta.year }
        if value.poster == nil { value.poster = catMeta.poster }
        if (value.remark ?? "").trimmed.isEmpty && !catMeta.remark.isEmpty { value.remark = catMeta.remark }
        let progress = parseEpisodeProgress(catMeta.remark + " " + (value.remark ?? ""))
        if value.airedEpisodes == nil { value.airedEpisodes = progress.aired }
        if value.totalEpisodes == nil { value.totalEpisodes = progress.total }
        if value.seasonEpisodes == nil { value.seasonEpisodes = progress.total }
        if value.castMembers.isEmpty && !catMeta.actors.isEmpty {
            value.cast = catMeta.actors.map { CastMember(id: "name:\($0)", name: $0, role: "演员") }
        }
        if value.directorNames.isEmpty && !catMeta.directors.isEmpty { value.directors = catMeta.directors }
        return value
    }
    var watch: Watch? {
        library.recent(show) ?? library.recent(seed)
            ?? library.data.recent.first { $0.show.title.baseTitle.canonical == show.title.baseTitle.canonical && $0.show.year == show.year }
    }
    var episodes: [Episode] { playableEpisodes(show, lines) }
    var season: Int { seriesNumber ?? seed.season }
    var identity: String { "\(seed.title)|\(seed.year)" }
    var sourceKey: String { "\(season)-\(cat.port ?? 0)-\(reload)-\(library.token.hashValue)-\(library.data.disabled.hashValue)-\(disk)" }

    var siteGroups: [SiteGroup] {
        var groups: [SiteGroup] = []
        for line in lines {
            if let index = groups.firstIndex(where: { $0.site.id == line.site.id }) {
                groups[index].lines.append(line)
            } else {
                groups.append(SiteGroup(site: line.site, lines: [line]))
            }
        }
        return groups
    }
    var selectedGroup: SiteGroup? {
        siteGroups.first { $0.site.id == selectedSite } ?? siteGroups.first
    }
    var siteLines: [Line] {
        (selectedGroup?.lines ?? []).sorted { lineScore($0) > lineScore($1) }
    }
    var currentLine: Line? {
        siteLines.first { $0.id == selectedLine } ?? siteLines.first
    }
    var siteEpisodes: [Episode] {
        let numbers = Set(siteLines.flatMap { $0.items.keys })
        guard !numbers.isEmpty else { return [] }
        return episodes.filter { numbers.contains($0.number) }
    }
    var displayEpisodes: [Episode] {
        let base = siteEpisodes.isEmpty ? episodes : siteEpisodes
        guard rawNames else { return base }
        return base.map { ep in
            guard let raw = currentLine?.labels[ep.number] ?? siteLines.compactMap({ $0.labels[ep.number] }).first,
                  !raw.trimmed.isEmpty else { return ep }
            var copy = ep
            copy.title = raw.trimmed
            return copy
        }
    }
    var current: Int {
        let preferred = watch?.episode.number ?? resume ?? episodes.first?.number ?? 1
        if !siteEpisodes.isEmpty && !siteEpisodes.contains(where: { $0.number == preferred }) {
            return siteEpisodes.first?.number ?? preferred
        }
        return preferred
    }
    var officialURL: URL? { Metadata.officialLink(show) }
    var doubanURL: URL? { Metadata.doubanLink(show) }
    var metaValues: [String] {
        var values: [String] = []
        if !show.year.isEmpty { values.append(show.year) }
        if let area = show.area?.trimmed, !area.isEmpty { values.append(area) }
        if !show.genre.isEmpty { values.append(show.genre) }
        if !show.isMovie {
            if let seriesTotal = show.seriesEpisodes, seriesTotal > 0, seriesTotal != show.totalEpisodes {
                values.append("全剧 \(seriesTotal) 集")
            }
            if let total = show.seasonEpisodes ?? show.totalEpisodes, total > 0 {
                values.append(season > 1 ? "本季 \(total) 集" : "全 \(total) 集")
            }
            if let aired = show.airedEpisodes, aired > 0 {
                let total = show.seasonEpisodes ?? show.totalEpisodes ?? 0
                if total > 0 && aired >= total { values.append("已更新完结") }
                else { values.append("更新至 \(aired) 集") }
            }
        }
        if let remark = show.remark?.trimmed, !remark.isEmpty { values.append(remark) }
        if let duration = show.duration?.trimmed, !duration.isEmpty { values.append(duration) }
        if let language = show.language?.trimmed, !language.isEmpty { values.append(language) }
        return values
    }
    var seasonOptions: [Int] {
        let base = show.seasons.isEmpty ? Array(1...max(5, season)) : show.seasons
        return base.contains(season) ? base : ([season] + base).sorted()
    }
    private var rangeList: [EpisodeRange] { episodeRanges(displayEpisodes) }
    private func rangeSelected(_ range: EpisodeRange) -> Bool {
        (activeRange ?? max(0, (current - 1) / 20)) == range.id
    }
    private func jumpToRange(_ range: EpisodeRange) {
        activeRange = range.id
        episodeJump = nil
        DispatchQueue.main.async { episodeJump = range.first }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    heroBanner
                    metaStrip
                    synopsisSection
                    scoreStrip
                    episodesSection.id("episodes")
                    castSection
                    linksRow
                }
                .padding(.bottom, 60)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: DetailScrollOffsetKey.self, value: proxy.frame(in: .named("detailScroll")).minY)
                })
            }
            .coordinateSpace(name: "detailScroll")
            .ignoresSafeArea(edges: .top)
            .onPreferenceChange(DetailScrollOffsetKey.self) { value in
                if abs(value - heroScroll) > 0.4 { heroScroll = value }
            }
            .onChange(of: locateToken) { _, _ in
                // 「定位」只把页面滚到剧集区并把当前播放集靠左摆出来，不触发播放。
                withAnimation(.snappy) { proxy.scrollTo("episodes", anchor: .top) }
            }
        }
        .overlay(alignment: .top) { topBar }
        .onAppear {
            guard animHero, !heroEntered else { return }
            withAnimation(.smooth(duration: 0.45)) { heroEntered = true }
        }
        .task(id: sourceKey) { await load() }
        .sheet(isPresented: $showSourcePicker) {
            SourcePickerSheet(groups: siteGroups, currentSite: selectedSite, currentLine: selectedLine) { siteID, line in
                withAnimation(.snappy) {
                    manualChoice = true
                    selectedSite = siteID
                    selectedLine = line.id
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $matching) {
            TMDBMatchSheet(initial: show.title, token: library.token) { picked in
                guard let id = picked.tmdb else { return }
                library.data.matches[identity] = id
                manualKind = picked.kind
                manualID = "\(id)"
                library.persist()
                issue = ""
                reload += 1
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            RoundAction(symbol: "chevron.left", title: "返回", action: back)
            Spacer(minLength: 8)
            Button { showSourcePicker = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: currentLine == nil ? "slider.horizontal.3" : "play.rectangle.on.rectangle")
                        .font(.system(size: 13, weight: .bold))
                    Text(sourceButtonTitle).font(.system(size: 13, weight: .bold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.7)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13).frame(height: 42)
                .background(Color.black.opacity(0.42), in: Capsule())
                .overlay(Capsule().stroke(Color.rose.opacity(currentLine == nil ? 0.35 : 0.72), lineWidth: 1))
            }.buttonStyle(Press())
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .background(Color.wine.opacity(topBarOpacity).ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.hairline).frame(height: 0.6).opacity(topBarOpacity)
        }
    }
    private var topBarOpacity: Double {
        guard detailParallax else { return 0 }
        return Double(min(1, max(0, (-heroScroll - 24) / 100)))
    }
    private var sourceButtonTitle: String {
        guard let line = currentLine else { return "选择源" }
        return "\(line.site.name) · \(line.drive) · \(lineKindName(line))"
    }
    private var heroBanner: some View {
        let width = UIScreen.main.bounds.width
        let height = max(510, min(620, UIScreen.main.bounds.height * 0.60))
        return ZStack(alignment: .bottom) {
            // 全屏铺满：直接用 2:3 海报铺满整块头图（没有海报才退回背景图），不再缩成小框加白边。
            // 2:3 海报和这块竖长头图比例接近，人物完整不会被裁成只露头发/胳膊。
            heroPoster(width: width, height: height)
            LinearGradient(stops: colorScheme == .light ? [
                .init(color: .black.opacity(0.26), location: 0),
                .init(color: .clear, location: 0.22),
                .init(color: .black.opacity(0.12), location: 0.46),
                .init(color: .wine.opacity(0.90), location: 0.64),
                .init(color: .wine, location: 0.82),
                .init(color: .wine, location: 1)
            ] : [
                .init(color: .black.opacity(0.30), location: 0),
                .init(color: .clear, location: 0.24),
                .init(color: .black.opacity(0.22), location: 0.54),
                .init(color: .wine.opacity(0.86), location: 0.82),
                .init(color: .wine, location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
            VStack(spacing: 10) {
                Artwork(url: show.logo, wordmark: show.displayName)
                    .frame(width: min(310, width * 0.74), height: 112)
                    .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
                heroMetaLine
                HStack(spacing: 10) {
                    Button { start(current) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill").font(.system(size: 16, weight: .bold))
                            Text(primaryButtonTitle).font(.system(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.78)
                            if !resumeClock.isEmpty {
                                Text(resumeClock).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.62)).monospacedDigit().lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 16).frame(height: 50)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(.white)
                        .background(Color.rose.opacity(0.88), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
                    }.buttonStyle(Press()).disabled(lines.isEmpty).opacity(lines.isEmpty ? 0.5 : 1).frame(maxWidth: .infinity)
                    Button { locateCurrent() } label: {
                        Image(systemName: "scope").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.34), in: Circle())
                            .overlay(Circle().stroke(Color.rose.opacity(0.6), lineWidth: 1))
                    }.buttonStyle(Press()).accessibilityLabel("定位到当前播放集")
                    collectionButtons(show, library)
                }.padding(.top, 2)
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
        .frame(width: width, height: height)
        .clipped()
    }
    @ViewBuilder private func heroPoster(width: CGFloat, height: CGFloat) -> some View {
        let pull = detailParallax ? max(0, heroScroll) : 0
        let lag = detailParallax ? -min(0, heroScroll) * 0.22 : 0
        let base = Artwork(url: show.poster ?? show.backdrop, fallback: show.backdrop)
            .frame(width: width, height: height)
            .scaleEffect(detailParallax ? 1 + min(pull / 900, 0.14) : 1, anchor: .bottom)
            .offset(y: lag)
            .clipped()
        if animHero, let ns = heroNS, let id = heroID {
            base.matchedGeometryEffect(id: id, in: ns)
        } else {
            base
                .scaleEffect(animHero && !heroEntered ? 1.06 : 1, anchor: .center)
                .opacity(animHero && !heroEntered ? 0.86 : 1)
        }
    }
    private func locateCurrent() {
        // 只定位不播放：滚到剧集区，并让分集条把当前播放集摆到最左边。
        locateToken += 1
    }
    private var heroMetaLine: some View {
        let parts = [show.year, show.area ?? "", show.genre].filter { !$0.trimmed.isEmpty }
        return HStack(spacing: 8) {
            if !parts.isEmpty {
                Text(parts.joined(separator: " · ")).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.86)).lineLimit(1)
            }
            if let remark = show.remark?.trimmed, !remark.isEmpty {
                Text(remark).font(.system(size: 12, weight: .bold)).foregroundStyle(Color.ink.opacity(0.92))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                    .lineLimit(1)
            }
        }.shadow(color: .black.opacity(0.5), radius: 4, y: 1)
    }
    private var primaryButtonTitle: String {
        // 「立即播放 / 继续播放」永远带当前集数，配合右侧进度时间，一眼知道在播第几集、播到哪。
        let code = "第\(current)集"
        return watch != nil ? "继续播放 \(code)" : "立即播放 \(code)"
    }
    private var resumeClock: String {
        let seconds = watch?.episode.number == current ? (watch?.seconds ?? 0) : library.position(show, current)
        return seconds > 1 ? clockTime(seconds) : ""
    }
    private func clockTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60) }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
    private var metaStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !show.isMovie {
                    if let seriesTotal = show.seriesEpisodes, seriesTotal > 0, seriesTotal != show.totalEpisodes {
                        InfoChip(text: "全剧 \(seriesTotal) 集")
                    }
                    if let total = show.seasonEpisodes ?? show.totalEpisodes, total > 0 {
                        InfoChip(text: "全 \(total) 集", tint: Color.rose.opacity(0.24))
                    }
                    if let aired = show.airedEpisodes, aired > 0 {
                        let total = show.seasonEpisodes ?? show.totalEpisodes ?? 0
                        InfoChip(text: total > 0 && aired >= total ? "已完结" : "更新至 \(aired) 集", tint: Color.orange.opacity(0.22))
                    }
                    if !displayEpisodes.isEmpty {
                        InfoChip(text: "当前源 \(displayEpisodes.count) 集", tint: Color.green.opacity(0.18))
                    }
                }
                if let line = currentLine {
                    InfoChip(text: "\(line.drive) · \(lineKindName(line))", tint: Color.blue.opacity(0.22))
                    if let info = line.infos[current] {
                        if let quality = info.quality, !quality.isEmpty { InfoChip(text: quality) }
                        if let size = info.size, !size.isEmpty { InfoChip(text: size) }
                        ForEach(info.tags.filter { !["4K", "1080P", "720P"].contains($0) }.prefix(4), id: \.self) { InfoChip(text: $0) }
                    }
                }
                if let duration = show.duration?.trimmed, !duration.isEmpty { InfoChip(text: duration) }
            }.padding(.horizontal, 20).padding(.vertical, 2)
        }
    }
    private var scoreStrip: some View {
        HStack(spacing: 14) {
            if !show.douban.isEmpty {
                HStack(spacing: 6) {
                    Text("豆").font(.caption.bold()).padding(.horizontal, 5).padding(.vertical, 3)
                        .background(Color.yellow, in: RoundedRectangle(cornerRadius: 5)).foregroundStyle(.black)
                    Text(show.douban).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.gold)
                }
            }
            if !show.rating.isEmpty {
                HStack(spacing: 6) {
                    Text("TMDB").font(.caption2.bold()).foregroundStyle(.mint).padding(.horizontal, 5).padding(.vertical, 3)
                        .background(Color.teal.opacity(0.32), in: RoundedRectangle(cornerRadius: 5))
                    Text(show.rating).font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.ink)
                }
            }
            Spacer(minLength: 0)
            if !displayEpisodes.isEmpty {
                Text("TMDB 剧集 \(displayEpisodes.count) 集").font(.caption.bold()).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 20)
    }

    private var banner: some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(url: show.backdrop ?? show.poster, fallback: show.poster)
            LinearGradient(colors: [.black.opacity(0.32), .clear, .wine], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                Artwork(url: show.logo, wordmark: show.displayName).frame(width: 240, height: 72).shadow(radius: 6)
                Ratings(show: show)
            }.padding(.horizontal, 20).padding(.bottom, 8)
        }.frame(height: 360)
    }

    private var metaChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(metaValues.enumerated()), id: \.offset) { _, value in
                    InfoChip(text: value)
                }
            }.padding(.horizontal, 20)
        }
    }

    @ViewBuilder private var synopsisSection: some View {
        if !show.synopsis.trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(show.synopsis).font(.subheadline).lineSpacing(5).foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 4).multilineTextAlignment(.leading)
                if show.synopsis.count > 70 {
                    Button(expanded ? "收起简介" : "展开全部") { withAnimation(.smooth) { expanded.toggle() } }
                        .font(.footnote.bold()).foregroundStyle(Color.rose)
                }
            }.padding(.horizontal, 20)
        }
    }

    private var actionRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { start(current) } label: {
                    Label(watch?.episode.number == current ? "续播 \(show.episode(current).code)" : "立即播放", systemImage: "play.fill")
                        .frame(maxWidth: .infinity).primaryStyle()
                }.disabled(lines.isEmpty).opacity(lines.isEmpty ? 0.5 : 1)
                collectionButtons(show, library)
            }
            if let line = currentLine {
                Text("已选：\(line.site.name) · \(line.flag.isEmpty ? line.drive : line.flag) · \(line.items.count) 集")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !loading {
                Text("请先选择源和播放线路").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 20)
    }

    @ViewBuilder private var linksRow: some View {
        if officialURL != nil || doubanURL != nil {
            HStack(spacing: 10) {
                if let url = officialURL {
                    Link(destination: url) { externalLabel("TMDB 官网条目", "safari") }
                }
                if let url = doubanURL {
                    Link(destination: url) { externalLabel("豆瓣条目", "book.closed.fill") }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 20)
        }
    }
    private func externalLabel(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.footnote.bold()).foregroundStyle(Color.ink)
            .padding(.horizontal, 12).frame(height: 38).panel(14)
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("选择源").font(.title3.bold())
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("刷新") { reload += 1 }
                Button("网盘") { push(.drives) }
                Button("管理") { push(.subscription) }
            }.padding(.horizontal, 20)
            if !siteGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(siteGroups) { group in
                            SquareSourceCard(title: group.site.name,
                                             subtitle: "\(group.lines.count) 条线路",
                                             image: group.lines.first?.art ?? show.poster,
                                             fallback: show.poster,
                                             symbol: "square.stack.3d.up.fill",
                                             selected: selectedGroup?.site.id == group.site.id,
                                             size: 102) { chooseSite(group) }
                        }
                    }.padding(.horizontal, 20).padding(.vertical, 3)
                }
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("选择播放线路").font(.subheadline.bold())
                        Spacer()
                        if let group = selectedGroup {
                            Text(group.site.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.padding(.horizontal, 20)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(siteLines) { line in
                                SquareSourceCard(title: line.flag.isEmpty ? line.drive : line.flag,
                                                 subtitle: "\(line.items.count) 集 · \(line.quality.isEmpty ? "自动" : line.quality)",
                                                 image: line.art ?? show.poster,
                                                 fallback: show.poster,
                                                 symbol: driveSymbol(line.drive),
                                                 selected: currentLine?.id == line.id,
                                                 size: 86) { chooseLine(line) }
                            }
                        }.padding(.horizontal, 20).padding(.vertical, 3)
                    }
                }
                currentLineInfo
            } else if !loading {
                Button { push(.subscription) } label: {
                    Label(cat.sites.isEmpty ? "添加猫源订阅" : "未匹配到可播放来源，点击检查站点", systemImage: "rectangle.stack.badge.plus")
                        .padding(22).frame(maxWidth: .infinity, alignment: .leading).panel()
                }.padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder private var currentLineInfo: some View {
        if let line = currentLine {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        InfoChip(text: line.site.name, tint: Color.rose.opacity(0.24))
                        InfoChip(text: line.drive)
                        if !line.flag.isEmpty, line.flag != line.drive { InfoChip(text: line.flag, tint: Color.orange.opacity(0.2)) }
                        if let info = line.infos[current] {
                            if let quality = info.quality, !quality.isEmpty { InfoChip(text: quality, tint: Color.blue.opacity(0.24)) }
                            if let size = info.size, !size.isEmpty { InfoChip(text: size) }
                            ForEach(info.tags.filter { !["4K", "1080P", "720P"].contains($0) }.prefix(5), id: \.self) { tag in
                                InfoChip(text: tag)
                            }
                        }
                    }.padding(.horizontal, 20)
                }
                if let info = line.infos[current], let path = info.path, !path.isEmpty {
                    Text(path).font(.caption2).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal, 20)
                }
            }
        }
    }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("剧集").font(.title3.bold())
                Menu {
                    ForEach(seasonOptions, id: \.self) { value in
                        Button(show.seasonDisplayName(value)) { seriesNumber = value }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(show.seasonDisplayName(season)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.footnote.bold()).padding(.horizontal, 10).frame(height: 32).panel(12)
                }
                Spacer()
                Button { withAnimation(.snappy) { rawNames.toggle() } } label: {
                    Label(rawNames ? "TMDB 集名" : "原盘文件名", systemImage: rawNames ? "sparkles.tv" : "folder")
                        .font(.caption.bold())
                        .padding(.horizontal, 10).frame(height: 32)
                        .panel(12, selected: rawNames)
                }.buttonStyle(Press())
                Button("匹配 TMDB") { matching = true }
            }.padding(.horizontal, 20)
            if !displayEpisodes.isEmpty || rawNames {
                HStack(spacing: 7) {
                    if !displayEpisodes.isEmpty {
                        Text("片源 \(displayEpisodes.count) 集").font(.caption).foregroundStyle(.secondary)
                    }
                    if let total = show.seasonEpisodes ?? show.totalEpisodes, total > 0, !displayEpisodes.isEmpty {
                        if displayEpisodes.count >= total {
                            Text("片源完整").font(.caption2.bold()).foregroundStyle(Color.green)
                                .padding(.horizontal, 7).padding(.vertical, 3).background(Color.green.opacity(0.16), in: Capsule())
                        } else {
                            Text("尚缺 \(total - displayEpisodes.count) 集").font(.caption2.bold()).foregroundStyle(Color.orange)
                                .padding(.horizontal, 7).padding(.vertical, 3).background(Color.orange.opacity(0.16), in: Capsule())
                        }
                    }
                    Spacer(minLength: 0)
                    if rawNames {
                        Text("当前显示原盘文件名，可逐集核对").font(.caption2).foregroundStyle(Color.rose).lineLimit(1)
                    }
                }.padding(.horizontal, 20)
            }
            if rangeList.count > 1 {
                // 自动分级：按真实集号每 20 集一档（1-20、21-40…；若从 170 开始则显示 170-180 等实际区间），点一下直接定位。
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(rangeList) { range in
                            Button { jumpToRange(range) } label: {
                                Text(range.title)
                                    .font(.system(size: 12, weight: .bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 11).frame(height: 30)
                                    .panel(12, selected: rangeSelected(range))
                            }.buttonStyle(Press())
                        }
                    }.padding(.horizontal, 20).padding(.vertical, 2)
                }
            }
            if !issue.isEmpty { Text(issue).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 20) }
            if !displayEpisodes.isEmpty {
                EpisodeRail(show: show, episodes: displayEpisodes, selected: current, progress: watch?.fraction ?? 0, jump: episodeJump, locate: locateToken, action: start)
            } else if loading {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("正在同时匹配\(show.seasonDisplayName(season)) TMDB 影视信息与对应片源…").font(.footnote).foregroundStyle(.secondary) }
                    .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder private var castSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("演职员").font(.title3.bold())
                Spacer()
                if !show.castMembers.isEmpty { Text("\(show.castMembers.count) 位").font(.caption).foregroundStyle(.secondary) }
            }.padding(.horizontal, 20)
            if !show.castMembers.isEmpty {
                CastRail(cast: show.castMembers) { member in push(.person(member)) }
                if !show.directorNames.isEmpty {
                    Text("导演：\(show.directorNames.joined(separator: " / "))").font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }
            } else if loading {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("正在刮削演员与简介…").font(.footnote).foregroundStyle(.secondary) }
                    .padding(.horizontal, 20)
            } else {
                Text("暂未刮削到演员资料，可点「刷新」或「匹配 TMDB」补充。").font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            }
        }
    }

    private func driveSymbol(_ drive: String) -> String {
        switch drive {
        case "百度": return "cloud.fill"
        case "夸克": return "bolt.fill"
        case "UC": return "globe"
        case "阿里": return "externaldrive.fill"
        case "直连": return "link"
        case "115", "123": return "folder.fill"
        default: return "link"
        }
    }
    private func lineScore(_ line: Line) -> Int {
        (line.id == watch?.source ? 20 : 0) + (disk != "智能" && line.drive == disk ? 10 : 0) + (line.quality == "4K" ? 4 : 0)
    }
    private func defaultLine(_ groupLines: [Line], prefer: String?) -> Line? {
        if let prefer, let match = groupLines.first(where: { $0.id == prefer }) { return match }
        if disk != "智能", let match = groupLines.first(where: { $0.drive == disk }) { return match }
        return groupLines.sorted { lineScore($0) > lineScore($1) }.first ?? groupLines.first
    }
    private func reconcileSelection(prefer: String? = nil) {
        if !manualChoice, let preferred = prefer,
           let line = lines.first(where: { $0.id == preferred }),
           let group = siteGroups.first(where: { $0.site.id == line.site.id }) {
            selectedSite = group.site.id
            selectedLine = line.id
            return
        }
        if let group = siteGroups.first(where: { $0.site.id == selectedSite }) {
            let sorted = group.lines.sorted { lineScore($0) > lineScore($1) }
            if !sorted.contains(where: { $0.id == selectedLine }) {
                selectedLine = defaultLine(sorted, prefer: prefer)?.id ?? ""
            }
            return
        }
        guard let group = siteGroups.first else { selectedSite = ""; selectedLine = ""; return }
        selectedSite = group.site.id
        selectedLine = defaultLine(group.lines.sorted { lineScore($0) > lineScore($1) }, prefer: prefer)?.id ?? ""
    }
    private func chooseSite(_ group: SiteGroup) {
        let sorted = group.lines.sorted { lineScore($0) > lineScore($1) }
        withAnimation(.snappy) {
            manualChoice = true
            selectedSite = group.site.id
            selectedLine = defaultLine(sorted, prefer: nil)?.id ?? ""
        }
    }
    private func chooseLine(_ line: Line) {
        withAnimation(.snappy) {
            manualChoice = true
            selectedSite = line.site.id
            selectedLine = line.id
        }
    }
    private func mergeMeta(_ meta: CatMeta) {
        if catMeta.actors.isEmpty && !meta.actors.isEmpty { catMeta.actors = meta.actors }
        if catMeta.directors.isEmpty && !meta.directors.isEmpty { catMeta.directors = meta.directors }
        if catMeta.synopsis.isEmpty && !meta.synopsis.isEmpty { catMeta.synopsis = meta.synopsis }
        if catMeta.year.isEmpty && !meta.year.isEmpty { catMeta.year = meta.year }
        if catMeta.remark.isEmpty && !meta.remark.isEmpty { catMeta.remark = meta.remark }
        if catMeta.poster == nil { catMeta.poster = meta.poster }
    }

    func start(_ number: Int) {
        let candidates = siteLines.isEmpty ? lines : siteLines
        guard let line = candidates.first(where: { $0.id == selectedLine && $0.items[number] != nil })
                ?? candidates.first(where: { $0.items[number] != nil })
                ?? lines.first(where: { $0.items[number] != nil }) else {
            library.error = "当前源没有第 \(number) 集的可用线路，请换源或换线路。"
            return
        }
        selectedSite = line.site.id
        selectedLine = line.id
        let session = PlaybackSession(show: show, lines: siteLines.isEmpty ? lines : orderedLines(selectedSite), start: number, preferred: line.id)
        attempted = true
        library.begin(session)
    }
    private func orderedLines(_ siteID: String) -> [Line] {
        let first = lines.filter { $0.site.id == siteID }
        let rest = lines.filter { $0.site.id != siteID }
        return first + rest
    }

    @MainActor func load() async {
        let previous = enriched ?? seed
        var target = seed
        if target.season != season { target.episodes = [] }
        target.season = season
        if let matched = library.data.matches[identity] {
            target.tmdb = matched
        } else if target.tmdb == nil {
            target.tmdb = previous.tmdb
        }
        if let manualKind { target.kind = manualKind }
        // 切季时保留已抓到的季名、海报与影人信息，避免菜单闪回「第 N 季」或整页空白；新季数据回来后再覆盖。
        if target.seasonNames == nil { target.seasonNames = previous.seasonNames }
        if target.seasons.isEmpty { target.seasons = previous.seasons }
        if target.poster == nil { target.poster = previous.poster }
        if target.backdrop == nil { target.backdrop = previous.backdrop }
        if target.logo == nil { target.logo = previous.logo }
        if target.cast == nil { target.cast = previous.cast }
        if target.directors == nil { target.directors = previous.directors }
        if target.synopsis.trimmed.isEmpty { target.synopsis = previous.synopsis }
        if target.rating.isEmpty { target.rating = previous.rating }
        if target.genre.isEmpty { target.genre = previous.genre }
        if target.year.isEmpty { target.year = previous.year }
        if target.kind == nil { target.kind = previous.kind }
        let preferredSource = library.recent(target)?.source
        loading = true
        manualChoice = false
        lines = []
        selectedSite = ""
        selectedLine = ""
        issue = ""
        expanded = false
        catMeta = CatMeta()
        enriched = target
        episodeJump = nil
        activeRange = nil
        // 选季一站式：先用 TMDB 匹配对应季的剧名/简介/演员/分集剧照，再用匹配后的影视信息去搜对应季片源。
        let resolved = await scrape(target) ?? target
        guard !Task.isCancelled else { return }
        await sources(resolved)
        guard !Task.isCancelled else { return }
        loading = false
        reconcileSelection(prefer: preferredSource)
        // 从观看历史进入只恢复集数与进度，不自动起播；用户手动点「继续播放」才播放。
    }

    private func chineseSeason(_ value: Int) -> String {
        let digits = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        if value >= 1, value <= digits.count { return digits[value - 1] }
        return String(value)
    }
    private func sourceQueries(_ target: Series) -> [String] {
        let base = target.title.baseTitle.trimmed
        var queries: [String] = []
        if target.season > 1 {
            let cn = chineseSeason(target.season)
            queries.append(target.displayName)
            queries.append("\(base) 第\(cn)季")
            queries.append("\(base)第\(cn)季")
            queries.append("\(base)\(target.season)")
            queries.append(base)
        } else {
            queries.append(target.title)
            queries.append(base)
            queries.append(target.displayName)
        }
        var seen = Set<String>()
        return queries.filter { !$0.trimmed.isEmpty && seen.insert($0.trimmed.canonical).inserted }.prefix(5).map { $0 }
    }

    @MainActor func scrape(_ target: Series) async -> Series? {
        do {
            let value = try await Metadata(token: library.token).enrich(target)
            guard !Task.isCancelled else { return nil }
            enriched = value
            if value.tmdb == nil, !library.token.trimmed.isEmpty, issue.isEmpty {
                issue = "未自动匹配到 TMDB，可点右上角「匹配」手动选择。"
            }
            // 进页即整批预热：海报/背景/LOGO、TMDB 逐集剧照（没有剧照的集回退统一背景图）、演员头像一起排队。
            let avatars = value.castMembers.map(\.avatar)
            let stills = Array(value.episodes.compactMap(\.still).prefix(40))
            Task(priority: .utility) {
                await ImagePool.shared.warm([value.poster, value.backdrop, value.logo] + stills + avatars, limit: 90, concurrency: 10)
            }
            return value
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
            return nil
        }
    }

    @MainActor func sources(_ target: Series) async {
        guard let api = cat.api else { return }
        let enabled = cat.sites.filter { !library.data.disabled.contains($0.id) && !$0.name.contains("配置") && !$0.api.contains("baseset") }
        let initial = hits.filter { enabled.contains($0.site) && $0.show.season == target.season }
        let other = enabled.filter { site in !initial.contains { $0.site == site } }
        let preferredSource = library.recent(target)?.source
        let queries = sourceQueries(target)
        await withTaskGroup(of: CatDetail.self) { group in
            var jobs: [(Site, Hit?)] = initial.map { ($0.site, Optional($0)) }
            jobs.append(contentsOf: other.map { ($0, nil) })
            var iterator = jobs.makeIterator()
            func enqueue(_ site: Site, _ hit: Hit?) {
                group.addTask {
                    do {
                        let matched: Hit
                        if let hit {
                            matched = hit
                        } else {
                            var choice: Hit?
                            for query in queries {
                                let results = try await api.search(site, query)
                                if let found = results.first(where: { catalogMatches($0.show, target, strictYear: true) })
                                    ?? results.first(where: { catalogMatches($0.show, target, strictYear: false) }) {
                                    choice = found
                                    break
                                }
                            }
                            guard let choice else { return CatDetail(lines: [], meta: CatMeta()) }
                            matched = choice
                        }
                        return try await api.detailInfo(matched, season: target.season)
                    } catch { return CatDetail(lines: [], meta: CatMeta()) }
                }
            }
            for _ in 0..<6 { if let job = iterator.next() { enqueue(job.0, job.1) } }
            for await detail in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if !detail.lines.isEmpty {
                    mergeMeta(detail.meta)
                    var seen = Set(lines.map(\.id))
                    let extra = detail.lines.filter { seen.insert($0.id).inserted }
                    lines.append(contentsOf: extra)
                    lines.sort { lineScore($0) > lineScore($1) }
                    reconcileSelection(prefer: preferredSource)
                }
                if let job = iterator.next() { enqueue(job.0, job.1) }
            }
        }
    }
}

private struct SourceDriveBucket: Identifiable {
    let id: String
    let lines: [Line]
    var episodes: Int { Set(lines.flatMap { $0.items.keys }).count }
}
private struct SourceKindBucket: Identifiable {
    let id: String
    let lines: [Line]
    var episodes: Int { Set(lines.flatMap { $0.items.keys }).count }
}

/// 右上角「选源」面板：先选源（显示该源总集数）→ 再选网盘（夸克/百度/UC…）→ 最后选原画/代码/代理。
struct SourcePickerSheet: View {
    let groups: [SiteGroup]
    let currentSite: String
    let currentLine: String
    let choose: (String, Line) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var siteID = ""
    @State private var drive = ""

    private var currentGroup: SiteGroup? { groups.first { $0.site.id == siteID } }
    private var drives: [SourceDriveBucket] {
        guard let group = currentGroup else { return [] }
        var order: [String] = []
        var map: [String: [Line]] = [:]
        for line in group.lines {
            if map[line.drive] == nil { order.append(line.drive) }
            map[line.drive, default: []].append(line)
        }
        let preferOrder = ["夸克", "百度", "UC", "阿里", "115", "123", "直连"]
        return order.sorted { a, b in
            let ia = preferOrder.firstIndex(of: a) ?? 99, ib = preferOrder.firstIndex(of: b) ?? 99
            return ia < ib
        }.map { SourceDriveBucket(id: $0, lines: map[$0] ?? []) }
    }
    private var kinds: [SourceKindBucket] {
        guard let driveLines = drives.first(where: { $0.id == drive })?.lines else { return [] }
        var order: [String] = []
        var map: [String: [Line]] = [:]
        for line in driveLines {
            let kind = lineKindName(line)
            if map[kind] == nil { order.append(kind) }
            map[kind, default: []].append(line)
        }
        let priority = ["原画", "代理", "代码", "默认"]
        return order.sorted { a, b in
            let ia = priority.firstIndex(of: a) ?? 99, ib = priority.firstIndex(of: b) ?? 99
            return ia < ib
        }.map { SourceKindBucket(id: $0, lines: map[$0] ?? []) }
    }
    private func episodes(_ lines: [Line]) -> Int { Set(lines.flatMap { $0.items.keys }).count }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("选择播放源").font(.title2.bold())
                        Text("先选源 → 再选网盘 → 再选原画 / 代码 / 代理").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("关闭") { dismiss() }.font(.footnote.bold()).foregroundStyle(Color.rose)
                        .padding(.horizontal, 14).frame(height: 34).panel(12).buttonStyle(Press())
                }
                stepTitle("① 选择源", "每个源可播集数已标清")
                if groups.isEmpty {
                    Text("正在加载源…").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 10)], spacing: 10) {
                        ForEach(groups) { group in
                            let count = episodes(group.lines)
                            let selected = siteID == group.site.id
                            Button {
                                withAnimation(.snappy) {
                                    siteID = group.site.id
                                    drive = ""
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "square.stack.3d.up.fill")
                                            .font(.system(size: 12, weight: .bold)).foregroundStyle(selected ? Color.rose : Color.ink.opacity(0.64))
                                        Text(group.site.name).font(.system(size: 14, weight: .bold)).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    Text("\(count) 集 · \(group.lines.count) 条线路").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.62))
                                }
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .panel(14, selected: selected)
                            }.buttonStyle(Press())
                        }
                    }
                }
                if let group = currentGroup {
                    Divider().overlay(Color.hairline)
                    stepTitle("② 选择网盘", "\(group.site.name) · 共 \(episodes(group.lines)) 集")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                        ForEach(drives) { bucket in
                            let selected = drive == bucket.id
                            Button {
                                withAnimation(.snappy) { drive = bucket.id }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 5) {
                                        Image(systemName: drivePickerSymbol(bucket.id)).font(.system(size: 12, weight: .bold))
                                        Text(bucket.id).font(.system(size: 14, weight: .bold)).lineLimit(1)
                                        Spacer(minLength: 0)
                                        if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.rose) }
                                    }
                                    Text("\(bucket.episodes) 集 · \(bucket.lines.count) 条").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.62))
                                }
                                .padding(11).frame(maxWidth: .infinity, alignment: .leading)
                                .panel(13, selected: selected)
                            }.buttonStyle(Press())
                        }
                    }
                    if !drive.isEmpty {
                        Divider().overlay(Color.hairline)
                        stepTitle("③ 选择线路类型", "\(drive) · \(kinds.reduce(0) { $0 + $1.episodes }) 集")
                        VStack(spacing: 8) {
                            ForEach(kinds) { bucket in
                                let line = bucket.lines.max { ($0.items.count) < ($1.items.count) } ?? bucket.lines[0]
                                let selected = line.id == currentLine
                                Button {
                                    choose(siteID, line)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: kindSymbol(bucket.id)).font(.system(size: 14, weight: .bold)).frame(width: 28)
                                            .foregroundStyle(selected ? Color.rose : Color.ink.opacity(0.82))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(bucket.id).font(.system(size: 15, weight: .bold))
                                            Text("\(line.flag.isEmpty ? line.drive : line.flag)\(line.quality.isEmpty ? "" : " · \(line.quality)")").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.ink.opacity(0.6)).lineLimit(1)
                                        }
                                        Spacer(minLength: 6)
                                        Text("\(bucket.episodes) 集").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.ink.opacity(0.72))
                                        Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(selected ? Color.rose : Color.ink.opacity(0.42))
                                    }
                                    .padding(.horizontal, 14).frame(height: 54)
                                    .panel(14, selected: selected)
                                }.buttonStyle(Press())
                            }
                        }
                    }
                }
                Text("选择完成后，详情页下方只展示 TMDB 刮削的干净分集信息；每个线路实际可播集数与是否缺集以列表为准。")
                    .font(.caption2).foregroundStyle(.secondary).lineSpacing(2).padding(.top, 2)
            }.padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 36)
        }
        .background(LinearGradient(colors: [.wine, Color.canvasDeep], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .onAppear {
            if siteID.isEmpty { siteID = currentSite.isEmpty ? (groups.first?.site.id ?? "") : currentSite }
            if drive.isEmpty, let line = groups.flatMap({ $0.lines }).first(where: { $0.id == currentLine }) {
                drive = line.drive
            }
        }
    }
    private func stepTitle(_ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
    }
    private func drivePickerSymbol(_ drive: String) -> String {
        switch drive {
        case "百度": return "cloud.fill"
        case "夸克": return "bolt.fill"
        case "UC": return "globe"
        case "阿里": return "externaldrive.fill"
        case "直连": return "link"
        default: return "folder.fill"
        }
    }
    private func kindSymbol(_ kind: String) -> String {
        switch kind {
        case "原画": return "sparkles.tv"
        case "代理": return "arrow.triangle.2.circlepath"
        case "代码": return "chevron.left.forwardslash.chevron.right"
        default: return "play.rectangle.fill"
        }
    }
}
/// 详情页「匹配 TMDB」：支持直接输入剧名搜索候选、点选海报重新刮削，也可手动填数字 ID。
private struct TMDBMatchSheet: View {
    let initial: String
    let token: String
    let picked: (Series) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var manualID = ""
    @State private var results: [Series] = []
    @State private var busy = false
    @State private var error = ""
    @State private var searched = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("匹配 TMDB").font(.title2.bold())
                        Text("输入剧名搜索，点选正确海报后重新刮削本剧").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("关闭") { dismiss() }.font(.footnote.bold()).foregroundStyle(Color.rose)
                        .padding(.horizontal, 14).frame(height: 34).panel(12).buttonStyle(Press())
                }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("输入剧名，例如：寻梦环游记", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).onSubmit { Task { await search() } }
                    if !query.isEmpty {
                        Button { query = ""; results = []; searched = false } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                    Button { Task { await search() } } label: {
                        Text(busy ? "搜索中…" : "搜索").font(.footnote.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 32).background(Color.rose, in: Capsule())
                    }.disabled(busy).buttonStyle(Press())
                }
                .padding(.horizontal, 12).frame(height: 46)
                .background(Color.fieldFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if busy { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在搜索 TMDB…").font(.footnote).foregroundStyle(.secondary) } }
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(Color.orange) }
                if results.isEmpty && searched && !busy && error.isEmpty {
                    Text("没有搜到结果。换个更短的关键词，或在下方直接填 TMDB 数字 ID。").font(.footnote).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 12) {
                    ForEach(results) { item in
                        Button {
                            picked(item); dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                                    .overlay(Artwork(url: item.poster ?? item.backdrop))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.ink.opacity(0.08)))
                                Text(item.title).font(.system(size: 13, weight: .bold)).foregroundStyle(Color.ink).lineLimit(2).multilineTextAlignment(.leading)
                                HStack(spacing: 4) {
                                    Text(item.year.isEmpty ? "—" : item.year)
                                    Text((item.kind ?? "tv") == "movie" ? "电影" : "剧集")
                                    if let id = item.tmdb { Text("ID \(id)") }
                                }.font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }.buttonStyle(Press())
                    }
                }
                Divider().overlay(Color.hairline)
                VStack(alignment: .leading, spacing: 7) {
                    Text("也可以直接填 TMDB 数字 ID").font(.caption.bold()).foregroundStyle(Color.ink.opacity(0.68))
                    HStack(spacing: 8) {
                        TextField("例如 354912", text: $manualID).keyboardType(.numberPad)
                            .padding(.horizontal, 12).frame(height: 40).panel(12)
                        Button("按 ID 匹配") {
                            guard let id = Int(manualID.trimmed), id > 0 else { error = "请输入有效的 TMDB 数字 ID"; return }
                            var item = Series(title: "")
                            item.tmdb = id
                            if query.trimmed.isEmpty { item.kind = "tv" }
                            picked(item); dismiss()
                        }.font(.footnote.bold()).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 38)
                            .background(Color.rose, in: Capsule()).buttonStyle(Press())
                    }
                }
                Text("提交后会重新拉取 TMDB 剧名 LOGO、海报、简介、演职员与逐集剧照。").font(.caption2).foregroundStyle(.secondary)
            }.padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 40)
        }
        .background(LinearGradient(colors: [.wine, Color.canvasDeep], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .onAppear { if query.isEmpty { query = initial } }
        .task { if results.isEmpty, !query.trimmed.isEmpty { await search() } }
    }
    @MainActor private func search() async {
        let text = query.trimmed
        guard !text.isEmpty else { error = "请输入剧名"; return }
        busy = true; error = ""; searched = true
        do {
            let list = try await Metadata(token: token).list(text)
            guard !Task.isCancelled else { return }
            results = list.sorted { ($0.rating).localizedStandardCompare($1.rating) == .orderedDescending }
            if results.isEmpty { error = "TMDB 暂时没有匹配到「\(text)」，可换关键词或直接输入数字 ID。" }
        } catch {
            if !Task.isCancelled { self.error = Metadata.describe(error) }
        }
        busy = false
    }
}
