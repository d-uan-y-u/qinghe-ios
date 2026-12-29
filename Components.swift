import SwiftUI
import UIKit

/// 全 App 主题色：玫瑰红 / 青碧蓝 / 紫罗兰 / 琥珀金 / 森野绿 / 珊瑚橙。
final class ThemeStore {
    static let shared = ThemeStore()
    struct Theme: Identifiable {
        let id: String
        let accent: Color
        let wine: Color
        let swatch: [Color]
    }
    static let themes: [Theme] = [
        Theme(id: "玫瑰红", accent: Color(red: 1, green: 0.29, blue: 0.38), wine: Color(red: 0.098, green: 0.059, blue: 0.067),
              swatch: [Color(red: 1, green: 0.29, blue: 0.38), Color(red: 0.55, green: 0.12, blue: 0.22)]),
        Theme(id: "青碧蓝", accent: Color(red: 0.20, green: 0.78, blue: 0.95), wine: Color(red: 0.035, green: 0.08, blue: 0.13),
              swatch: [Color(red: 0.20, green: 0.78, blue: 0.95), Color(red: 0.08, green: 0.32, blue: 0.55)]),
        Theme(id: "紫罗兰", accent: Color(red: 0.68, green: 0.50, blue: 0.98), wine: Color(red: 0.085, green: 0.05, blue: 0.14),
              swatch: [Color(red: 0.68, green: 0.50, blue: 0.98), Color(red: 0.34, green: 0.20, blue: 0.58)]),
        Theme(id: "琥珀金", accent: Color(red: 1.0, green: 0.70, blue: 0.29), wine: Color(red: 0.12, green: 0.07, blue: 0.035),
              swatch: [Color(red: 1.0, green: 0.70, blue: 0.29), Color(red: 0.62, green: 0.32, blue: 0.06)]),
        Theme(id: "森野绿", accent: Color(red: 0.31, green: 0.85, blue: 0.60), wine: Color(red: 0.03, green: 0.09, blue: 0.07),
              swatch: [Color(red: 0.31, green: 0.85, blue: 0.60), Color(red: 0.08, green: 0.40, blue: 0.30)]),
        Theme(id: "珊瑚橙", accent: Color(red: 1.0, green: 0.48, blue: 0.35), wine: Color(red: 0.13, green: 0.055, blue: 0.04),
              swatch: [Color(red: 1.0, green: 0.48, blue: 0.35), Color(red: 0.66, green: 0.20, blue: 0.14)])
    ]
    static var currentName: String {
        let value = UserDefaults.standard.string(forKey: "themeName") ?? "玫瑰红"
        return themes.contains { $0.id == value } ? value : "玫瑰红"
    }
    static var current: Theme { themes.first { $0.id == currentName } ?? themes[0] }
}
/// 界面外观：跟随系统 / 白色 / 深色。默认保留原来的深色，用户可在设置里随时切换。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "白色"
        case .dark: return "深色"
        }
    }
    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 界面动效与手感开关：设置页可分别关闭任意一项，默认保持开启（轮播圆点默认关闭，保持纯海报）。
enum AppMotion {
    static func flag(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? fallback : UserDefaults.standard.bool(forKey: key)
    }
    static var page: Bool { flag("animPage", true) }
    static var hero: Bool { flag("animHero", true) }
    static var detailParallax: Bool { flag("animDetailParallax", true) }
    static var listReveal: Bool { flag("animListReveal", true) }
    static var player: Bool { flag("animPlayer", true) }
    static var subtitleAvoid: Bool { flag("playerSubtitleAvoid", true) }
    static var haptics: Bool { flag("hapticsEnabled", true) }
    static var softShadow: Bool { flag("softCardShadow", true) }
    static var heroDots: Bool { flag("heroDots", false) }
}

enum Haptics {
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard AppMotion.haptics else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
    static func selection() {
        guard AppMotion.haptics else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

extension Color {
    /// 根据系统亮/暗模式自动切换的语义色，供白色界面与深色界面共用一套组件。
    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light })
    }
    static var rose: Color {
        Color(uiColor: UIColor { traits in
            let base = UIColor(ThemeStore.current.accent)
            guard traits.userInterfaceStyle == .light else { return base }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            guard base.getRed(&r, green: &g, blue: &b, alpha: &a) else { return base }
            return UIColor(red: r * 0.82, green: g * 0.82, blue: b * 0.82, alpha: 1)
        })
    }
    /// 页面底色：深色模式是主题深酒红，白色模式是带一点主题色调的暖白纸面。
    static var wine: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(ThemeStore.current.wine) : UIColor(red: 0.972, green: 0.962, blue: 0.972, alpha: 1)
        })
    }
    /// 页面最底部过渡色（原来的 Color(white: 0.04~0.08)）。
    static var canvas: Color { adaptive(UIColor(red: 0.972, green: 0.962, blue: 0.972, alpha: 1), UIColor(white: 0.04, alpha: 1)) }
    static var canvasDeep: Color { adaptive(UIColor(red: 0.925, green: 0.912, blue: 0.93, alpha: 1), UIColor(white: 0.055, alpha: 1)) }
    /// 普通页面上的主文字（原来的 .white → 白色模式自动变深色）。
    static var ink: Color { adaptive(UIColor(red: 0.10, green: 0.09, blue: 0.11, alpha: 1), .white) }
    static var glassBase: Color { adaptive(UIColor.white.withAlphaComponent(0.74), UIColor.black.withAlphaComponent(0.34)) }
    static var glassBaseStrong: Color { adaptive(UIColor.white.withAlphaComponent(0.9), UIColor.black.withAlphaComponent(0.28)) }
    static var glassTop: Color { adaptive(UIColor.white.withAlphaComponent(0.55), UIColor.white.withAlphaComponent(0.13)) }
    static var glassBottom: Color { adaptive(UIColor.white.withAlphaComponent(0.28), UIColor.white.withAlphaComponent(0.05)) }
    static var glassStroke: Color { adaptive(UIColor.black.withAlphaComponent(0.08), UIColor.white.withAlphaComponent(0.14)) }
    static var hairline: Color { adaptive(UIColor.black.withAlphaComponent(0.08), UIColor.white.withAlphaComponent(0.08)) }
    static var fieldFill: Color { adaptive(UIColor.black.withAlphaComponent(0.05), UIColor.white.withAlphaComponent(0.07)) }
    static var gold: Color { adaptive(UIColor(red: 0.78, green: 0.52, blue: 0.02, alpha: 1), UIColor(red: 1.0, green: 0.84, blue: 0.12, alpha: 1)) }
}

/// 轻量半透明样式：不使用毛玻璃 / 原生 Liquid Glass 与悬浮阴影，避免滚动、返回时掉帧。
struct LiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var selected = false
    var interactive = true
    var softShadow = false
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("softCardShadow") private var softCardShadowOn = true

    func body(content: Content) -> some View {
        content
            .background(shape.fill(selected ? Color.glassBaseStrong : Color.glassBase))
            .background(shape.fill(selected
                ? LinearGradient(colors: [Color.rose.opacity(0.38), Color.rose.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
                : LinearGradient(colors: [Color.glassTop, Color.glassBottom], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(shape.strokeBorder(selected ? Color.rose.opacity(0.72) : Color.glassStroke, lineWidth: selected ? 1.2 : 0.8))
            .shadow(color: colorScheme == .light && softShadow && softCardShadowOn ? Color.black.opacity(selected ? 0.11 : 0.07) : .clear,
                    radius: selected ? 9 : 6, x: 0, y: selected ? 4 : 3)
    }
}

extension View {
    /// 全 App 统一透明液态玻璃按钮质感（毛玻璃 + 高光描边 + 轻微悬浮阴影）。
    func glass(_ radius: CGFloat = 16, selected: Bool = false) -> some View {
        modifier(LiquidGlassModifier(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), selected: selected))
    }
    func glassCircle(selected: Bool = false) -> some View {
        modifier(LiquidGlassModifier(shape: Circle(), selected: selected))
    }
    func glassCapsule(selected: Bool = false) -> some View {
        modifier(LiquidGlassModifier(shape: Capsule(), selected: selected))
    }
    func glassDock() -> some View {
        modifier(LiquidGlassModifier(shape: Capsule(), selected: false, softShadow: true))
    }
    func panel(_ radius: CGFloat = 20, selected: Bool = false) -> some View {
        modifier(LiquidGlassModifier(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), selected: selected, softShadow: true))
    }
}

/// 列表渐入：启用时元素首次出现轻微上浮淡入，关闭后直接显示。
struct RevealOnAppear: ViewModifier {
    @AppStorage("animListReveal") private var enabled = true
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(!enabled || shown ? 1 : 0)
            .offset(y: !enabled || shown ? 0 : 10)
            .onAppear {
                guard enabled, !shown else { return }
                withAnimation(.smooth(duration: 0.34)) { shown = true }
            }
    }
}

extension View {
    func revealOnAppear() -> some View { modifier(RevealOnAppear()) }
}

struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.955 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.12) : .spring(response: 0.34, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
struct RoundAction: View {
    let symbol, title: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .foregroundStyle(selected ? Color.rose : Color.ink)
                .frame(width: 42, height: 42).glassCircle(selected: selected)
        }.buttonStyle(Press()).accessibilityLabel(title)
    }
}

struct CapsuleAction: View {
    let symbol, title: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 14, weight: .bold))
                Text(title).font(.system(size: 13, weight: .bold)).lineLimit(1)
            }
            .foregroundStyle(selected ? Color.rose : Color.ink)
            .padding(.horizontal, 12).frame(height: 36)
            .glassCapsule(selected: selected)
        }.buttonStyle(Press()).accessibilityLabel(title)
    }
}

struct BackEdges: ViewModifier {
    let active: Bool
    let back: () -> Void
    func body(content: Content) -> some View {
        content.overlay {
            if active {
                HStack(spacing: 0) {
                    edge(1)
                    Spacer(minLength: 0)
                    edge(-1)
                }.ignoresSafeArea()
            }
        }
    }
    private func edge(_ direction: CGFloat) -> some View {
        Color.clear.frame(width: 20).contentShape(Rectangle()).gesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .local)
                .onEnded { drag in
                    let vector = drag.translation
                    guard abs(vector.width) > abs(vector.height) * 1.4, vector.width * direction > 25,
                          max(abs(vector.width), abs(drag.predictedEndTranslation.width)) > 86 else { return }
                    back()
                }
        ).accessibilityHidden(true)
    }
}

struct EpisodeCard: View {
    let show: Series
    let episode: Episode
    var width: CGFloat = 206
    var selected = false
    var fraction: Double = 0
    var resume = false
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(url: show.artwork(for: episode), fallback: show.poster)
                .frame(width: width, height: width * 0.5625)
                .overlay(alignment: .topLeading) {
                    if selected || resume {
                        Text(show.displayName).font(.caption2.bold()).lineLimit(1).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(.black.opacity(0.62), in: Capsule()).padding(8)
                    }
                }.overlay(alignment: .bottom) {
                    if fraction > 0 { ProgressView(value: fraction).tint(.rose).padding(.horizontal, 5) }
                }.clipShape(RoundedRectangle(cornerRadius: 15))
            VStack(alignment: .leading, spacing: 5) {
                Text(episode.label).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(selected ? Color.rose : Color.ink)
                if resume {
                    Text(episode.overview.isEmpty ? (show.synopsis.isEmpty ? "已看 \(Int(fraction * 100))%" : show.synopsis) : episode.overview)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1, reservesSpace: true)
                } else {
                    Text(episode.overview.isEmpty ? (show.synopsis.isEmpty ? show.displayName : show.synopsis) : episode.overview)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(compact ? 1 : 2, reservesSpace: true)
                }
            }.padding(.horizontal, 10).padding(.bottom, 10)
        }.frame(width: width, alignment: .leading).panel(15, selected: selected)
    }
}

/// 首页「继续观看」三列小卡片：16:9 剧照 + 剧名 + 集数 + 进度。
struct RecentTile: View {
    let watch: Watch
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(Artwork(url: watch.show.artwork(for: watch.episode), fallback: watch.show.poster))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                if watch.fraction > 0 {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.24))
                            Capsule().fill(Color.rose).frame(width: max(3, proxy.size.width * watch.fraction))
                        }
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                }
            }
            Text(watch.show.displayName)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
            Text(watch.episode.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.rose)
                .lineLimit(1)
            Text(watch.fraction > 0 ? "已看 \(Int((watch.fraction * 100).rounded()))%" : "继续观看")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(14)
    }
}

/// 首页「继续观看」横向滑动卡片（保持原来的横向一排、可左右滑）：16:9 剧照 + 剧名 + 集数 + 进度。
struct RecentWideTile: View {
    let watch: Watch
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(Artwork(url: watch.show.artwork(for: watch.episode), fallback: watch.show.poster))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                if watch.fraction > 0 {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.24))
                            Capsule().fill(Color.rose).frame(width: max(3, proxy.size.width * watch.fraction))
                        }
                    }
                    .frame(height: 3.5)
                    .padding(.horizontal, 5)
                    .padding(.bottom, 5)
                }
            }
            Text(watch.show.displayName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(watch.episode.label)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.rose)
                    .lineLimit(1)
                if watch.fraction > 0 {
                    Text("已看 \(Int((watch.fraction * 100).rounded()))%")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(width: 168, alignment: .leading)
        .panel(14)
    }
}

/// 观看历史专用的整宽大卡片：大图打底 + 底部渐变信息区，不再用密密麻麻的小方块。
struct HistoryCard: View {
    let watch: Watch
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(Artwork(url: watch.show.artwork(for: watch.episode), fallback: watch.show.poster))
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.02), location: 0),
                    .init(color: .black.opacity(0.18), location: 0.45),
                    .init(color: .black.opacity(0.86), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(watch.show.displayName)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(.black.opacity(0.42), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 1))
                    }
                    HStack(spacing: 8) {
                        Text(watch.episode.label)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))
                        if watch.fraction > 0 {
                            Text("已看 \(Int((watch.fraction * 100).rounded()))%")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.rose)
                        }
                        if watch.seconds > 0 {
                            Text(clockText(watch.seconds))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    if watch.fraction > 0 {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.22))
                                Capsule().fill(Color.rose).frame(width: max(4, proxy.size.width * watch.fraction))
                            }
                        }.frame(height: 3.5)
                    }
                    Text(historySummary)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }.padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 28)
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 5)
        }.buttonStyle(Press())
    }
    private var historySummary: String {
        let overview = watch.episode.overview.trimmed
        if !overview.isEmpty { return overview }
        if !watch.show.synopsis.trimmed.isEmpty { return watch.show.synopsis.trimmed }
        return watch.episode.label
    }
}

struct EpisodeRail: View {
    let show: Series
    let episodes: [Episode]
    let selected: Int
    var inset: CGFloat = 20
    var compact = false
    var progress: Double = 0
    var jump: Int? = nil
    /// 详情页「定位」小按钮：点一次加一，只滚动到当前播放集（靠左），不触发播放。
    var locate: Int = 0
    let action: (Int) -> Void
    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(episodes) { episode in
                        Button { action(episode.number) } label: {
                            EpisodeCard(show: show, episode: episode, width: compact ? 150 : 206, selected: episode.number == selected,
                                        fraction: episode.number == selected ? progress : 0, compact: compact)
                        }.id(episode.number)
                    }
                }.scrollTargetLayout().padding(.vertical, 3)
            }.contentMargins(.horizontal, inset, for: .scrollContent).scrollTargetBehavior(.viewAligned)
                // 定位一律靠左（leading）：当前播放集 / 分组第一集出现在最左边，不从中间开始。
                .onAppear { reader.scrollTo(selected, anchor: .leading) }
                .onChange(of: selected) { _, number in withAnimation(.snappy) { reader.scrollTo(number, anchor: .leading) } }
                .onChange(of: jump) { _, number in
                    guard let number else { return }
                    withAnimation(.easeInOut(duration: 0.26)) { reader.scrollTo(number, anchor: .leading) }
                }
                .onChange(of: locate) { _, _ in
                    withAnimation(.easeInOut(duration: 0.26)) { reader.scrollTo(selected, anchor: .leading) }
                }
                .task(id: "\(selected)-\(episodes.count)") {
                    // 首次进入 / 数据补齐后等布局完成，再直接定位到当前播放集（靠左），避免从第一集开始翻。
                    try? await Task.sleep(for: .milliseconds(70))
                    guard !Task.isCancelled else { return }
                    reader.scrollTo(selected, anchor: .leading)
                }
        }
    }
}

struct SourceRail: View {
    let lines: [Line]
    let selected: String
    var inset: CGFloat = 20
    let action: (Line) -> Void
    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(lines) { line in
                        Button { action(line) } label: {
                            ZStack(alignment: .bottomLeading) {
                                Artwork(url: line.art).opacity(0.45)
                                LinearGradient(colors: [.clear,.black.opacity(0.91)], startPoint: .top, endPoint: .bottom)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Image(systemName: line.direct ? "link" : "cloud.fill")
                                        Text(line.drive).font(.caption.bold())
                                        Spacer()
                                        if selected == line.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.rose) }
                                    }
                                    Spacer(minLength: 2)
                                    Text(line.site.name).font(.headline).lineLimit(1)
                                    Text("\(line.items.count) 集 · \(line.flag)").font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                                }.padding(12)
                            }.frame(width: 158, height: 102).clipShape(RoundedRectangle(cornerRadius: 17)).panel(17, selected: selected == line.id)
                        }.id(line.id)
                    }
                }.scrollTargetLayout().padding(.vertical, 3)
            }.contentMargins(.horizontal, inset, for: .scrollContent).scrollTargetBehavior(.viewAligned)
                .onAppear { reader.scrollTo(selected, anchor: .center) }
                .onChange(of: selected) { _, id in withAnimation(.snappy) { reader.scrollTo(id, anchor: .center) } }
        }
    }
}

struct Ratings: View {
    let show: Series
    var body: some View {
        HStack(spacing: 8) {
            if !show.douban.isEmpty {
                Text("豆").font(.caption.bold()).padding(3).background(.green, in: RoundedRectangle(cornerRadius: 5))
                Text(show.douban).foregroundStyle(.yellow)
            }
            if !show.rating.isEmpty {
                Text("TMDB").font(.caption2.bold()).foregroundStyle(.mint).padding(4).background(.teal.opacity(0.3), in: RoundedRectangle(cornerRadius: 5))
                Text(show.rating)
            }
            Text([show.year,show.genre].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
        }.font(.subheadline.bold())
    }
}

struct Poster: View {
    let show: Series
    var width: CGFloat = 120
    private var badge: String {
        if let remark = show.remark?.trimmed, !remark.isEmpty { return remark }
        if !show.douban.isEmpty { return "豆 " + show.douban }
        if !show.rating.isEmpty { return "★ " + show.rating }
        return ""
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
                Artwork(url: show.poster ?? show.backdrop).frame(width: width, height: width * 1.44)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                if !badge.isEmpty {
                    Text(badge).font(.system(size: 10, weight: .bold)).lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(.black.opacity(0.68), in: Capsule())
                        .padding(7)
                }
            }.frame(width: width, height: width * 1.44)
            Text(show.displayName).font(.subheadline.bold()).lineLimit(1).frame(width: width, alignment: .leading)
            Text(subtitleText).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: width, alignment: .leading)
        }.frame(width: width, alignment: .leading)
    }
    private var subtitleText: String {
        let value = [show.year, show.area ?? "", show.genre].filter { !$0.isEmpty }.joined(separator: " · ")
        return value.isEmpty ? " " : value
    }
}

struct SquareSourceCard: View {
    let title: String
    let subtitle: String
    let image: URL?
    var fallback: URL? = nil
    let symbol: String
    let selected: Bool
    var size: CGFloat = 98
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                Artwork(url: image, fallback: fallback).frame(width: size, height: size)
                LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.3), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top) {
                        Image(systemName: symbol).font(.system(size: 13, weight: .bold))
                            .padding(5).background(.black.opacity(0.45), in: Circle())
                        Spacer(minLength: 2)
                        if selected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.rose)
                                .background(.black.opacity(0.5), in: Circle())
                        }
                    }
                    Spacer(minLength: 2)
                    Text(title).font(.system(size: 12, weight: .bold)).lineLimit(1).minimumScaleFactor(0.72)
                    Text(subtitle).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }.padding(8)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(selected ? Color.rose : Color.white.opacity(0.14), lineWidth: selected ? 2 : 1))
            .shadow(color: selected ? Color.rose.opacity(0.25) : .clear, radius: 8)
            .scaleEffect(selected ? 1.035 : 1)
        }
        .buttonStyle(Press())
        .animation(.snappy(duration: 0.24), value: selected)
    }
}

struct CastCard: View {
    let member: CastMember
    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color.rose.opacity(0.35), .wine], startPoint: .topLeading, endPoint: .bottomTrailing))
                Artwork(url: member.avatar).frame(width: 66, height: 66).clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 1))
            }.frame(width: 68, height: 68)
            Text(member.name).font(.caption.bold()).lineLimit(1).frame(width: 76)
            Text(member.role.isEmpty ? "演员" : member.role).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).frame(width: 76)
        }.frame(width: 80)
    }
}

struct CastRail: View {
    let cast: [CastMember]
    var inset: CGFloat = 20
    let action: (CastMember) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // 演职员数量有限，全部一次性创建并提前预热头像，滑动时不再临时加载。
            HStack(alignment: .top, spacing: 10) {
                ForEach(cast) { member in
                    Button { action(member) } label: { CastCard(member: member) }.buttonStyle(Press())
                }
            }.padding(.horizontal, inset).padding(.vertical, 2)
        }
    }
}

struct InfoChip: View {
    let text: String
    var tint: Color = Color.ink.opacity(0.08)
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 5).background(tint, in: Capsule())
    }
}

struct PlayHUD: View {
    let symbol: String
    let text: String
    var detail: String = ""
    var fraction: Double? = nil
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
            Text(text).font(.system(size: 15, weight: .bold, design: .rounded)).monospacedDigit()
            if !detail.isEmpty {
                Text(detail).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
            }
            if let fraction {
                Capsule().fill(.white.opacity(0.22)).frame(width: 44, height: 3)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: 44 * max(0, min(1, fraction)), height: 3)
                    }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).frame(height: 34)
        .background(.black.opacity(0.42), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.13), lineWidth: 0.5))
    }
}

struct MiniPosterCard: View {
    let show: Series
    let image: URL?
    var subtitle: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Artwork(url: image ?? show.poster ?? show.backdrop).frame(width: 118, height: 166)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            Text(show.title).font(.subheadline.bold()).lineLimit(1)
            Text(subtitle.isEmpty ? (show.rating.isEmpty ? (show.year.isEmpty ? " " : show.year) : "★ \(show.rating)") : subtitle)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.frame(width: 118, alignment: .leading)
    }
}

struct ChipItem: Identifiable, Hashable {
    let id: String
    let title: String
}

struct TextChipRow: View {
    let items: [ChipItem]
    let selectedID: String
    var inset: CGFloat = 20
    let action: (String) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    Button { action(item.id) } label: {
                        Text(item.title).font(.footnote.bold()).lineLimit(1)
                            .foregroundStyle(item.id == selectedID ? Color.ink : Color.ink.opacity(0.72))
                            .padding(.horizontal, 12).frame(height: 34)
                            .panel(12, selected: item.id == selectedID)
                    }.buttonStyle(Press())
                }
            }.padding(.horizontal, inset).padding(.vertical, 2)
        }
    }
}

struct CategoryChips: View {
    let categories: [MediaCategory]
    let selectedID: String
    var inset: CGFloat = 20
    let action: (MediaCategory) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { category in
                    Button { action(category) } label: {
                        Text(category.title).font(.footnote.bold()).lineLimit(1)
                            .foregroundStyle(category.id == selectedID ? Color.ink : Color.ink.opacity(0.72))
                            .padding(.horizontal, 12).frame(height: 34)
                            .panel(12, selected: category.id == selectedID)
                    }.buttonStyle(Press())
                }
            }.padding(.horizontal, inset).padding(.vertical, 2)
        }
    }
}

/// 自适应宽度的海报卡（发现页 / 筛选列表用），根据「大/中/小」调整标题与信息密度。
struct FlexPoster: View {
    let show: Series
    var cardSize: String = "中"
    private var titleSize: CGFloat { cardSize == "大" ? 14 : (cardSize == "小" ? 11 : 12.5) }
    private var radius: CGFloat { cardSize == "大" ? 12 : (cardSize == "小" ? 8 : 10) }
    var body: some View {
        VStack(alignment: .leading, spacing: cardSize == "小" ? 3 : 5) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(Artwork(url: show.poster ?? show.backdrop))
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.ink.opacity(0.08), lineWidth: 0.6))
            Text(show.title)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(Color.ink)
                .lineLimit(cardSize == "小" ? 1 : 2)
                .multilineTextAlignment(.leading)
            if cardSize != "小" {
                HStack(spacing: 3) {
                    if !show.year.isEmpty { Text(show.year) }
                    if !show.douban.isEmpty {
                        if !show.year.isEmpty { Text("·") }
                        Text("豆 \(show.douban)")
                    }
                    if let remark = show.remark, !remark.isEmpty, show.year.isEmpty, show.douban.isEmpty { Text(remark) }
                }
                .font(.system(size: cardSize == "大" ? 11 : 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }
}

/// 发现页 / 筛选页底部通用布局控制：每排 3~4 个，大/中/小三种卡片尺寸，写入本地设置。
struct GridLayoutControls: View {
    @AppStorage("gridPerRow") var perRow = 4
    @AppStorage("gridCardSize") var cardSize = "中"
    var body: some View {
        HStack(spacing: 8) {
            Text("每排").font(.caption2).foregroundStyle(.secondary)
            ForEach([3, 4], id: \.self) { count in
                Button { perRow = count } label: {
                    Text("\(count) 个").font(.caption.bold())
                        .foregroundStyle(perRow == count ? Color.ink : Color.ink.opacity(0.68))
                        .padding(.horizontal, 10).frame(height: 30)
                        .panel(10, selected: perRow == count)
                }.buttonStyle(Press())
            }
            Spacer(minLength: 4)
            Text("大小").font(.caption2).foregroundStyle(.secondary)
            ForEach(["大", "中", "小"], id: \.self) { size in
                Button { cardSize = size } label: {
                    Text(size).font(.caption.bold())
                        .foregroundStyle(cardSize == size ? Color.ink : Color.ink.opacity(0.68))
                        .frame(width: 32, height: 30)
                        .panel(10, selected: cardSize == size)
                }.buttonStyle(Press())
            }
        }.padding(.horizontal, 20).padding(.vertical, 2)
    }
}

struct FilterOption: Identifiable, Hashable {
    let id: String
    let title: String
}

struct FilterMenuChip: View {
    let title: String
    let value: String
    let options: [FilterOption]
    let choose: (String) -> Void
    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    choose(option.id)
                } label: {
                    HStack {
                        Text(option.title)
                        if option.id == value { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("\(title)：\(options.first { $0.id == value }?.title ?? value)")
                    .font(.footnote.bold()).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.65)
            }
            .foregroundStyle(Color.ink.opacity(value == "全部" || value == "recommend" ? 0.64 : 0.9))
            .padding(.horizontal, 11).frame(height: 34)
            .panel(12, selected: value != "全部" && value != "recommend")
        }.buttonStyle(Press())
    }
}

struct CategoryPickerSheet: View {
    let groups: [DoubanCategoryGroup]
    let selectedID: String
    let choose: (MediaCategory) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("豆瓣分类").font(.title2.bold())
                    Text("共 \(groups.reduce(0) { $0 + $1.categories.count }) 个分类 · 点一下主页立即切换")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .font(.footnote.bold()).foregroundStyle(Color.rose)
                    .padding(.horizontal, 14).frame(height: 34).panel(12)
                    .buttonStyle(Press())
            }.padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 14)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(group.title).font(.headline)
                                Text(group.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text("\(group.categories.count) 项").font(.caption2).foregroundStyle(Color.ink.opacity(0.42))
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], spacing: 8) {
                                ForEach(group.categories) { category in
                                    Button {
                                        choose(category)
                                        dismiss()
                                    } label: {
                                        Text(category.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.76)
                                            .frame(maxWidth: .infinity).frame(height: 40)
                                            .foregroundStyle(category.id == selectedID ? Color.ink : Color.ink.opacity(0.72))
                                            .panel(12, selected: category.id == selectedID)
                                    }.buttonStyle(Press())
                                }
                            }
                        }
                    }
                }.padding(.horizontal, 20).padding(.bottom, 36)
            }
        }
        .background(LinearGradient(colors: [.wine, Color.canvasDeep], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }
}
