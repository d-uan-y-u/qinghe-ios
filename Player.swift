import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer
import CoreVideo
import UIKit
import Combine
import Darwin
import AetherEngine

extension AetherEngine {
    /// 整个 App 共用一个长生命周期引擎。AetherEngine 会自行管理音频会话、显示标准与缓存。
    @MainActor static let shared: AetherEngine = {
        do {
            let value = try AetherEngine()
            // 宿主挂的是裸 AetherPlayerSurface / AVPlayerLayer，由内核在 play() 前激活音频会话。
            value.nativeAudioSessionActivationEnabled = true
            // 后台 / 画中画 / 语音消息等音频打断期间：不主动释放管线，暂停后也保留画面和连接。
            value.backgroundPlaybackEnabled = true
            value.retainsVideoPipelineWhenBackgrounded = true
            value.backgroundTeardownGraceSeconds = 3600
            return value
        } catch {
            fatalError("AetherEngine 初始化失败：\(error)")
        }
    }()
}

/// AetherEngine 渲染画布：原生路线与软件解码路线共用同一个 SwiftUI 视图。
struct AetherVideo: View {
    let engine: AetherEngine
    let fill: Bool
    var body: some View {
        AetherPlayerSurface(engine: engine)
            .onAppear { engine.videoGravity = fill ? .resizeAspectFill : .resizeAspect }
            .onChange(of: fill) { _, value in
                engine.videoGravity = value ? .resizeAspectFill : .resizeAspect
            }
    }
}
final class Surface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var video: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct Video: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    var onLayer: (AVPlayerLayer) -> Void = { _ in }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.player = player
        view.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        DispatchQueue.main.async { onLayer(view.video) }
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        if view.video.player !== player { view.video.player = player }
        view.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        onLayer(view.video)
    }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.video.player = nil }
}

@MainActor final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var available = false
    @Published private(set) var active = false
    @Published var failure: String?
    var restore: (() -> Void)?
    private var controller: AVPictureInPictureController?
    private weak var sourceLayer: AVPlayerLayer?
    private weak var boundEngine: AetherEngine?
    private var possibility: NSKeyValueObservation?
    private var routeSink: AnyCancellable?

    /// 绑定 AetherEngine 的原生 AVPlayerLayer。软件解码（MKV 等）没有 AVPlayerLayer，画中画按钮自动置灰。
    func bind(engine: AetherEngine) {
        boundEngine = engine
        if routeSink == nil {
            routeSink = engine.$videoRoute.receive(on: RunLoop.main).sink { [weak self, weak engine] _ in
                Task { @MainActor [weak self, weak engine] in
                    guard let self, let engine else { return }
                    self.refresh(engine)
                }
            }
        }
        refresh(engine)
    }
    private func refresh(_ engine: AetherEngine) {
        if let layer = engine.nativePlayerLayer {
            if sourceLayer !== layer || controller == nil {
                sourceLayer = layer
                // 画中画窗口打开期间内核可能重建 layer：只热替换内容源，绝不重建/停止正在显示的画中画窗口。
                if let controller, controller.isPictureInPictureActive || active {
                    controller.contentSource = AVPictureInPictureController.ContentSource(playerLayer: layer)
                } else {
                    build(for: layer)
                }
            }
        } else {
            // 后台/重载瞬间图层可能短暂为空；画中画活动中保持 controller，等内核交还新图层。
            if active || controller?.isPictureInPictureActive == true { return }
            possibility?.invalidate(); possibility = nil
            controller?.delegate = nil
            controller = nil
            sourceLayer = nil
            available = false
            active = false
        }
    }
    private func build(for layer: AVPlayerLayer) {
        possibility?.invalidate()
        possibility = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller?.delegate = nil
        controller = nil
        active = false
        available = false
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(playerLayer: layer)
        let value = AVPictureInPictureController(contentSource: source)
        value.delegate = self
        value.canStartPictureInPictureAutomaticallyFromInline = true
        controller = value
        possibility = value.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] control, _ in
            let possible = control.isPictureInPicturePossible
            Task { @MainActor [weak self] in self?.available = possible }
        }
    }
    @discardableResult
    func start() -> Bool {
        guard AVPictureInPictureController.isPictureInPictureSupported(), let controller else { return false }
        if controller.isPictureInPictureActive { return true }
        guard controller.isPictureInPicturePossible else { return false }
        boundEngine?.pictureInPictureActive = true
        controller.startPictureInPicture()
        return true
    }
    func stop() {
        guard let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
    }
    func detach() {
        routeSink?.cancel(); routeSink = nil
        possibility?.invalidate(); possibility = nil
        boundEngine?.pictureInPictureActive = false
        boundEngine = nil
        controller?.delegate = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = nil
        sourceLayer = nil
        available = false
        active = false
    }
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.active = true
            self.boundEngine?.pictureInPictureActive = true
        }
    }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.active = true
            self.boundEngine?.pictureInPictureActive = true
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.active = false
            self.boundEngine?.pictureInPictureActive = false
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.active = false
            self.boundEngine?.pictureInPictureActive = false
            self.failure = error.localizedDescription
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.restore?()
            completionHandler(true)
        }
    }
}
struct PlaybackSession: Identifiable {
    let id = UUID()
    var show: Series
    var lines: [Line]
    var start: Int
    var preferred: String
    /// 浏览器嗅探的临时播放：不写入「继续观看」和播放进度历史。
    var recordHistory: Bool = true
    var episodes: [Episode] { playableEpisodes(show, lines) }
}

func playableEpisodes(_ show: Series, _ lines: [Line]) -> [Episode] {
    let numbers = Set(lines.flatMap { $0.items.keys })
    if numbers.isEmpty { return show.episodes }
    return numbers.sorted().map { n in
        var episode = show.episode(n)
        if episode.title.isEmpty, let raw = lines.compactMap({ $0.labels[n] }).first {
            let title = raw.replacingOccurrences(of: show.title, with: "")
                .replacingOccurrences(of: "(?i)(?:s\\d+)?e(?:p)?[ ._-]*\\d+|第\\s*[零一二三四五六七八九十百\\d]+[话集期]|\\b(?:\\d{3,4}p|4k|hdr|h26[45]|mkv|mp4)\\b|高清|无水印|^\\d+", with: "", options: .regularExpression)
                .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            if title.count < 28 { episode.title = title }
        }
        // 不再把整部剧所有缺失剧照都填成同一张背景图；显示时按集号从本剧海报池轮换。
        return episode
    }
}

func clockText(_ seconds: Double) -> String {
    let t = Int(max(0, seconds))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
}
func formatBytes(_ bytes: Int64) -> String {
    if bytes <= 0 { return "—" }
    let gb = Double(bytes) / 1_073_741_824
    if gb >= 1 { return String(format: "%.2f GB", gb) }
    let mb = Double(bytes) / 1_048_576
    if mb >= 1 { return String(format: "%.1f MB", mb) }
    return String(format: "%.0f KB", Double(bytes) / 1024)
}
func formatSpeed(_ bytesPerSecond: Double) -> String {
    if !bytesPerSecond.isFinite || bytesPerSecond < 0 { return "—" }
    if bytesPerSecond < 1 { return "0 KB/s" }
    if bytesPerSecond >= 1_048_576 { return String(format: "%.2f MB/s", bytesPerSecond / 1_048_576) }
    // 小于 1 KB/s 的正数以前会被四舍五入成 “0 KB/s”，看起来像没测到；现在按 B/s 或一位小数显示。
    if bytesPerSecond < 1024 { return String(format: "%.0f B/s", bytesPerSecond) }
    if bytesPerSecond < 102_400 { return String(format: "%.1f KB/s", bytesPerSecond / 1024) }
    return String(format: "%.0f KB/s", bytesPerSecond / 1024)
}
private struct FitHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
/// 自适应高度的竖向滚动盒：内容少时按实际高度贴合（面板里不再留一大块空白），超过上限才滚动。
struct FitHeightScroll<Content: View>: View {
    let maxHeight: CGFloat
    let content: Content
    @State private var measured: CGFloat = 0
    init(maxHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
    }
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content.background(GeometryReader { proxy in
                Color.clear.preference(key: FitHeightKey.self, value: proxy.size.height)
            })
        }
        .onPreferenceChange(FitHeightKey.self) { value in
            if abs(value - measured) > 0.5 { measured = value }
        }
        .frame(height: max(1, min(maxHeight, measured > 0 ? measured : maxHeight)))
        .scrollDisabled(measured > 0 && measured <= maxHeight)
    }
}
/// 系统网卡接收字节计数器：当播放内核不提供吞吐量时，用每秒真实接收字节差兜底，避免下载速度永远是 0 KB/s。
final class NetworkSpeedMeter {
    static let shared = NetworkSpeedMeter()
    private var lastRaw: UInt64
    private var lastAt: Date
    private var lastSpeed: Double = 0
    private init() {
        lastRaw = Self.receivedRaw()
        lastAt = Date()
    }
    private static func receivedRaw() -> UInt64 {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return 0 }
        defer { freeifaddrs(addresses) }
        var total: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let interface = current.pointee
            if let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
               let data = interface.ifa_data {
                let name = String(cString: interface.ifa_name)
                if name != "lo0" && !name.hasPrefix("awdl") && !name.hasPrefix("llw") {
                    let bytes = UInt64(data.assumingMemoryBound(to: if_data.self).pointee.ifi_ibytes)
                    total = total &+ (bytes & 0xFFFF_FFFF)
                }
            }
            cursor = interface.ifa_next
        }
        return total
    }
    func sample() -> Double {
        let raw = Self.receivedRaw()
        let now = Date()
        let dt = now.timeIntervalSince(lastAt)
        let previous = lastRaw
        lastRaw = raw
        lastAt = now
        guard dt >= 0.2, dt <= 4 else { return lastSpeed }
        let delta: UInt64 = raw >= previous ? raw - previous : (UInt64(1) << 32) &- previous &+ raw
        guard delta < 128 * 1024 * 1024 else { return lastSpeed }
        lastSpeed = Double(delta) / dt
        return lastSpeed
    }
}
func isAuthorizationProblem(_ message: String) -> Bool {
    let lower = message.lowercased()
    let keys = ["登录", "cookie", "unauthorized", "授权", "401", "失效", "重新配置", "credential"]
    return keys.contains { lower.contains($0) }
}
func driveSymbol(_ drive: String) -> String {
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

final class SystemVolume {
    static let shared = SystemVolume()
    private let volumeView = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 140, height: 44))
    private var attached = false
    private var slider: UISlider? { volumeView.subviews.compactMap { $0 as? UISlider }.first }
    private init() {
        volumeView.alpha = 0.01
        volumeView.isUserInteractionEnabled = false
    }
    private func attach() {
        guard !attached else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else { return }
        window.addSubview(volumeView)
        volumeView.setNeedsLayout()
        volumeView.layoutIfNeeded()
        attached = true
    }
    func current() -> Float {
        attach()
        return slider?.value ?? AVAudioSession.sharedInstance().outputVolume
    }
    func set(_ value: Float) {
        attach()
        let clamped = max(0, min(1, value))
        if let slider {
            slider.setValue(clamped, animated: false)
            slider.sendActions(for: .touchUpInside)
        }
    }
}

/// 兼容性播放加载器：很多夸克 / 4K 原画 MP4 的视频轨 fourcc 是 `hev1`（HEVC + 参数集），
/// iOS AVPlayer 对 `hev1` 的渐进式 MP4 往往只播声音不出画面。这里在分段读取时把 `hev1`
/// 原位改成 `hvc1`（hvcC 里已带 VPS/SPS/PPS 时可直接解码），不改文件内容、不整片下载。
final class StreamPatchLoader: NSObject, AVAssetResourceLoaderDelegate {
    let queue = DispatchQueue(label: "Qinghe.StreamPatchLoader")
    private let source: URL
    private let headers: [String: String]
    private let session: URLSession
    private var prepared = false
    private var preparing = false
    private var closed = false
    private var total: Int64 = 0
    private var rangeOK = false
    private var lead = Data()
    private var patches: [Int64] = []
    private var pending: [AVAssetResourceLoadingRequest] = []
    private let leadBytes: Int64 = 2 * 1024 * 1024

    init(source: URL, headers: [String: String]) {
        self.source = source
        self.headers = headers
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
        super.init()
        self.queue.async { [weak self] in
            guard let self else { return }
            self.preparing = true
            self.prepare()
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self else { return }
            self.closed = true
            let error = NSError(domain: "Qinghe.Stream", code: -99, userInfo: [NSLocalizedDescriptionKey: "已停止播放"])
            for request in self.pending { request.finishLoading(with: error) }
            self.pending.removeAll()
            self.session.invalidateAndCancel()
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        queue.async { [weak self] in
            guard let self else { return }
            if self.closed {
                loadingRequest.finishLoading(with: NSError(domain: "Qinghe.Stream", code: -98, userInfo: [NSLocalizedDescriptionKey: "已停止播放"]))
                return
            }
            if self.prepared { self.serve(loadingRequest) }
            else {
                self.pending.append(loadingRequest)
                if !self.preparing {
                    self.preparing = true
                    self.prepare()
                }
            }
        }
        return true
    }

    private func requestHeaders(_ request: inout URLRequest) {
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    }

    private func prepare() {
        Task { [weak self] in
            guard let self else { return }
            let result = await self.fetchLead()
            self.queue.async {
                guard !self.closed else { return }
                if let result {
                    self.total = result.total
                    self.rangeOK = result.rangeOK
                    self.lead = result.data
                    self.patches = Self.scanPatches(in: result.data, base: 0)
                }
                if self.patches.isEmpty, self.total > self.leadBytes, self.rangeOK {
                    Task { [weak self] in
                        guard let self else { return }
                        let start = max(0, self.total - self.leadBytes)
                        let tail = await self.fetchChunk(offset: start, length: self.total - start)
                        self.queue.async {
                            guard !self.closed else { return }
                            if let tail { self.patches.append(contentsOf: Self.scanPatches(in: tail, base: start)) }
                            self.finishPrepare()
                        }
                    }
                } else {
                    self.finishPrepare()
                }
            }
        }
    }

    private func finishPrepare() {
        guard !prepared else { return }
        prepared = true
        preparing = false
        let list = pending
        pending.removeAll()
        for request in list { serve(request) }
    }

    private func fetchLead() async -> (data: Data, total: Int64, rangeOK: Bool)? {
        var request = URLRequest(url: source, timeoutInterval: 20)
        requestHeaders(&request)
        request.setValue("bytes=0-\(leadBytes - 1)", forHTTPHeaderField: "Range")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            var data = Data()
            data.reserveCapacity(512 * 1024)
            for try await byte in bytes {
                data.append(byte)
                if Int64(data.count) >= leadBytes { break }
            }
            var length = Self.totalLength(from: http)
            if length <= 0 { length = Int64(data.count) }
            let rangeOK = http.statusCode == 206 || (http.statusCode == 200 && length <= Int64(data.count))
            return (data, length, rangeOK)
        } catch { return nil }
    }

    private func fetchChunk(offset: Int64, length: Int64) async -> Data? {
        guard length > 0 else { return nil }
        var request = URLRequest(url: source, timeoutInterval: 20)
        requestHeaders(&request)
        request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            if offset > 0 && http.statusCode == 200 { return nil }
            var data = Data()
            data.reserveCapacity(Int(min(length, 512 * 1024)))
            for try await byte in bytes {
                data.append(byte)
                if Int64(data.count) >= length { break }
            }
            return data.isEmpty ? nil : data
        } catch { return nil }
    }

    private static func totalLength(from http: HTTPURLResponse) -> Int64 {
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            let value = contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces)
            if let number = Int64(value) { return number }
        }
        if let length = http.value(forHTTPHeaderField: "Content-Length"), let number = Int64(length) { return number }
        return 0
    }

    private static func scanPatches(in data: Data, base: Int64) -> [Int64] {
        let needle = Data([0x68, 0x65, 0x76, 0x31]) // "hev1"
        let parameterSets = Data([0x68, 0x76, 0x63, 0x43]) // "hvcC"
        var result: [Int64] = []
        guard data.count > 64 else { return result }
        var cursor = data.startIndex
        while cursor < data.endIndex {
            guard let found = data.range(of: needle, options: [], in: cursor..<data.endIndex) else { break }
            let position = found.lowerBound
            let limit = data.index(position, offsetBy: 420, limitedBy: data.endIndex) ?? data.endIndex
            if data.range(of: parameterSets, options: [], in: found.upperBound..<limit) != nil {
                result.append(base + Int64(position - data.startIndex))
            }
            cursor = found.upperBound
        }
        return result
    }

    private func patched(_ data: Data, fileOffset: Int64) -> Data {
        guard !patches.isEmpty else { return data }
        let replacement: [UInt8] = [0x68, 0x76, 0x63, 0x31] // "hvc1"
        var output = data
        for patch in patches {
            let local = patch - fileOffset
            if local >= 0 && local + 4 <= Int64(output.count) {
                let lower = output.startIndex + Int(local)
                let upper = lower + 4
                output.replaceSubrange(lower..<upper, with: replacement)
            }
        }
        return output
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) {
        guard !closed else {
            request.finishLoading(with: NSError(domain: "Qinghe.Stream", code: -98, userInfo: [NSLocalizedDescriptionKey: "已停止播放"]))
            return
        }
        guard !request.isCancelled else { return }
        if let info = request.contentInformationRequest {
            info.contentType = "public.mpeg-4"
            info.isByteRangeAccessSupported = true
            if total > 0 {
                info.contentLength = total
            }
        }
        guard let dataRequest = request.dataRequest else {
            request.finishLoading()
            return
        }
        let offset = Int64(dataRequest.requestedOffset)
        var length = Int64(dataRequest.requestedLength)
        if length <= 0 {
            length = total > offset ? total - offset : max(1, leadBytes)
        }
        if total > 0 {
            if offset >= total { request.finishLoading(); return }
            length = min(length, total - offset)
        }
        var position = offset
        var remaining = length
        if position < Int64(lead.count) {
            let take = min(remaining, Int64(lead.count) - position)
            let start = lead.startIndex + Int(position)
            let end = start + Int(take)
            let chunk = patched(lead.subdata(in: start..<end), fileOffset: position)
            dataRequest.respond(with: chunk)
            position += take
            remaining -= take
        }
        if remaining <= 0 {
            request.finishLoading()
            return
        }
        if !rangeOK {
            request.finishLoading(with: NSError(domain: "Qinghe.Stream", code: -2, userInfo: [NSLocalizedDescriptionKey: "该视频源不支持分段读取，请切换清晰度。"]))
            return
        }
        fetch(offset: position, remaining: remaining, request: request)
    }

    private func fetch(offset: Int64, remaining: Int64, request: AVAssetResourceLoadingRequest) {
        guard !closed, !request.isCancelled else { return }
        let chunkSize: Int64 = 4 * 1024 * 1024
        let take = min(remaining, chunkSize)
        Task { [weak self] in
            guard let self else { return }
            let data = await self.fetchChunk(offset: offset, length: take)
            self.queue.async {
                guard !self.closed, !request.isCancelled else { return }
                guard let data, !data.isEmpty else {
                    request.finishLoading(with: NSError(domain: "Qinghe.Stream", code: -3, userInfo: [NSLocalizedDescriptionKey: "读取视频分段失败，请切换清晰度或线路。"]))
                    return
                }
                request.dataRequest?.respond(with: self.patched(data, fileOffset: offset))
                if remaining > take {
                    self.fetch(offset: offset + take, remaining: remaining - take, request: request)
                } else {
                    request.finishLoading()
                }
            }
        }
    }
}

@MainActor final class Transport: ObservableObject {
    let engine: AetherEngine
    @Published var episode = 1
    @Published var active = ""
    @Published var quality = ""
    @Published var paused = false
    @Published var rate: Float = 1
    @Published var elapsed = 0.0
    @Published var duration = 0.0
    @Published var buffering = true
    @Published var problem: String?
    @Published var switching = false
    @Published var speed = 0.0
    @Published var bytesTransferred: Int64 = 0
    @Published var resolution = ""
    @Published var bufferSeconds = 0.0
    @Published var streamInfo: LinkInfo? = nil
    @Published var streamURL: URL? = nil
    @Published var streamHost = ""
    @Published private(set) var ready = false
    @Published var audioChoices: [TrackChoice] = []
    @Published var videoChoices: [TrackChoice] = []
    @Published var subtitleChoices: [TrackChoice] = []
    @Published var selectedAudio = 0
    @Published var selectedVideo = 0
    @Published var selectedSubtitle = -1
    @Published var trackSummary: [String] = []
    @Published var qualityChoices: [String] = []
    @Published var qualityIndex = 0
    @Published var bufferedTime = 0.0
    @Published var cachedBytes: Int64 = 0
    @Published var subtitleCues: [SubtitleCue] = []
    var isFinished: Bool { finished }

    private static weak var current: Transport?
    private var ownsEngine = false
    private var started = false
    private var finished = false
    private var request: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var version = UUID()
    private var lastSaved = 0.0
    private var resume = 0.0
    private var seeking = false
    private var remaining: [Line] = []
    private var currentLine: Line?
    private var resolvedSources: [StreamSource] = []
    private var qualityQueue: [StreamSource] = []
    private var subs = Set<AnyCancellable>()
    private var telemetryTask: Task<Void, Never>?
    private var lastTelemetryBytes: Int64 = 0
    private var lastTelemetryAt: Date? = nil
    private var lastAccessBytes: Int64 = 0
    private var lastAccessAt: Date? = nil
    private var lastLines: [Line] = []
    private var lastPrefer = ""
    private var lastAutomatic = false
    private var lastRecoverAttempt = Date.distantPast
    private var preferredSubtitleTitle: String? = nil
    private var preferredAudioTitle: String? = nil
    private var api = CatAPI(port: 0)
    private var saved: ((Int, Double, Double, String) -> Void)?
    private var ended: ((Int) -> Void)?

    init() {
        engine = AetherEngine.shared
    }

    func configure(api: CatAPI?, save: @escaping (Int, Double, Double, String) -> Void, end: @escaping (Int) -> Void) {
        self.api = api ?? CatAPI(port: 0)
        saved = save
        ended = end
        UIApplication.shared.isIdleTimerDisabled = true
        if subs.isEmpty { bindEngine() }
        if telemetryTask == nil {
            telemetryTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    if self.ownsEngine {
                        let now = Date()
                        // 每秒都采样一次系统网卡字节，作为内核无遥测时的真实下载速度兜底。
                        let deviceSpeed = NetworkSpeedMeter.shared.sample()
                        var measured: Double = 0
                        if let t = self.engine.liveTelemetry {
                            if let bytes = t.networkTransferredBytes {
                                self.bytesTransferred = bytes
                            } else if t.demuxerBytesFetched > 0 {
                                self.bytesTransferred = max(self.bytesTransferred, t.demuxerBytesFetched)
                            }
                            // 内核上报的吞吐量只要是个像样的正数就采用；小于 2KB/s 的视为无效（以前就是这样把 0 当成了真实速度）。
                            let reported = (t.networkThroughputMbps ?? 0) / 8.0
                            if reported >= 2048 { measured = reported }
                            if self.lastTelemetryBytes > 0, self.bytesTransferred > self.lastTelemetryBytes,
                               let last = self.lastTelemetryAt {
                                let dt = max(0.2, now.timeIntervalSince(last))
                                let computed = Double(self.bytesTransferred - self.lastTelemetryBytes) / dt
                                if computed >= 512 { measured = max(measured, computed) }
                            }
                            if self.bytesTransferred != self.lastTelemetryBytes {
                                self.lastTelemetryBytes = self.bytesTransferred
                                self.lastTelemetryAt = now
                            }
                            if let cached = t.cachedBytes { self.cachedBytes = cached }
                            if let ahead = t.forwardBufferSeconds, ahead.isFinite, ahead >= 0 {
                                let calc = min(self.duration > 0 ? self.duration : self.elapsed + ahead, self.elapsed + ahead)
                                self.bufferedTime = max(self.bufferedTime, calc)
                                self.bufferSeconds = max(0, self.bufferedTime - self.elapsed)
                            }
                        }
                        if let native = self.nativeDownloadSpeed(now: now), native >= 512 { measured = max(measured, native) }
                        if deviceSpeed >= 512 { measured = max(measured, deviceSpeed) }
                        if self.paused || self.problem != nil {
                            self.speed = 0
                        } else {
                            self.speed = measured
                        }
                    }
                    // 后台由 AetherEngine 自己保持/恢复会话；宿主不在后台重新解析猫源，
                    // 避免切出去再回来时猫源整条重连、正在播放/画中画被重置。
                    if self.problem != nil, UIApplication.shared.applicationState == .active, !self.lastLines.isEmpty,
                       Date().timeIntervalSince(self.lastRecoverAttempt) > 4 {
                        self.lastRecoverAttempt = Date()
                        self.recoverAfterForeground()
                    }
                }
            }
        }
    }

    private func nativeDownloadSpeed(now: Date) -> Double? {
        guard let item = engine.nativePlayerLayer?.player?.currentItem, let event = item.accessLog()?.events.last else { return nil }
        let bytes = event.numberOfBytesTransferred
        if let lastAt = lastAccessAt, bytes > lastAccessBytes {
            let dt = max(0.2, now.timeIntervalSince(lastAt))
            let value = Double(bytes - lastAccessBytes) / dt
            lastAccessBytes = bytes
            lastAccessAt = now
            if value > 0 { return value }
        } else if lastAccessAt == nil || bytes < lastAccessBytes {
            lastAccessBytes = bytes
            lastAccessAt = now
        }
        if event.observedBitrate > 0 { return Double(event.observedBitrate) / 8.0 }
        return nil
    }

    private func resetSpeedMeters() {
        lastTelemetryBytes = 0
        lastTelemetryAt = nil
        lastAccessBytes = 0
        lastAccessAt = nil
    }

    private func bindEngine() {
        engine.$state.receive(on: RunLoop.main).sink { [weak self] state in
            Task { @MainActor [weak self] in self?.apply(state) }
        }.store(in: &subs)
        engine.clock.$currentTime.receive(on: RunLoop.main).sink { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine, self.ready, !self.seeking, value.isFinite else { return }
                self.elapsed = max(0, value)
            }
        }.store(in: &subs)
        engine.clock.$bufferedPosition.receive(on: RunLoop.main).sink { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine, self.ready, value.isFinite else { return }
                let bounded = self.duration > 0 ? min(self.duration, value) : value
                self.bufferedTime = max(0, bounded)
                self.bufferSeconds = max(0, self.bufferedTime - self.elapsed)
            }
        }.store(in: &subs)
        engine.$subtitleCues.receive(on: RunLoop.main).sink { [weak self] cues in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine else { return }
                self.subtitleCues = cues
            }
        }.store(in: &subs)
        engine.$duration.receive(on: RunLoop.main).sink { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine, value.isFinite, value > 0 else { return }
                self.duration = value
            }
        }.store(in: &subs)
        engine.$sourceVideoWidth.combineLatest(engine.$sourceVideoHeight).receive(on: RunLoop.main).sink { [weak self] pair in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine, pair.0 > 1, pair.1 > 1 else { return }
                self.resolution = "\(pair.0)×\(pair.1)"
            }
        }.store(in: &subs)
        engine.$audioTracks.receive(on: RunLoop.main).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshTracks() }
        }.store(in: &subs)
        engine.$subtitleTracks.receive(on: RunLoop.main).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshTracks() }
        }.store(in: &subs)
        engine.$activeAudioTrackIndex.receive(on: RunLoop.main).sink { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine, let value else { return }
                self.selectedAudio = value
            }
        }.store(in: &subs)
        engine.$activeSubtitleTrackIndex.receive(on: RunLoop.main).sink { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.ownsEngine else { return }
                self.selectedSubtitle = value ?? -1
            }
        }.store(in: &subs)
    }
    private func apply(_ state: PlaybackState) {
        guard ownsEngine else { return }
        switch state {
        case .loading:
            buffering = true
        case .playing:
            started = true
            paused = false
            ready = true
            switching = false
            buffering = false
            timeout?.cancel(); timeout = nil
            if abs(lastSaved - elapsed) >= 5 { checkpoint() }
        case .paused:
            if started { paused = true }
        case .seeking:
            break
        case .ended:
            guard started, !finished else { return }
            finished = true
            checkpoint()
            paused = true
            buffering = false
            switching = false
            ended?(episode)
        case .error(let message):
            guard ownsEngine, started || switching || buffering else { return }
            fail("AetherEngine 播放失败：\(message)")
        case .idle:
            break
        }
    }

    private func refreshTracks() {
        audioChoices = engine.audioTracks.enumerated().map { index, track in
            var detail: [String] = []
            if !track.codec.isEmpty { detail.append(track.codec.uppercased()) }
            if track.channels > 0 { detail.append(track.channels == 2 ? "立体声" : "\(track.channels) 声道") }
            if let language = track.language, !language.trimmed.isEmpty { detail.append(language) }
            let title = track.name.trimmed.isEmpty ? "音轨 \(index + 1)" : track.name
            return TrackChoice(id: track.id, title: "\(index + 1) · \(title)", detail: detail.joined(separator: " · "))
        }
        subtitleChoices = engine.subtitleTracks.enumerated().map { index, track in
            var detail: [String] = []
            if !track.codec.isEmpty { detail.append(track.codec.uppercased()) }
            if let language = track.language, !language.trimmed.isEmpty { detail.append(language) }
            if track.isForced { detail.append("强制") }
            let title = track.name.trimmed.isEmpty ? "字幕 \(index + 1)" : track.name
            return TrackChoice(id: track.id, title: "\(index + 1) · \(title)", detail: detail.joined(separator: " · "))
        }
        videoChoices = []
        selectedAudio = engine.activeAudioTrackIndex ?? engine.audioTracks.first?.id ?? 0
        selectedSubtitle = engine.activeSubtitleTrackIndex ?? -1
        let kernel = UserDefaults.standard.string(forKey: "kernelMode") ?? "auto"
        let kernelName = kernel == "software" ? "Aether · 软件解码" : (kernel == "hardware" ? "Aether · 硬件优先" : "Aether · 自动")
        var summary: [String] = ["播放内核：\(kernelName)"]
        if let decoder = engine.activeVideoDecoder, !decoder.isEmpty { summary.append("视频解码：\(decoder)") }
        if !resolution.isEmpty { summary.append("画面：\(resolution)") }
        summary.append("音轨：\(engine.audioTracks.count) 条 · 可选 \(audioChoices.count) 条")
        summary.append("字幕：\(engine.subtitleTracks.isEmpty ? "无内嵌字幕" : "\(engine.subtitleTracks.count) 条")")
        trackSummary = summary
        if ownsEngine, ready { applyPreferredTracks() }
    }

    func checkpoint() {
        if ready && elapsed.isFinite && elapsed > 0 {
            saved?(episode, elapsed, duration, active)
            lastSaved = elapsed
        }
    }

    func select(_ number: Int, lines: [Line], prefer: String, position: Double, automatic: Bool) {
        _ = automatic
        checkpoint()
        lastLines = lines
        lastPrefer = prefer
        lastAutomatic = false
        request?.cancel()
        request = nil
        episode = number
        resume = max(0, position)
        elapsed = resume
        lastSaved = resume
        duration = 0
        paused = false
        problem = nil
        speed = 0
        bytesTransferred = 0
        resetSpeedMeters()
        resolution = ""
        bufferSeconds = 0
        bufferedTime = 0
        cachedBytes = 0
        subtitleCues = []
        streamURL = nil
        streamHost = ""
        currentLine = nil
        resolvedSources = []
        qualityQueue = []
        qualityChoices = []
        qualityIndex = 0
        let available = lines.filter { $0.items[number] != nil }
        let ordered = available.filter { $0.id == prefer } + available.filter { $0.id != prefer }
        // 永远只加载当前这一条线路；播放失败不自动换源/换清晰度，交给用户手动处理。
        remaining = Array(ordered.prefix(1))
        switching = true
        buffering = true
        attempt()
    }

    private func scheduleTimeout(_ seconds: Double = 45) {
        timeout?.cancel()
        let target = version
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
            guard let self, self.version == target, self.ownsEngine, !self.finished else { return }
            guard self.switching || self.buffering || !self.ready else { return }
            self.fail(self.ready ? "缓冲超时，请手动重试或切换线路/清晰度。" : "加载超时，请手动重试或切换线路/清晰度。")
        }
    }

    private func releaseItem() {
        version = UUID()
        timeout?.cancel(); timeout = nil
        request?.cancel(); request = nil
        if ownsEngine { engine.stop() }
        ready = false
        seeking = false
        started = false
        finished = false
        resetTracks()
    }

    private func resetTracks() {
        audioChoices = []
        videoChoices = []
        subtitleChoices = []
        selectedAudio = 0
        selectedVideo = 0
        selectedSubtitle = -1
        trackSummary = []
    }

    private func fail(_ reason: String) {
        checkpoint()
        if ready { resume = elapsed }
        let auth = isAuthorizationProblem(reason)
        if auth {
            qualityQueue.removeAll()
            remaining.removeAll()
        }
        if !remaining.isEmpty {
            attempt()
            return
        }
        releaseItem()
        if let current = Transport.current, current === self { Transport.current = nil }
        ownsEngine = false
        switching = false
        buffering = false
        problem = reason
    }

    private func attempt() {
        request?.cancel()
        releaseItem()
        guard !remaining.isEmpty else {
            switching = false
            buffering = false
            problem = "此集暂无可用播放线路。"
            return
        }
        let line = remaining.removeFirst()
        currentLine = line
        active = line.id
        problem = nil
        quality = line.quality
        streamInfo = line.infos[episode]
        switching = true
        buffering = true
        speed = 0
        bytesTransferred = 0
        resetSpeedMeters()
        resolution = ""
        bufferSeconds = 0
        bufferedTime = 0
        cachedBytes = 0
        subtitleCues = []
        streamURL = nil
        streamHost = ""
        resolvedSources = []
        qualityQueue = []
        qualityChoices = []
        qualityIndex = 0
        let target = version
        let number = episode
        request = Task { [weak self] in
            guard let self else { return }
            do {
                let stream = try await api.resolve(line, number)
                guard target == self.version else { return }
                guard let first = stream.sources.first else {
                    self.fail("站点没有返回可播放地址，请检查网盘登录或切换线路。")
                    return
                }
                self.resolvedSources = stream.sources
                var usedNames: [String: Int] = [:]
                self.qualityChoices = stream.sources.enumerated().map { index, source in
                    let raw = source.label.isEmpty ? line.quality : source.label
                    let base = raw.isEmpty ? "线路 \(index + 1)" : raw
                    let seen = usedNames[base, default: 0]
                    usedNames[base] = seen + 1
                    return seen == 0 ? base : "\(base) · 线路 \(seen + 1)"
                }
                self.qualityQueue = Array(stream.sources.dropFirst())
                self.qualityIndex = 0
                self.streamInfo = stream.info ?? line.infos[number]
                self.loadSource(first, line: line)
            } catch {
                if target == self.version { self.fail(error.localizedDescription) }
            }
        }
    }

    private func loadSource(_ source: StreamSource, line: Line) {
        releaseItem()
        currentLine = line
        if let index = resolvedSources.firstIndex(where: { $0.url == source.url }) { qualityIndex = index }
        active = line.id
        problem = nil
        quality = source.label.isEmpty ? (line.quality.isEmpty ? "自动" : line.quality) : source.label
        switching = true
        buffering = true
        speed = 0
        bytesTransferred = 0
        resetSpeedMeters()
        resolution = ""
        bufferSeconds = 0
        bufferedTime = 0
        cachedBytes = 0
        streamURL = source.url
        streamHost = source.url.host ?? ""
        if let previous = Transport.current, previous !== self { previous.ownsEngine = false }
        Transport.current = self
        ownsEngine = true
        started = false
        finished = false
        let target = version
        let start = resume > 1 ? resume : nil
        let defaults = UserDefaults.standard
        let seconds = defaults.object(forKey: "forwardBufferSeconds") as? Int ?? 40
        let cacheMB = defaults.object(forKey: "cacheBudgetMB") as? Int ?? 512
        let kernel = defaults.string(forKey: "kernelMode") ?? ((defaults.object(forKey: "hardwareDecode") as? Bool ?? true) ? "auto" : "software")
        var options = LoadOptions(httpHeaders: source.headers)
        options.forwardBufferSegments = min(2700, max(4, max(8, seconds) / 4))
        options.sessionCacheByteBudget = cacheMB > 0 ? cacheMB * 1024 * 1024 : nil
        options.preferredDecodePath = kernel == "software" ? .software : .automatic
        options.vodStartsPromptly = true
        scheduleTimeout(45)
        request = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.engine.load(url: source.url, startPosition: start, options: options)
                guard !Task.isCancelled, target == self.version, self.ownsEngine else { return }
                self.started = true
                self.ready = true
                self.switching = false
                self.buffering = false
                self.paused = false
                self.refreshTracks()
                self.applyPreferredTracks()
                self.engine.setRate(self.rate)
                self.engine.play()
                self.scheduleTimeout(35)
            } catch is CancellationError {
                return
            } catch {
                guard target == self.version, self.ownsEngine else { return }
                let message = error.localizedDescription
                if message.lowercased().contains("cancel") { return }
                self.fail("AetherEngine 播放失败：\(message)")
            }
        }
    }

    /// 进入播放器时传入本剧记住的字幕/音轨标题（nil=没选过，""=明确关闭内嵌字幕）。
    func setPreferredTracks(subtitleTitle: String?, audioTitle: String?) {
        preferredSubtitleTitle = subtitleTitle
        preferredAudioTitle = audioTitle
        applyPreferredTracks()
    }
    func rememberSubtitle(_ title: String) { preferredSubtitleTitle = title }
    func rememberAudio(_ title: String) { preferredAudioTitle = title }
    private func applyPreferredTracks() {
        guard ownsEngine, ready else { return }
        if let audio = preferredAudioTitle, let choice = audioChoices.first(where: { $0.title == audio }) {
            if engine.activeAudioTrackIndex != choice.id { engine.selectAudioTrack(index: choice.id) }
            selectedAudio = choice.id
        }
        if let sub = preferredSubtitleTitle {
            if sub.isEmpty {
                if selectedSubtitle >= 0 { engine.clearSubtitle(); selectedSubtitle = -1 }
            } else if let choice = subtitleChoices.first(where: { $0.title == sub }) {
                if engine.activeSubtitleTrackIndex != choice.id { engine.selectSubtitleTrack(index: choice.id) }
                selectedSubtitle = choice.id
            }
        }
    }
    func selectAudio(_ id: Int) {
        guard ownsEngine, engine.audioTracks.contains(where: { $0.id == id }) else { return }
        if engine.activeAudioTrackIndex != id { engine.selectAudioTrack(index: id) }
        selectedAudio = id
    }
    func selectVideo(_ id: Int) {
        selectedVideo = id
    }
    func selectSubtitle(_ id: Int) {
        guard ownsEngine else { return }
        if id < 0 {
            engine.clearSubtitle()
            selectedSubtitle = -1
            return
        }
        guard engine.subtitleTracks.contains(where: { $0.id == id }) else { return }
        engine.selectSubtitleTrack(index: id)
        selectedSubtitle = id
    }
    func selectQuality(_ index: Int) {
        guard resolvedSources.indices.contains(index), let line = currentLine else { return }
        checkpoint()
        resume = max(0, elapsed)
        qualityQueue = Array(resolvedSources.dropFirst(index + 1)) + Array(resolvedSources.prefix(index))
        loadSource(resolvedSources[index], line: line)
    }
    func seek(_ target: Double) {
        guard ready, ownsEngine else { return }
        let bounded = max(0, duration > 0 ? min(duration, target) : target)
        elapsed = bounded
        seeking = true
        let targetVersion = version
        Task { [weak self] in
            guard let self else { return }
            await self.engine.seek(to: bounded)
            guard self.version == targetVersion else { return }
            self.seeking = false
            self.elapsed = bounded
            self.scheduleTimeout(30)
        }
    }
    func toggle() {
        paused.toggle()
        if paused {
            if ownsEngine { engine.pause() }
            checkpoint()
        } else if ready, ownsEngine {
            if duration > 0 && elapsed >= duration - 0.8 {
                finished = false
                seek(0)
            }
            engine.setRate(rate)
            engine.play()
        }
    }
    func setRate(_ value: Float) {
        rate = value
        guard ownsEngine, ready else { return }
        engine.setRate(value)
        if !paused, !finished { engine.play() }
    }
    /// 热切换解码内核 / 前向缓存 / 磁盘缓存，不重新解析猫源，保留当前播放位置。
    func applyPlaybackSettings() {
        guard ownsEngine, ready else { return }
        let defaults = UserDefaults.standard
        let seconds = defaults.object(forKey: "forwardBufferSeconds") as? Int ?? 40
        let cacheMB = defaults.object(forKey: "cacheBudgetMB") as? Int ?? 512
        let kernel = defaults.string(forKey: "kernelMode") ?? "auto"
        let target = version
        switching = true
        buffering = true
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.engine.reloadAtCurrentPosition { options in
                    options.forwardBufferSegments = min(2700, max(4, max(8, seconds) / 4))
                    options.sessionCacheByteBudget = cacheMB > 0 ? cacheMB * 1024 * 1024 : nil
                    options.preferredDecodePath = kernel == "software" ? .software : .automatic
                    options.vodStartsPromptly = true
                }
                guard target == self.version else { return }
                self.switching = false
                self.buffering = false
                self.refreshTracks()
                self.applyPreferredTracks()
            } catch {
                guard target == self.version else { return }
                self.switching = false
                self.buffering = false
                self.refreshTracks()
                self.applyPreferredTracks()
            }
        }
    }

    /// App 回到前台 / 音频中断结束后调用：优先让内核在原会话上恢复或继续播放，
    /// 只有原线路确实报错时才重新解析猫源，避免后台切回来就整条重连。
    func recoverAfterForeground() {
        guard !lastLines.isEmpty else { return }
        if ownsEngine, problem == nil {
            let stalled = !ready && !switching
            if stalled || (!paused && !finished) {
                paused = false
                engine.setRate(rate)
                engine.play()
            }
            return
        }
        guard problem != nil else { return }
        let prefer = currentLine?.id ?? (active.isEmpty ? lastPrefer : active)
        let position = max(elapsed > 0.2 ? elapsed : resume, 0)
        select(episode, lines: lastLines, prefer: prefer, position: position, automatic: lastAutomatic)
    }

    /// 语音消息 / 来电 / Siri 等音频打断结束后，如果打断前正在播放就继续播；
    /// 画中画被系统暂停时保持窗口与画面，不触发重新解析。
    func resumeAfterInterruption(resumeWasPlaying: Bool) {
        guard ownsEngine else {
            if resumeWasPlaying { recoverAfterForeground() }
            return
        }
        if problem != nil {
            if resumeWasPlaying { recoverAfterForeground() }
            return
        }
        if resumeWasPlaying, !finished {
            paused = false
            engine.setRate(rate)
            engine.play()
        }
    }

    func stop() {
        checkpoint()
        telemetryTask?.cancel(); telemetryTask = nil
        request?.cancel(); request = nil
        releaseItem()
        if let current = Transport.current, current === self { Transport.current = nil }
        ownsEngine = false
        subs.removeAll()
        saved = nil
        ended = nil
        switching = false
        buffering = false
        bufferedTime = 0
        cachedBytes = 0
        subtitleCues = []
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
struct HUDMessage: Equatable {
    var symbol: String
    var text: String
    var detail: String = ""
    var fraction: Double? = nil
}

struct PlayerGestureView: UIViewRepresentable {
    var enabled = true
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onLongPressStart: () -> Void
    let onLongPressEnd: () -> Void
    let onScrubBegan: () -> Void
    let onScrubChanged: (CGFloat, CGFloat) -> Void
    let onScrubEnded: () -> Void
    let onVerticalBegan: (Bool) -> Void
    let onVerticalChanged: (CGFloat, CGFloat, Bool) -> Void
    let onVerticalEnded: (Bool) -> Void
    func makeUIView(context: Context) -> PlayerTouchView {
        let view = PlayerTouchView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isMultipleTouchEnabled = false
        apply(view)
        return view
    }
    func updateUIView(_ uiView: PlayerTouchView, context: Context) { apply(uiView) }
    private func apply(_ view: PlayerTouchView) {
        view.isUserInteractionEnabled = enabled
        view.onSingleTap = onSingleTap
        view.onDoubleTap = onDoubleTap
        view.onLongPressStart = onLongPressStart
        view.onLongPressEnd = onLongPressEnd
        view.onScrubBegan = onScrubBegan
        view.onScrubChanged = onScrubChanged
        view.onScrubEnded = onScrubEnded
        view.onVerticalBegan = onVerticalBegan
        view.onVerticalChanged = onVerticalChanged
        view.onVerticalEnded = onVerticalEnded
    }
}

final class PlayerTouchView: UIView {
    var onSingleTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onLongPressStart: (() -> Void)?
    var onLongPressEnd: (() -> Void)?
    var onScrubBegan: (() -> Void)?
    var onScrubChanged: ((CGFloat, CGFloat) -> Void)?
    var onScrubEnded: (() -> Void)?
    var onVerticalBegan: ((Bool) -> Void)?
    var onVerticalChanged: ((CGFloat, CGFloat, Bool) -> Void)?
    var onVerticalEnded: ((Bool) -> Void)?
    private enum PanMode { case none, scrub, vertical }
    private var startPoint = CGPoint.zero
    private var touchSize = CGSize(width: 1, height: 1)
    private var verticalLeft = false
    private var panMode: PanMode = .none
    private var longFired = false
    private var moved = false
    private var longWork: DispatchWorkItem?
    private var singleWork: DispatchWorkItem?
    private var lastTapTime: TimeInterval = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        singleWork?.cancel()
        singleWork = nil
        longWork?.cancel()
        // 用本视图自身的坐标系（横屏画面的真实视觉方向），避免窗口竖屏坐标把上下与左右对调。
        startPoint = touch.location(in: self)
        touchSize = bounds.size
        if touchSize.width < 1 || touchSize.height < 1 { touchSize = UIScreen.main.bounds.size }
        verticalLeft = startPoint.x < touchSize.width / 2
        panMode = .none
        longFired = false
        moved = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.moved, !self.longFired else { return }
            self.longFired = true
            self.onLongPressStart?()
        }
        longWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        let dx = point.x - startPoint.x
        let dy = point.y - startPoint.y
        if longFired {
            // 长按已触发后，手指在屏幕上轻微滑动不算取消；只有真正松手/系统取消才恢复原速。
            return
        }
        if !moved {
            if abs(dx) < 10 && abs(dy) < 10 { return }
            moved = true
            longWork?.cancel()
            longWork = nil
            if abs(dx) >= abs(dy) {
                panMode = .scrub
                onScrubBegan?()
            } else {
                panMode = .vertical
                verticalLeft = startPoint.x < touchSize.width / 2
                onVerticalBegan?(verticalLeft)
            }
        }
        switch panMode {
        case .scrub: onScrubChanged?(dx, touchSize.width)
        case .vertical: onVerticalChanged?(dy, touchSize.height, verticalLeft)
        case .none: break
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        longWork?.cancel()
        longWork = nil
        if longFired {
            longFired = false
            onLongPressEnd?()
            return
        }
        if panMode == .scrub {
            panMode = .none
            onScrubEnded?()
            return
        }
        if panMode == .vertical {
            panMode = .none
            onVerticalEnded?(verticalLeft)
            return
        }
        if moved { moved = false; return }
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastTapTime < 0.32 {
            singleWork?.cancel()
            singleWork = nil
            lastTapTime = 0
            onDoubleTap?()
        } else {
            lastTapTime = now
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.singleWork = nil
                self.onSingleTap?()
            }
            singleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        longWork?.cancel()
        longWork = nil
        if longFired { longFired = false; onLongPressEnd?() }
        if panMode == .scrub { panMode = .none; onScrubEnded?() }
        else if panMode == .vertical { panMode = .none; onVerticalEnded?(verticalLeft) }
        else { panMode = .none }
        moved = false
    }
}

struct Cinema: View {
    let session: PlaybackSession
    let api: CatAPI?
    @ObservedObject var library: Shelf
    let openDrives: (String) -> Void
    let close: () -> Void
    @StateObject private var engine = Transport()
    @StateObject private var extras = PlaybackExtras()
    @StateObject private var pip = PiPManager()
    @State private var visible = false
    @State private var panel: Panel? = nil
    @State private var hideTask: Task<Void, Never>? = nil
    @State private var hudTask: Task<Void, Never>? = nil
    @State private var interruptedWhilePlaying = false
    @State private var interruptedByVoice = false
    @State private var scrubStart = 0.0
    @State private var scrubPreview: Double? = nil
    @State private var gestureActive = false
    @State private var verticalStartValue = 0.0
    @State private var holding = false
    @State private var rateBeforeHold: Float = 1
    @State private var hud: HUDMessage? = nil
    @State private var fill = false
    @State private var sheetSite = ""
    @State private var danmakuOn = false
    @State private var onlineSubtitleOn = false
    @State private var panelError = ""
    @State private var pendingLine = ""
    @State private var failedLineID = ""
    @State private var skip = SkipProfile()
    @State private var introDone = false
    @State private var outroDone = false
    @State private var exiting = false
    @Environment(\.scenePhase) private var phase
    @AppStorage("autoplay") var autoplay = true
    @AppStorage("panelPlacement") var panelPlacement = "bottom"
    @AppStorage("hudPosition") var hudPosition = "topRight"
    @AppStorage("hudShowSpeed") var hudShowSpeed = true
    @AppStorage("hudShowBuffer") var hudShowBuffer = true
    @AppStorage("hudShowResolution") var hudShowResolution = true
    @AppStorage("hudShowQuality") var hudShowQuality = true
    @AppStorage("hudShowTime") var hudShowTime = true
    @AppStorage("hudShowSource") var hudShowSource = true
    @AppStorage("kernelMode") var kernelMode = "auto"
    @AppStorage("forwardBufferSeconds") var forwardBufferSeconds = 40
    @AppStorage("cacheBudgetMB") var cacheBudgetMB = 512
    @AppStorage("subtitleScale") var subtitleScale = 1.0
    @AppStorage("subtitleStroke") var subtitleStroke = true
    @AppStorage("subtitleColor") var subtitleColor = "white"
    @AppStorage("subtitleShiftX") var subtitleShiftX = 0.0
    @AppStorage("subtitleShiftY") var subtitleShiftY = 0.0
    @AppStorage("scrubSpanSeconds") var scrubSpan = 18
    @AppStorage("jumpStepSeconds") var jumpStep = 10
    @AppStorage("holdRate") var holdRate = 2.0
    @AppStorage("danmuOn") var danmuPreferred = false
    @AppStorage("onlineSubtitleOn") var subtitlePreferred = false
    @AppStorage("danmuAPI") var danmuAPI = ""
    @AppStorage("opensubtitlesKey") var openSubtitleKey = ""
    @AppStorage("danmakuProvider") var danmakuProvider = "auto"
    @AppStorage("subtitleProvider") var subtitleProvider = "auto"
    @AppStorage("qualityPreference") var qualityPreference = "原画优先"
    // build19：弹幕自定义样式（全部持久化，二级面板里调）
    @AppStorage("danmakuScale") var danmakuScale = 1.0
    @AppStorage("danmakuOpacity") var danmakuOpacity = 1.0
    @AppStorage("danmakuSpeed") var danmakuSpeed = "standard"
    @AppStorage("danmakuArea") var danmakuArea = "twoThirds"
    @AppStorage("danmakuDensity") var danmakuDensity = "standard"
    @AppStorage("danmakuMaxCount") var danmakuMaxCount = 90
    @AppStorage("danmakuAllowScroll") var danmakuAllowScroll = true
    @AppStorage("danmakuAllowTop") var danmakuAllowTop = true
    @AppStorage("danmakuAllowBottom") var danmakuAllowBottom = true
    @AppStorage("danmakuColorMode") var danmakuColorMode = "original"
    @AppStorage("danmakuStroke") var danmakuStroke = true
    @AppStorage("danmakuStrokeWidth") var danmakuStrokeWidth = 8.0
    @AppStorage("danmakuWeight") var danmakuWeight = "semibold"
    @AppStorage("danmakuCustomColor") var danmakuCustomColor = "white"
    @AppStorage("danmakuVerticalOffset") var danmakuVerticalOffset = 0.0
    @AppStorage("danmakuBackground") var danmakuBackground = false
    @AppStorage("danmakuBlockKeywords") var danmakuBlockKeywords = ""
    @AppStorage("danmakuMergeDuplicates") var danmakuMergeDuplicates = false
    // build19：动效相关开关（和设置页「界面与动效」一一对应）
    @AppStorage("animPlayer") var animPlayer = true
    @AppStorage("playerSubtitleAvoid") var playerSubtitleAvoid = true
    @AppStorage("hapticsEnabled") var hapticsEnabled = true
    enum Panel { case episodes, sources, speeds, info, tracks, subtitles, danmaku, danmakuStyle, skip, settings, subtitleStyle }
    private var danmakuStyle: DanmakuStyleValue {
        let window: Double
        switch danmakuSpeed {
        case "slow": window = 12.0
        case "fast": window = 6.2
        case "ultraFast": window = 4.6
        default: window = 8.5
        }
        let area: CGFloat
        switch danmakuArea {
        case "third": area = 0.33
        case "half": area = 0.5
        case "full": area = 1.0
        default: area = 0.67
        }
        let limit = max(20, min(220, danmakuMaxCount))
        return DanmakuStyleValue(scale: CGFloat(max(0.7, min(2.0, danmakuScale))),
                                 opacity: max(0.2, min(1.0, danmakuOpacity)),
                                 duration: window,
                                 area: area,
                                 maxCount: limit,
                                 allowScroll: danmakuAllowScroll,
                                 allowTop: danmakuAllowTop,
                                 allowBottom: danmakuAllowBottom,
                                 colorMode: danmakuColorMode,
                                 stroke: danmakuStroke,
                                 strokePercent: max(0, min(20, danmakuStrokeWidth)),
                                 weight: danmakuWeight,
                                 customColor: danmakuCustomColor,
                                 verticalOffset: CGFloat(max(-160, min(160, danmakuVerticalOffset))),
                                 background: danmakuBackground,
                                 blockKeywords: danmakuBlockKeywords,
                                 mergeDuplicates: danmakuMergeDuplicates,
                                 fixedDuration: 4.0)
    }
    private var canAnimate: Bool { animPlayer }
    private var subtitleLift: CGFloat { playerSubtitleAvoid ? 108 : 34 }
    private var subtitleStyle: SubtitleStyleValue {
        SubtitleStyleValue(scale: subtitleScale,
                           stroke: subtitleStroke,
                           color: SubtitleStyleValue.color(for: subtitleColor),
                           shiftX: CGFloat(subtitleShiftX),
                           shiftY: CGFloat(subtitleShiftY))
    }
    private var extrasKey: String { "\(engine.episode)|\(danmakuOn)|\(onlineSubtitleOn)|\(danmuAPI)|\(openSubtitleKey)|\(danmakuProvider)|\(subtitleProvider)" }

    private var current: Episode { session.episodes.first { $0.number == engine.episode } ?? session.show.episode(engine.episode) }
    private var source: Line? { session.lines.first { $0.id == engine.active } }
    private var next: Episode? { session.episodes.first { $0.number == engine.episode + 1 } }
    private var sourceGroups: [SiteGroup] {
        var groups: [SiteGroup] = []
        for line in session.lines where line.items[engine.episode] != nil {
            if let index = groups.firstIndex(where: { $0.site.id == line.site.id }) {
                groups[index].lines.append(line)
            } else {
                groups.append(SiteGroup(site: line.site, lines: [line]))
            }
        }
        return groups
    }
    private var panelGroup: SiteGroup? { sourceGroups.first { $0.site.id == sheetSite } ?? sourceGroups.first }
    private var panelLines: [Line] { panelGroup?.lines ?? [] }
    private var panelLineOptions: [Line] {
        var seen = Set<String>()
        return panelLines.filter { seen.insert($0.id).inserted }
    }
    private func panelLineSubtitle(_ line: Line) -> String {
        let count = "\(episodeCount([line])) 集"
        let detail = line.optionDetail(episode: engine.episode)
        return detail.isEmpty ? count : "\(count) · \(detail)"
    }
    private func episodeCount(_ lines: [Line]) -> Int { Set(lines.flatMap { $0.items.keys }).count }
    private var failedLine: Line? {
        session.lines.first { $0.id == failedLineID } ?? session.lines.first { $0.id == pendingLine } ?? source
    }
    private var sourceLabel: String {
        let drive = source.map { $0.flag.isEmpty ? $0.drive : $0.flag } ?? "线路"
        let value = [drive, engine.quality].filter { !$0.isEmpty }.joined(separator: " · ")
        return value.isEmpty ? drive : value
    }
    private var panelTitle: String {
        switch panel {
        case .episodes: return "选集 · \(session.show.displayName)"
        case .sources: return "切换源与线路"
        case .speeds: return "播放速度"
        case .info: return "影视与线路信息"
        case .tracks: return "音轨 · 视频轨 · 清晰度"
        case .subtitles: return "字幕 · 自动匹配当前集"
        case .danmaku: return "弹幕 · 自动匹配当前集"
        case .danmakuStyle: return "弹幕设置"
        case .skip: return "定位并跳过片头片尾"
        case .settings: return "全屏与播放设置"
        case .subtitleStyle: return "字幕设置"
        case nil: return ""
        }
    }
    private var inIntroRange: Bool {
        skip.introOn && skip.hasIntro && engine.elapsed >= max(0, skip.introStart - 0.2) && engine.elapsed < skip.introEnd - 0.35
    }
    private var inOutroRange: Bool {
        skip.outroOn && skip.hasOutro && engine.duration > 30 && skip.outroStart < engine.duration - 0.6 && engine.elapsed >= skip.outroStart && engine.elapsed < engine.duration - 0.7
    }
    private var skipButtonTitle: String? {
        if inIntroRange { return "跳过片头 \(clockText(max(0, skip.introEnd - engine.elapsed)))" }
        if inOutroRange { return "跳过片尾" }
        return nil
    }
    private var introRangeText: String { skip.hasIntro ? "\(clockText(skip.introStart))–\(clockText(skip.introEnd))" : "未定位" }
    private var outroRangeText: String { skip.hasOutro ? "\(clockText(skip.outroStart))–片尾" : "未定位" }
    private var activeAudioTitle: String {
        if let choice = engine.audioChoices.first(where: { $0.id == engine.selectedAudio }) { return choice.title }
        return engine.audioChoices.isEmpty ? "默认音轨" : "—"
    }
    private var activeVideoTitle: String {
        if let choice = engine.videoChoices.first(where: { $0.id == engine.selectedVideo }) { return choice.title }
        if let row = engine.trackSummary.first(where: { $0.hasPrefix("画面轨：") }) { return row.replacingOccurrences(of: "画面轨：", with: "") }
        return "默认视频轨"
    }
    private var activeSubtitleTitle: String {
        if engine.selectedSubtitle < 0 { return engine.subtitleChoices.isEmpty ? "无内嵌字幕" : "关闭" }
        return engine.subtitleChoices.first { $0.id == engine.selectedSubtitle }?.title ?? "—"
    }

    private func saveSkip() { SkipVault.save(skip, session.show.id) }
    private func resetTimer() {
        hideTask?.cancel()
        guard visible, panel == nil, !engine.paused, engine.problem == nil,
              scrubPreview == nil, !gestureActive, !holding else { return }
        hideTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled else { return }
            if canAnimate { withAnimation(.smooth(duration: 0.34)) { visible = false } } else { visible = false }
        }
    }
    private func reveal() {
        hideTask?.cancel()
        if canAnimate { withAnimation(.smooth(duration: 0.34)) { visible = true } } else { visible = true }
        resetTimer()
    }
    private func clear() {
        hideTask?.cancel()
        if canAnimate { withAnimation(.smooth(duration: 0.38)) { visible = false; panel = nil } } else { visible = false; panel = nil }
    }
    private func clearPanel() {
        if canAnimate { withAnimation(.snappy(duration: 0.28)) { panel = nil; panelError = "" } } else { panel = nil; panelError = "" }
        resetTimer()
    }
    private func choose(_ number: Int, line: String? = nil) {
        Haptics.selection()
        let keep = number == engine.episode
        let position = keep ? engine.elapsed : (session.recordHistory ? library.position(session.show, number) : 0)
        pendingLine = ""
        engine.select(number, lines: session.lines, prefer: line ?? engine.active, position: position, automatic: false)
        clear()
    }
    private func switchTo(_ line: Line) {
        pendingLine = line.id
        panelError = ""
        failedLineID = ""
        engine.select(engine.episode, lines: session.lines, prefer: line.id, position: engine.elapsed, automatic: false)
    }
    private func retryCurrent() {
        let lineID = engine.active.isEmpty ? session.preferred : engine.active
        pendingLine = ""
        engine.select(engine.episode, lines: session.lines, prefer: lineID, position: engine.elapsed, automatic: false)
    }
    private func showSources() {
        if panel == .sources { clearPanel(); return }
        let line = source ?? session.lines.first { $0.id == session.preferred } ?? session.lines.first
        sheetSite = line?.site.id ?? ""
        panelError = engine.problem ?? ""
        failedLineID = engine.active.isEmpty ? (line?.id ?? "") : engine.active
        hideTask?.cancel()
        if canAnimate { withAnimation(.snappy(duration: 0.32)) { panel = .sources } } else { panel = .sources }
    }
    private func openPanel(_ value: Panel) {
        if value == .sources { showSources(); return }
        Haptics.selection()
        if canAnimate { withAnimation(.snappy(duration: 0.32)) { panel = panel == value ? nil : value } } else { panel = panel == value ? nil : value }
        hideTask?.cancel()
    }
    private func openLogin() {
        let drive = failedLine?.drive ?? source?.drive ?? ""
        pip.detach()
        InterfaceOrientation.lock(.portrait)
        openDrives(drive)
    }
    private func exit() {
        guard !exiting else { return }
        exiting = true
        hideTask?.cancel()
        hudTask?.cancel()
        clearPanel()
        engine.checkpoint()
        pip.detach()
        // 不再等旋转回调再关：那 0.3~0.8 秒里播放器被锁成横屏内容塞在竖屏容器里，看起来就是“卡在画面”。
        // 现在同时请求转回竖屏并立刻淡出播放器，详情页马上出现并跟着窗口顺滑转正。
        InterfaceOrientation.lock(.portrait)
        if canAnimate { withAnimation(.easeOut(duration: 0.2)) { close() } } else { close() }
    }
    private func setHUD(_ value: HUDMessage?) {
        hudTask?.cancel()
        if canAnimate { withAnimation(.easeOut(duration: 0.12)) { hud = value } } else { hud = value }
    }
    private func flashHUD(_ value: HUDMessage, delay: Double = 0.85) {
        hudTask?.cancel()
        if canAnimate { withAnimation(.easeOut(duration: 0.12)) { hud = value } } else { hud = value }
        hudTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            if canAnimate { withAnimation(.easeOut(duration: 0.2)) { if hud == value { hud = nil } } } else if hud == value { hud = nil }
        }
    }
    private func scheduleHUDClear(_ delay: Double) {
        hudTask?.cancel()
        hudTask = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            if canAnimate { withAnimation(.easeOut(duration: 0.2)) { hud = nil } } else { hud = nil }
        }
    }
    private func rateText(_ value: Float) -> String { String(format: "%g×", Double(value)) }

    private func handleSingleTap() {
        if panel != nil { clearPanel(); return }
        guard engine.problem == nil else { return }
        if visible { clear() } else { reveal() }
    }
    private func handleDoubleTap() {
        guard panel == nil, engine.problem == nil else { return }
        togglePlayback()
    }
    private func togglePlayback() {
        engine.toggle()
        Haptics.impact(.light)
        flashHUD(HUDMessage(symbol: engine.paused ? "pause.fill" : "play.fill", text: engine.paused ? "已暂停" : "继续播放"), delay: 0.65)
        resetTimer()
    }
    private func jump(_ delta: Double) {
        guard engine.ready else {
            flashHUD(HUDMessage(symbol: "hourglass", text: "视频加载中"), delay: 0.7)
            return
        }
        let raw = engine.elapsed + delta
        let target = max(0, engine.duration > 0 ? min(engine.duration - 0.3, raw) : raw)
        engine.seek(target)
        let step = Int(abs(delta))
        flashHUD(HUDMessage(symbol: delta >= 0 ? "goforward" : "gobackward", text: "\(delta >= 0 ? "快进" : "后退") \(step) 秒", detail: "→ \(clockText(target))"), delay: 0.65)
        resetTimer()
    }
    private func playNext() {
        guard let next else { return }
        flashHUD(HUDMessage(symbol: "forward.end.fill", text: "正在播放 \(next.code)", detail: next.title), delay: 0.9)
        choose(next.number)
    }
    private func toggleFill() {
        if canAnimate { withAnimation(.smooth) { fill.toggle() } } else { fill.toggle() }
        updateShowPrefs { $0.fill = fill }
        flashHUD(HUDMessage(symbol: "rectangle", text: fill ? "画面填充" : "适应屏幕", detail: "本剧后续集数沿用此设置"), delay: 0.75)
        resetTimer()
    }
    private func updateShowPrefs(_ change: (inout ShowPlaybackPrefs) -> Void) {
        var prefs = ShowPlaybackVault.load(session.show.id)
        change(&prefs)
        ShowPlaybackVault.save(prefs, session.show.id)
    }
    private func togglePiP() {
        if pip.active {
            pip.stop()
            flashHUD(HUDMessage(symbol: "pip.exit", text: "已退出画中画"), delay: 0.8)
            resetTimer()
            return
        }
        if !AVPictureInPictureController.isPictureInPictureSupported() {
            flashHUD(HUDMessage(symbol: "exclamationmark.triangle.fill", text: "此设备不支持画中画"), delay: 1.2)
            return
        }
        if pip.start() {
            flashHUD(HUDMessage(symbol: "pip.enter", text: "原生画中画已开启", detail: "可返回手机主页继续看"), delay: 1.3)
        } else {
            flashHUD(HUDMessage(symbol: "pip.enter", text: "视频加载完成后可开启画中画", detail: "若系统限制，请直接返回主页自动进入"), delay: 1.4)
        }
        resetTimer()
    }

    private func beginHold() {
        guard panel == nil, engine.problem == nil, !holding else { return }
        holding = true
        hideTask?.cancel()
        rateBeforeHold = engine.rate
        if engine.paused { engine.toggle() }
        engine.setRate(Float(holdRate))
        setHUD(HUDMessage(symbol: "forward.fill", text: "\(rateText(Float(holdRate))) 快进中", detail: "松手恢复 \(rateText(rateBeforeHold))"))
    }
    private func endHold() {
        guard holding else { return }
        holding = false
        engine.setRate(rateBeforeHold)
        flashHUD(HUDMessage(symbol: "checkmark.circle.fill", text: "已恢复 \(rateText(rateBeforeHold))"), delay: 0.55)
        resetTimer()
    }
    private func beginScrub() {
        guard panel == nil, engine.problem == nil, engine.duration > 0.5 else { return }
        gestureActive = true
        hideTask?.cancel()
        scrubStart = engine.elapsed
        scrubPreview = engine.elapsed
        setHUD(HUDMessage(symbol: "goforward", text: clockText(engine.elapsed), detail: "右滑快进 · 左滑后退", fraction: engine.duration > 0 ? engine.elapsed / engine.duration : nil))
    }
    private func updateScrub(_ dx: CGFloat, _ width: CGFloat) {
        guard scrubPreview != nil, engine.duration > 0.5 else { return }
        let span = min(Double(max(3, scrubSpan)), max(engine.duration, 3))
        let ratio = Double(dx / max(width, 1))
        let target = min(max(0, scrubStart + ratio * span), engine.duration)
        scrubPreview = target
        let change = Int((target - scrubStart).rounded())
        let sign = change >= 0 ? "+" : ""
        let symbol = change >= 0 ? "goforward" : "gobackward"
        setHUD(HUDMessage(symbol: symbol, text: "\(sign)\(change)s", detail: "\(clockText(scrubStart)) → \(clockText(target))", fraction: target / engine.duration))
    }
    private func endScrub() {
        if let target = scrubPreview {
            engine.seek(target)
            flashHUD(HUDMessage(symbol: "checkmark.circle.fill", text: "已定位 \(clockText(target))"), delay: 0.55)
        } else {
            setHUD(nil)
        }
        scrubPreview = nil
        gestureActive = false
        resetTimer()
    }
    private func beginVertical(_ left: Bool) {
        guard panel == nil, engine.problem == nil else { return }
        gestureActive = true
        hideTask?.cancel()
        let raw = left ? Double(UIScreen.main.brightness) : Double(SystemVolume.shared.current())
        verticalStartValue = max(0, min(1, raw))
        updateVerticalHUD(left, verticalStartValue)
    }
    private func updateVertical(_ dy: CGFloat, _ height: CGFloat, _ left: Bool) {
        guard gestureActive else { return }
        let ratio = Double(dy / max(height, 1))
        let value = max(0, min(1, verticalStartValue - ratio * 0.9))
        if left { UIScreen.main.brightness = CGFloat(value) }
        else { SystemVolume.shared.set(Float(value)) }
        updateVerticalHUD(left, value)
    }
    private func updateVerticalHUD(_ left: Bool, _ value: Double) {
        let percent = Int((value * 100).rounded())
        let symbol: String
        if left {
            symbol = value < 0.34 ? "sun.min.fill" : "sun.max.fill"
        } else {
            symbol = value <= 0.01 ? "speaker.slash.fill" : (value < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
        }
        setHUD(HUDMessage(symbol: symbol, text: "\(percent)%", detail: left ? "左半边 · 亮度" : "右半边 · 音量", fraction: value))
    }
    private func endVertical(_ left: Bool) {
        scheduleHUDClear(0.6)
        gestureActive = false
        resetTimer()
    }

    private func autoSkipIfNeeded(_ time: Double) {
        guard engine.ready, engine.duration > 1, !engine.paused, engine.problem == nil else { return }
        if skip.introOn, skip.hasIntro, !introDone, time >= skip.introEnd - 0.35 {
            introDone = true
        }
        if skip.introOn, skip.hasIntro, !introDone, time >= skip.introStart, time < skip.introEnd - 0.35 {
            introDone = true
            engine.seek(skip.introEnd)
            flashHUD(HUDMessage(symbol: "forward.end.fill", text: "已自动跳过片头", detail: "→ \(clockText(skip.introEnd))"), delay: 0.9)
            return
        }
        if skip.outroOn, skip.hasOutro, !outroDone, engine.duration > 30, skip.outroStart < engine.duration - 0.6, time >= skip.outroStart, time < engine.duration - 0.7 {
            outroDone = true
            skipOutroNow(auto: true)
        }
    }
    private func skipIntroNow() {
        guard skip.hasIntro else {
            flashHUD(HUDMessage(symbol: "scissors", text: "请先在「跳过」里定位片头", detail: "播放到片头结束处点『当前设为片头结束』"), delay: 1.3)
            return
        }
        introDone = true
        engine.seek(skip.introEnd)
        flashHUD(HUDMessage(symbol: "forward.end.fill", text: "已跳过片头", detail: "→ \(clockText(skip.introEnd))"), delay: 0.85)
        resetTimer()
    }
    private func skipOutroNow(auto: Bool = false) {
        guard skip.hasOutro else {
            flashHUD(HUDMessage(symbol: "scissors", text: "请先在「跳过」里定位片尾", detail: "播放到片尾开始处点『当前设为片尾开始』"), delay: 1.3)
            return
        }
        outroDone = true
        if autoplay, let next {
            flashHUD(HUDMessage(symbol: "forward.end.fill", text: auto ? "已自动跳过片尾" : "已跳过片尾", detail: "下一集 \(next.code)"), delay: 0.95)
            choose(next.number)
        } else if engine.duration > 0.8 {
            flashHUD(HUDMessage(symbol: "forward.end.fill", text: auto ? "已自动跳过片尾" : "已跳过片尾"), delay: 0.85)
            engine.seek(max(0, engine.duration - 0.3))
        }
        resetTimer()
    }
    private func manualSkip() {
        if inIntroRange { skipIntroNow() }
        else if inOutroRange { skipOutroNow() }
    }
    private func setIntroStart() {
        let time = max(0, engine.elapsed)
        skip.introStart = time
        if skip.introEnd <= time + 0.5 { skip.introEnd = 0 }
        introDone = false
        saveSkip()
        flashHUD(HUDMessage(symbol: "scissors", text: "片头开始 \(clockText(time))", detail: "播放到片头结束再点「当前设为片头结束」"), delay: 1.25)
    }
    private func setIntroEnd() {
        let time = max(0, engine.elapsed)
        guard time > skip.introStart + 0.5 else {
            flashHUD(HUDMessage(symbol: "exclamationmark.triangle.fill", text: "片头结束要晚于开始", detail: "当前开始 \(clockText(skip.introStart))"), delay: 1.3)
            return
        }
        skip.introEnd = time
        skip.introOn = true
        introDone = false
        saveSkip()
        flashHUD(HUDMessage(symbol: "checkmark.circle.fill", text: "片头已定位 \(introRangeText)", detail: "之后每集自动跳过片头"), delay: 1.25)
    }
    private func setOutroStart() {
        let time = max(0, engine.elapsed)
        if engine.duration > 1, time >= engine.duration - 1 {
            flashHUD(HUDMessage(symbol: "exclamationmark.triangle.fill", text: "片尾开始需早于结尾"), delay: 1.2)
            return
        }
        skip.outroStart = time
        skip.outroOn = true
        outroDone = false
        saveSkip()
        flashHUD(HUDMessage(symbol: "checkmark.circle.fill", text: "片尾已定位 \(outroRangeText)", detail: "之后每集自动跳过片尾"), delay: 1.25)
    }
    private func toggleIntroOn() {
        skip.introOn.toggle()
        introDone = false
        saveSkip()
        flashHUD(HUDMessage(symbol: "scissors", text: "自动跳过片头 \(skip.introOn ? "已开启" : "已关闭")", detail: skip.hasIntro ? introRangeText : "还没定位片头位置"), delay: 0.95)
    }
    private func toggleOutroOn() {
        skip.outroOn.toggle()
        outroDone = false
        saveSkip()
        flashHUD(HUDMessage(symbol: "scissors", text: "自动跳过片尾 \(skip.outroOn ? "已开启" : "已关闭")", detail: skip.hasOutro ? outroRangeText : "还没定位片尾位置"), delay: 0.95)
    }
    private func defaultSkip() {
        skip.introStart = 0
        skip.introEnd = 90
        skip.introOn = true
        introDone = false
        if engine.duration > 120 {
            skip.outroStart = engine.duration - 90
            skip.outroOn = true
            outroDone = false
        } else {
            skip.outroStart = 0
        }
        saveSkip()
        flashHUD(HUDMessage(symbol: "scissors", text: "已套用 片头 90 秒", detail: skip.hasOutro ? "片尾 90 秒" : "片尾时长未知，请手动定位"), delay: 1.15)
    }
    private func clearSkip() {
        skip = SkipProfile()
        introDone = false
        outroDone = false
        saveSkip()
        flashHUD(HUDMessage(symbol: "trash", text: "已清除片头片尾定位"), delay: 0.85)
    }

    var body: some View {
        stage
            .ignoresSafeArea()
            .background(.black)
            .preferredColorScheme(.dark)
            .statusBarHidden(true)
            .persistentSystemOverlays(.automatic)
            .onAppear { handleAppear() }
            .onChange(of: phase) { (_, state: ScenePhase) in handleScenePhase(state) }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
                handleInterruption(note)
            }
            .onChange(of: engine.problem) { (_, failure: String?) in handleProblemChange(failure) }
            .onChange(of: engine.switching) { (_, switching: Bool) in handleSwitchingChange(switching) }
            .onChange(of: engine.episode) { (_, _: Int) in handleEpisodeChange() }
            .onChange(of: engine.elapsed) { _, value in autoSkipIfNeeded(value) }
            .onChange(of: engine.duration) { _, _ in autoSkipIfNeeded(engine.elapsed) }
            .onChange(of: engine.ready) { _, ok in handleReadyChange(ok) }
            .onChange(of: engine.paused) { _, _ in resetTimer() }
            .onChange(of: pip.failure) { _, value in handlePiPFailure(value) }
            .onDisappear { handleDisappear() }
    }

    private var stage: some View {
        GeometryReader { proxy in stageContent(proxy) }
    }

    private func stageContent(_ proxy: GeometryProxy) -> some View {
        // 退出过程中锁定横屏布局，避免旋转回竖屏时播放器内部重排造成卡顿/撕裂。
        let wide = exiting || proxy.size.width >= proxy.size.height
        let size = wide ? proxy.size : CGSize(width: max(proxy.size.width, proxy.size.height), height: min(proxy.size.width, proxy.size.height))
        return content(size)
            .frame(width: size.width, height: size.height)
            .modifier(BackEdges(active: true) { if panel != nil { clearPanel() } else { exit() } })
            .rotationEffect(.degrees(wide ? 0 : 90))
            .frame(width: proxy.size.width, height: proxy.size.height)
    }

    private func handleAppear() {
        pip.bind(engine: engine.engine)
        keepAudioSessionAlive()
        let prefs = ShowPlaybackVault.load(session.show.id)
        fill = prefs.fill ?? false
        danmakuOn = prefs.danmakuOn ?? danmuPreferred
        onlineSubtitleOn = prefs.onlineSubtitleOn ?? subtitlePreferred
        if let savedRate = prefs.rate, savedRate >= 0.5 { engine.setRate(savedRate) }
        engine.setPreferredTracks(subtitleTitle: prefs.subtitleTitle, audioTitle: prefs.audioTitle)
        beginPlayback()
    }

    private func handleScenePhase(_ state: ScenePhase) {
        engine.checkpoint()
        guard state == .active else { return }
        keepAudioSessionAlive()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if interruptedByVoice {
                interruptedByVoice = false
                interruptedWhilePlaying = false
                engine.resumeAfterInterruption(resumeWasPlaying: true)
            } else {
                engine.recoverAfterForeground()
            }
        }
    }

    private func handleEpisodeChange() {
        introDone = false
        outroDone = false
    }

    private func handleReadyChange(_ ok: Bool) {
        if ok { autoSkipIfNeeded(engine.elapsed) }
    }

    private func handlePiPFailure(_ value: String?) {
        guard let value, !value.isEmpty else { return }
        pip.failure = nil
        flashHUD(HUDMessage(symbol: "exclamationmark.triangle.fill", text: "画中画启动失败", detail: value), delay: 1.5)
    }

    private func handleDisappear() {
        hideTask?.cancel()
        hudTask?.cancel()
        pip.detach()
        engine.stop()
        InterfaceOrientation.lock(.portrait)
    }

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            // 发语音/来电打断时，内核可能先把状态切成 paused；画中画仍活跃也视为“原本在播放”，结束后要自动续上，避免 PiP 几秒后消失并报失败。
            interruptedWhilePlaying = engine.ready && engine.problem == nil && !engine.isFinished && (!engine.paused || pip.active)
            interruptedByVoice = interruptedWhilePlaying
            return
        }
        keepAudioSessionAlive()
        let wasPlaying = interruptedWhilePlaying
        interruptedWhilePlaying = false
        interruptedByVoice = false
        let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt
        let shouldResume = optionsRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            engine.resumeAfterInterruption(resumeWasPlaying: wasPlaying || shouldResume)
        }
    }

    private func handleProblemChange(_ failure: String?) {
        guard let failure else { return }
        reveal()
        if panel == .sources && failedLineID.isEmpty {
            failedLineID = engine.active
            panelError = failure
        }
    }
    private func handleSwitchingChange(_ switching: Bool) {
        guard !switching, !pendingLine.isEmpty else { return }
        let target = pendingLine
        if engine.problem == nil && engine.active == target {
            let line = session.lines.first(where: { $0.id == target })
            pendingLine = ""
            panelError = ""
            if canAnimate { withAnimation(.snappy(duration: 0.28)) { panel = nil } } else { panel = nil }
            let detail: String = line.map { "\($0.site.name) · \($0.drive)" } ?? ""
            flashHUD(HUDMessage(symbol: "checkmark.circle.fill", text: "已切换线路", detail: detail), delay: 0.9)
            resetTimer()
        } else if let failure = engine.problem {
            failedLineID = target
            pendingLine = ""
            panelError = failure
        }
    }
    private func keepAudioSessionAlive() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay, .allowBluetoothA2DP])
        try? session.setActive(true)
    }

    private func beginPlayback() {
        skip = SkipVault.load(session.show.id)
        pip.restore = { InterfaceOrientation.lock(.landscape) }
        InterfaceOrientation.lock(.landscape)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { InterfaceOrientation.lock(.landscape) }
        let episodes = session.episodes
        let show = session.show
        let transport = engine
        let shelf = library
        let auto = autoplay
        let recordsHistory = session.recordHistory
        transport.configure(api: api, save: { number, time, length, line in
            guard recordsHistory else { return }
            let ep = episodes.first { $0.number == number } ?? show.episode(number)
            shelf.remember(Watch(show: show, episode: ep, seconds: time, duration: length, source: line))
        }, end: { [weak transport] number in
            if auto, let index = episodes.firstIndex(where: { $0.number == number }), index + 1 < episodes.count {
                let following = episodes[index + 1].number
                let line = transport?.active ?? ""
                // 自动连播只延续当前这一条线路；线路没有下一集就停下，不自动跳到别的源/网盘/清晰度。
                if let activeLine = session.lines.first(where: { $0.id == line }), activeLine.items[following] != nil {
                    transport?.select(following, lines: session.lines, prefer: line, position: 0, automatic: false)
                    clear()
                } else {
                    reveal()
                }
            } else {
                reveal()
            }
        })
        let startPosition = session.recordHistory ? library.position(session.show, session.start) : 0
        transport.select(session.start, lines: session.lines, prefer: session.preferred, position: startPosition, automatic: false)
    }

    @ViewBuilder private var textLayers: some View {
        SubtitleOverlay(cues: engine.subtitleCues, time: engine.elapsed, active: engine.selectedSubtitle >= 0, style: subtitleStyle, bottomInset: visible ? subtitleLift : 34)
            .allowsHitTesting(false)
        DanmakuOverlay(comments: extras.danmaku, time: engine.elapsed, playing: !engine.paused,
                       rate: Double(engine.rate), active: danmakuOn, topInset: 58, style: danmakuStyle)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        OnlineSubtitleOverlay(cues: extras.onlineSubs, time: engine.elapsed, active: onlineSubtitleOn, style: subtitleStyle, bottomInset: visible ? subtitleLift : 34)
    }
    private func content(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Color.black
            AetherVideo(engine: engine.engine, fill: fill)
                .allowsHitTesting(false)
            if visible {
                LinearGradient(colors: [.black.opacity(0.72), .clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false).transition(.opacity)
            }
            textLayers.zIndex(1)
            PlayerGestureView(enabled: engine.problem == nil,
                              onSingleTap: handleSingleTap,
                              onDoubleTap: handleDoubleTap,
                              onLongPressStart: beginHold,
                              onLongPressEnd: endHold,
                              onScrubBegan: beginScrub,
                              onScrubChanged: updateScrub,
                              onScrubEnded: endScrub,
                              onVerticalBegan: beginVertical,
                              onVerticalChanged: updateVertical,
                              onVerticalEnded: endVertical)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(engine.problem == nil)
                .accessibilityHidden(true)
            logoView(size)
            if visible {
                header.frame(maxWidth: .infinity).padding(.horizontal, 36).padding(.top, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
                if panel == nil {
                    controls.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.horizontal, 36).padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            if engine.problem == nil, !hudItems.isEmpty {
                hudStrip
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: hudAlignment)
                    .padding(.top, visible ? 62 : 16).padding(.bottom, visible ? 94 : 24).padding(.horizontal, 26)
                    .allowsHitTesting(false).transition(.opacity).zIndex(2)
            }
            if visible, panel != nil {
                ZStack(alignment: panelPlacement == "right" ? .trailing : .bottom) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { clearPanel() }
                    selection
                        .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: panelPlacement == "right" ? .trailing : .bottom)
                .padding(.horizontal, panelPlacement == "right" ? 12 : 16)
                .padding(.top, panelPlacement == "right" ? 12 : 10)
                .padding(.bottom, panelPlacement == "right" ? 12 : (panel == .episodes ? 0 : 10))
                .transition(.move(edge: panelPlacement == "right" ? .trailing : .bottom).combined(with: .opacity))
                .zIndex(5)
            }
            if engine.buffering && engine.problem == nil && panel == nil {
                bufferingView.allowsHitTesting(false).transition(.opacity).zIndex(4)
            }
            if let failure = engine.problem, panel == nil {
                failureOverlay(failure).transition(.scale.combined(with: .opacity)).zIndex(6)
            }
            if let hud {
                PlayHUD(symbol: hud.symbol, text: hud.text, detail: hud.detail, fraction: hud.fraction)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, visible ? 68 : 26)
                    .allowsHitTesting(false).transition(.opacity).zIndex(8)
            }
        }
        .animation(canAnimate ? .easeInOut(duration: 0.22) : nil, value: engine.buffering)
        .animation(canAnimate ? .smooth(duration: 0.26) : nil, value: engine.problem)
        .animation(canAnimate ? .smooth(duration: 0.26) : nil, value: engine.episode)
        .animation(canAnimate ? .smooth(duration: 0.24) : nil, value: engine.paused)
        .animation(canAnimate ? .smooth(duration: 0.24) : nil, value: engine.active)
        .animation(canAnimate ? .smooth(duration: 0.24) : nil, value: engine.rate)
        .animation(canAnimate ? .smooth(duration: 0.34) : nil, value: visible)
        .task(id: engine.episode) {
            // 有 TMDB 逐集剧照就用剧照；没有的集回退整剧背景/海报。只预热当前集前后几张，滑动顺滑不卡。
            let eps = session.episodes
            let index = eps.firstIndex { $0.number == engine.episode } ?? 0
            let lower = max(0, index - 2), upper = min(eps.count, index + 4)
            let stills: [URL?] = lower < upper ? (lower..<upper).map { eps[$0].still } : []
            await ImagePool.shared.warm([session.show.backdrop ?? session.show.poster] + stills)
        }
        .task(id: extrasKey) {
            await extras.refresh(show: session.show, episode: engine.episode, danmakuOn: danmakuOn,
                                 subtitleOn: onlineSubtitleOn, danmuAPI: danmuAPI, openSubKey: openSubtitleKey,
                                 danmakuProvider: danmakuProvider, subtitleProvider: subtitleProvider, catDanmaku: catDanmakuEntries)
        }
    }

    private func logoView(_ size: CGSize) -> some View {
        Artwork(url: session.show.logo, wordmark: session.show.title)
            .frame(width: min(250, size.width * 0.28), height: 64)
            .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
            .scaleEffect(visible ? 1 : 0.58, anchor: .bottomLeading)
            .offset(x: visible ? 36 : 24, y: size.height - (visible ? 158 : 82))
            .allowsHitTesting(false)
    }
    private var bufferingView: some View {
        VStack(spacing: 10) {
            ProgressView().tint(.white)
            Text("正在加载 \(source?.optionTitle ?? "线路")\(engine.quality.isEmpty ? "" : " · \(engine.quality)")…")
                .font(.caption).foregroundStyle(.white.opacity(0.72))
                .opacity(visible ? 0 : 1)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
    private var header: some View {
        HStack(spacing: 10) {
            CapsuleAction(symbol: "chevron.left", title: "退出播放") { exit() }
            if let title = skipButtonTitle {
                CapsuleAction(symbol: "forward.end.fill", title: title, selected: true) { manualSkip() }
            }
            Spacer(minLength: 8)
            Text(current.label).font(.system(size: 14, weight: .semibold)).lineLimit(1).frame(maxWidth: 230, alignment: .trailing)
            CapsuleAction(symbol: pip.active ? "pip.exit" : "pip.enter", title: pip.active ? "退出画中画" : "画中画", selected: pip.active) { togglePiP() }
            CapsuleAction(symbol: fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", title: fill ? "填充" : "适配") { toggleFill() }
        }
    }
    private var controls: some View {
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                Text(clockText(engine.elapsed)).monospacedDigit().font(.caption).frame(width: 50, alignment: .leading)
                GlassProgressBar(value: min(engine.elapsed, max(0, engine.duration)),
                                 duration: engine.duration,
                                 buffered: engine.bufferedTime,
                                 enabled: engine.ready && engine.duration > 0,
                                 onScrub: { _ in resetTimer() },
                                 onCommit: { target in
                                     if engine.ready { engine.seek(target) }
                                     resetTimer()
                                 })
                Text(clockText(engine.duration)).monospacedDigit().font(.caption).frame(width: 50, alignment: .trailing)
            }
            HStack(spacing: 6) {
                controlIcon(engine.paused ? "play.fill" : "pause.fill") { togglePlayback() }
                controlIcon("gobackward") { jump(-Double(jumpStep)) }
                controlIcon("goforward") { jump(Double(jumpStep)) }
                if next != nil { controlIcon("forward.end.fill") { playNext() } }
                Spacer(minLength: 6)
                Button { showSources() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: driveSymbol(source?.drive ?? ""))
                        Text(sourceLabel).lineLimit(1)
                    }.font(.system(size: 12.5, weight: .bold)).padding(.horizontal, 9).frame(height: 36).glass(12)
                }.buttonStyle(Press())
                Button(rateText(engine.rate)) { openPanel(.speeds) }
                    .font(.system(size: 12.5, weight: .bold)).padding(.horizontal, 8).frame(height: 36).glass(12).buttonStyle(Press())
                controlLabel("跳过", symbol: "scissors") { openPanel(.skip) }
                controlLabel("音轨", symbol: "waveform") { openPanel(.tracks) }
                controlLabel("字幕", symbol: "captions.bubble") { openPanel(.subtitles) }
                controlLabel("弹幕", symbol: "text.bubble") { openPanel(.danmaku) }
                controlLabel("信息", symbol: "info.circle") { openPanel(.info) }
                controlLabel("选集", symbol: "rectangle.stack") { openPanel(.episodes) }
                controlLabel("设置", symbol: "gearshape") { openPanel(.settings) }
            }
        }
        .frame(maxWidth: 1180)
    }
    private func controlIcon(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .frame(width: 40, height: 36).contentShape(Rectangle())
        }.buttonStyle(Press())
    }
    private func controlLabel(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 11.5, weight: .bold))
                Text(title).font(.system(size: 12.5, weight: .bold)).lineLimit(1)
            }.padding(.horizontal, 8).frame(height: 36).glass(12)
        }.buttonStyle(Press())
    }

    @ViewBuilder private var selection: some View {
        if panel == .episodes {
            // 参考 Emby / Yamby：选集只保留每集的剧照、名称、简介，不再有外层黑框和「收起」条；点空白处关闭。
            panelContent
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if panel == .info {
            // 信息直接做成小块半透明浮层，不做整条大面板，不挡住正在看的画面。
            panelContent
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if panel == .subtitleStyle || panel == .danmakuStyle {
                        Button {
                            if canAnimate { withAnimation(.snappy(duration: 0.26)) { panel = .settings } } else { panel = .settings }
                        } label: {
                            Label("设置", systemImage: "chevron.left").font(.footnote.bold()).foregroundStyle(.white.opacity(0.82))
                                .padding(.horizontal, 10).frame(height: 30).glass(10)
                        }.buttonStyle(Press())
                    }
                    Text(panelTitle).font(.system(size: 15, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Button { clearPanel() } label: {
                        Label("收起", systemImage: "chevron.down").font(.footnote.bold()).foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 10).frame(height: 30).glass(10)
                    }.buttonStyle(Press())
                }
                panelContent
            }
            .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 12)
            .frame(maxWidth: panelPlacement == "right" ? 430 : 980, alignment: .leading)
            .glass(22)
            .animation(canAnimate ? .snappy(duration: 0.26) : nil, value: panel)
        }
    }
    @ViewBuilder private var panelContent: some View {
        switch panel {
        case .episodes:
            episodesPanel
        case .sources:
            sourcesPanel
        case .speeds:
            speedsPanel
        case .info:
            infoPanel
        case .tracks:
            tracksPanel
        case .subtitles:
            subtitlesPanel
        case .danmaku:
            danmakuPanel
        case .danmakuStyle:
            danmakuStylePanel
        case .skip:
            skipPanel
        case .settings:
            settingsPanel
        case .subtitleStyle:
            subtitleStylePanel
        case nil:
            EmptyView()
        }
    }
    private var episodesPanel: some View {
        let side = panelPlacement == "right"
        let cardWidth: CGFloat = side ? 246 : 184
        let cardHeight = cardWidth * 0.5625 + 68
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(session.episodes) { ep in
                        Button { choose(ep.number) } label: {
                            playerEpisodeCard(ep, width: cardWidth)
                        }.buttonStyle(Press()).id(ep.number)
                    }
                }.padding(.top, 2).padding(.horizontal, 1)
            }
            .frame(height: cardHeight + 2)
            .task(id: "\(engine.episode)-\(session.episodes.count)") {
                // 打开选集 / 切集后自动定位到当前播放集（靠左，不让它居中），不从第一集开始。
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                if canAnimate {
                    withAnimation(.easeInOut(duration: 0.22)) { reader.scrollTo(engine.episode, anchor: .leading) }
                } else {
                    reader.scrollTo(engine.episode, anchor: .leading)
                }
            }
        }
    }
    /// 全屏选集卡：沿用详情页画风，剧照 + 完整集名 + 分集简介都在卡片下方，透明玻璃无大黑底板。
    private func playerEpisodeCard(_ ep: Episode, width: CGFloat) -> some View {
        let selected = ep.number == engine.episode
        let stillH = width * 0.5625
        let fullName = ep.label
        let overview = ep.overview.trimmed
        return VStack(alignment: .leading, spacing: 0) {
            Artwork(url: session.show.artwork(for: ep), fallback: session.show.poster)
                .frame(width: width, height: stillH)
                .clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(fullName).font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(selected ? Color.rose : .white)
                    .lineLimit(1).truncationMode(.tail).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                Text(overview.isEmpty ? "TMDB 暂无本集简介" : overview)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(overview.isEmpty ? 0.42 : 0.72))
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 7).padding(.top, 5).padding(.bottom, 6)
        }
        .frame(width: width, alignment: .leading)
        .background(selected ? Color.rose.opacity(0.15) : Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(selected ? Color.rose.opacity(0.9) : Color.white.opacity(0.14), lineWidth: selected ? 1.4 : 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    private var sourcesPanel: some View {
        FitHeightScroll(maxHeight: panelPlacement == "right" ? 470 : 300) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: driveSymbol(source?.drive ?? "")).font(.system(size: 12, weight: .bold)).foregroundStyle(Color.rose)
                    Text(source.map { "\($0.site.name) · \($0.optionTitle)" } ?? "选择播放线路")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text("源 \(sourceGroups.count) 个 · 线路 \(sourceGroups.reduce(0) { $0 + $1.lines.count }) 条")
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text("解析偏好").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.52))
                    ForEach(["原画优先", "代理优先"], id: \.self) { value in
                        let icon = value == "原画优先" ? "sparkles.tv" : "arrow.triangle.2.circlepath"
                        Button {
                            qualityPreference = value
                            flashHUD(HUDMessage(symbol: "slider.horizontal.3", text: "解析偏好：\(value)", detail: "仅决定同一条线路返回多条清晰度时的默认优先，不会隐藏可选线路"), delay: 1.1)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: icon).font(.system(size: 10, weight: .bold))
                                Text(value).font(.system(size: 11, weight: .bold))
                            }.padding(.horizontal, 9).frame(height: 26).glass(10, selected: qualityPreference == value)
                        }.buttonStyle(Press())
                    }
                    Spacer(minLength: 0)
                    if !pendingLine.isEmpty || engine.switching { ProgressView().controlSize(.mini) }
                }
                sourceStepRow("1", "选源", subtitle: "每个源可播集数 / 接口线路数") {
                    ForEach(sourceGroups) { group in
                        let selected = panelGroup?.site.id == group.site.id
                        Button {
                            panelError = ""
                            failedLineID = ""
                            let pick = { sheetSite = group.site.id }
                            if canAnimate { withAnimation(.snappy(duration: 0.22)) { pick() } } else { pick() }
                        } label: {
                            sourceImageCard(selected: selected, title: group.site.name,
                                            subtitle: "\(episodeCount(group.lines)) 集 · \(group.lines.count) 条线路",
                                            symbol: "square.stack.3d.up.fill", width: 154)
                        }.buttonStyle(Press())
                    }
                }
                sourceStepRow("2", "线路 / 画质", subtitle: "\(panelGroup?.site.name ?? "当前源") 接口下全部 \(panelLineOptions.count) 个选项") {
                    ForEach(panelLineOptions) { line in
                        let selected = pendingLine.isEmpty ? line.id == engine.active : line.id == pendingLine
                        Button {
                            failedLineID = ""
                            switchTo(line)
                        } label: {
                            sourceLineCard(selected: selected, title: line.optionTitle,
                                           subtitle: panelLineSubtitle(line),
                                           symbol: driveSymbol(line.drive), width: 156)
                        }.buttonStyle(Press())
                    }
                }
                if !engine.qualityChoices.isEmpty {
                    sourceStepRow("3", "清晰度", subtitle: "当前线路解析出的 \(engine.qualityChoices.count) 条画质") {
                        ForEach(Array(engine.qualityChoices.enumerated()), id: \.offset) { index, name in
                            let selected = engine.qualityIndex == index
                            Button {
                                guard !selected else { return }
                                engine.selectQuality(index)
                                flashHUD(HUDMessage(symbol: "sparkles.tv", text: "正在切换清晰度", detail: name), delay: 0.9)
                            } label: {
                                sourceLineCard(selected: selected, title: name,
                                               subtitle: "当前线路 · 第 \(index + 1) 路",
                                               symbol: selected ? "checkmark.circle.fill" : "sparkles.tv", width: 124)
                            }.buttonStyle(Press())
                        }
                    }
                }
                if !pendingLine.isEmpty || engine.switching {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在连接 \(failedLine?.site.name ?? source?.site.name ?? "") · \(failedLine?.optionTitle ?? source?.optionTitle ?? "")…")
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if !panelError.isEmpty { panelErrorView }
            }
        }
    }
    private func sourceStepRow<Content: View>(_ step: String, _ title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(step).font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                        .frame(width: 16, height: 16).background(Color.rose, in: Circle())
                    Text(title).font(.system(size: 12, weight: .bold))
                }
                Text(subtitle).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.48)).lineLimit(2)
            }.frame(width: 62, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { content() }.padding(.vertical, 1).padding(.horizontal, 1)
            }
        }
    }
    private func sourceImageCard(selected: Bool, title: String, subtitle: String, symbol: String, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Artwork(url: session.show.poster ?? session.show.backdrop, fallback: session.show.backdrop)
                .frame(width: width, height: 62).clipped()
            LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                    Text(title).font(.system(size: 12.5, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.rose) }
                }
                Text(subtitle).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.74)).lineLimit(1)
            }.padding(.horizontal, 9)
        }
        .frame(width: width, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(selected ? Color.rose : Color.white.opacity(0.16), lineWidth: selected ? 1.6 : 0.7))
    }
    private func sourceLineCard(selected: Bool, title: String, subtitle: String, symbol: String, width: CGFloat) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold)).foregroundStyle(selected ? Color.rose : .white.opacity(0.85))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .bold)).lineLimit(1).minimumScaleFactor(0.78)
                Text(subtitle).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9).frame(width: width, height: 62)
        .glass(11, selected: selected)
    }
    private func providerChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .bold)).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 30).glass(10, selected: selected)
        }.buttonStyle(Press())
    }
    private var subtitlesPanel: some View {
        FitHeightScroll(maxHeight: panelPlacement == "right" ? 380 : 238) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: "captions.bubble").foregroundStyle(Color.rose)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(onlineSubtitleOn ? (extras.subtitleSource.isEmpty ? "正在自动匹配当前集…" : extras.subtitleSource) : "在线字幕已关闭")
                            .font(.system(size: 13, weight: .bold)).lineLimit(1)
                        Text(onlineSubtitleOn ? extras.subtitleStatus : "开启后自动匹配当前集的在线字幕；也保留音轨里的内嵌字幕")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.62)).lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button {
                        onlineSubtitleOn.toggle(); subtitlePreferred = onlineSubtitleOn
                        if onlineSubtitleOn {
                            engine.selectSubtitle(-1)
                            engine.rememberSubtitle("")
                            updateShowPrefs { $0.onlineSubtitleOn = true; $0.subtitleTitle = "" }
                        } else {
                            updateShowPrefs { $0.onlineSubtitleOn = false }
                        }
                        flashHUD(HUDMessage(symbol: "captions.bubble", text: onlineSubtitleOn ? "在线字幕已开启" : "在线字幕已关闭", detail: "本剧后续集数沿用此设置"), delay: 0.9)
                    } label: {
                        Text(onlineSubtitleOn ? "关闭" : "开启").font(.system(size: 12, weight: .bold))
                            .padding(.horizontal, 12).frame(height: 30).glass(11, selected: onlineSubtitleOn)
                    }.buttonStyle(Press())
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("字幕源（内置 3 个 + 自动）").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.64))
                        Spacer(minLength: 0)
                        if onlineSubtitleOn {
                            Button { extras.refresh(show: session.show, episode: engine.episode, danmakuOn: danmakuOn, subtitleOn: true, danmuAPI: danmuAPI, openSubKey: openSubtitleKey, danmakuProvider: danmakuProvider, subtitleProvider: subtitleProvider, catDanmaku: catDanmakuEntries) } label: {
                                Label("重新匹配", systemImage: "arrow.clockwise").font(.system(size: 10.5, weight: .bold))
                                    .padding(.horizontal, 9).frame(height: 28).glass(9)
                            }.buttonStyle(Press())
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(OnlineSubtitleProvider.allCases) { item in
                                providerChip(item.title, selected: subtitleProvider == item.rawValue) {
                                    subtitleProvider = item.rawValue
                                    if !onlineSubtitleOn {
                                        onlineSubtitleOn = true; subtitlePreferred = true
                                        engine.selectSubtitle(-1); engine.rememberSubtitle("")
                                        updateShowPrefs { $0.onlineSubtitleOn = true; $0.subtitleTitle = "" }
                                    }
                                }
                            }
                        }
                    }
                    Text("TSDB 免 Key（按 TMDB 分集精确匹配）、B站 CC 免 Key、OpenSubtitles（填免费 Key）；自动模式按 TSDB → B站 → OpenSubtitles 依次尝试。")
                        .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.46)).lineLimit(2)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("OpenSubtitles API Key（手动输入，免费注册后填一次长期缓存）").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.64))
                    HStack(spacing: 7) {
                        TextField("粘贴免费 API Key；使用 TSDB / B站 CC 可留空", text: $openSubtitleKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(.system(size: 11.5)).padding(.horizontal, 10).frame(height: 34).panel(10)
                        Button("保存并匹配") {
                            onlineSubtitleOn = true; subtitlePreferred = true
                            engine.selectSubtitle(-1); engine.rememberSubtitle("")
                            updateShowPrefs { $0.onlineSubtitleOn = true; $0.subtitleTitle = "" }
                            extras.refresh(show: session.show, episode: engine.episode, danmakuOn: danmakuOn, subtitleOn: true, danmuAPI: danmuAPI, openSubKey: openSubtitleKey, danmakuProvider: danmakuProvider, subtitleProvider: subtitleProvider, catDanmaku: catDanmakuEntries)
                        }.font(.system(size: 11.5, weight: .bold)).padding(.horizontal, 10).frame(height: 34).glass(10).buttonStyle(Press())
                    }
                }
                if !engine.subtitleChoices.isEmpty {
                    Text("当前内嵌字幕：\(activeSubtitleTitle)（可在「音轨」里切换/关闭）").font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }.padding(.vertical, 2)
        }
    }
    private var catDanmakuEntries: [CatDanmaku] { api?.danmaku ?? [] }
    private var catNativeEntries: [CatDanmaku] { OnlineContent.rankedCatDanmaku(catDanmakuEntries, shell: false) }
    private var catShellEntries: [CatDanmaku] { OnlineContent.rankedCatDanmaku(catDanmakuEntries, shell: true) }
    private var danmakuProviders: [OnlineDanmakuProvider] {
        OnlineDanmakuProvider.allCases.filter { item in
            switch item {
            case .catNative: return !catNativeEntries.isEmpty
            case .catShell: return !catShellEntries.isEmpty
            default: return true
            }
        }
    }
    private var catBestDanmakuEntry: CatDanmaku? { catNativeEntries.first ?? catShellEntries.first }
    private var danmakuPanel: some View {
        FitHeightScroll(maxHeight: panelPlacement == "right" ? 360 : 238) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: "text.bubble").foregroundStyle(Color.rose)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(danmakuOn ? (extras.danmakuSource.isEmpty ? "正在自动匹配当前集弹幕…" : extras.danmakuSource) : "弹幕已关闭")
                            .font(.system(size: 13, weight: .bold)).lineLimit(1)
                        Text(danmakuOn ? extras.danmakuStatus : "开启后按剧名 + 季数 + 集数自动匹配内置弹幕源")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.62)).lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button {
                        if canAnimate { withAnimation(.snappy(duration: 0.28)) { panel = .danmakuStyle } } else { panel = .danmakuStyle }
                    } label: {
                        Label("弹幕设置", systemImage: "slider.horizontal.3").font(.system(size: 11.5, weight: .bold))
                            .padding(.horizontal, 10).frame(height: 30).glass(11)
                    }.buttonStyle(Press())
                    Button {
                        danmakuOn.toggle(); danmuPreferred = danmakuOn
                        Haptics.selection()
                        updateShowPrefs { $0.danmakuOn = danmakuOn }
                        flashHUD(HUDMessage(symbol: "text.bubble", text: danmakuOn ? "弹幕已开启" : "弹幕已关闭", detail: "本剧后续集数沿用此设置"), delay: 0.9)
                    } label: {
                        Text(danmakuOn ? "关闭" : "开启").font(.system(size: 12, weight: .bold))
                            .padding(.horizontal, 12).frame(height: 30).glass(11, selected: danmakuOn)
                    }.buttonStyle(Press())
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("弹幕源（内置 + 猫源 + 自定义）").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.64))
                        Spacer(minLength: 0)
                        if danmakuOn {
                            Button { extras.refresh(show: session.show, episode: engine.episode, danmakuOn: true, subtitleOn: onlineSubtitleOn, danmuAPI: danmuAPI, openSubKey: openSubtitleKey, danmakuProvider: danmakuProvider, subtitleProvider: subtitleProvider, catDanmaku: catDanmakuEntries) } label: {
                                Label("重新匹配", systemImage: "arrow.clockwise").font(.system(size: 10.5, weight: .bold))
                                    .padding(.horizontal, 9).frame(height: 28).glass(9)
                            }.buttonStyle(Press())
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(danmakuProviders) { item in
                                providerChip(item.title, selected: danmakuProvider == item.rawValue) {
                                    danmakuProvider = item.rawValue
                                    if !danmakuOn {
                                        danmakuOn = true; danmuPreferred = true
                                        updateShowPrefs { $0.danmakuOn = true }
                                    }
                                }
                            }
                        }
                    }
                    if !catDanmakuEntries.isEmpty {
                        Text("已读取猫源弹幕接口 \(catDanmakuEntries.count) 个：自带源 \(catNativeEntries.count) 个、空壳 \(catShellEntries.count) 个\(catBestDanmakuEntry.map { "；自动优先选用「\($0.name)」" } ?? "")。")
                            .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(2)
                    } else {
                        Text("当前猫源配置里没有读到 danmaku 接口；可用内置 B站/腾讯视频或手填自定义接口。")
                            .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.46)).lineLimit(2)
                    }
                    Text("自动模式顺序：猫源自带源（最完整的优先）→ B站 → 腾讯视频 → 自定义（有填时）→ 猫源空壳。")
                        .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.46)).lineLimit(2)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("自定义弹弹Play兼容接口（手动输入，例如自己部署的 danmu_api）").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.64))
                    HStack(spacing: 7) {
                        TextField("https://你的域名/TOKEN（选择「自定义接口」时使用）", text: $danmuAPI)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(.system(size: 11.5)).padding(.horizontal, 10).frame(height: 34).panel(10)
                        Button("保存并匹配") {
                            danmakuOn = true; danmuPreferred = true
                            updateShowPrefs { $0.danmakuOn = true }
                            extras.refresh(show: session.show, episode: engine.episode, danmakuOn: true, subtitleOn: onlineSubtitleOn, danmuAPI: danmuAPI, openSubKey: openSubtitleKey, danmakuProvider: danmakuProvider, subtitleProvider: subtitleProvider, catDanmaku: catDanmakuEntries)
                        }.font(.system(size: 11.5, weight: .bold)).padding(.horizontal, 10).frame(height: 34).glass(10).buttonStyle(Press())
                    }
                }
            }.padding(.vertical, 2)
        }
    }
    /// 弹幕专属二级设置面板：密度、字号、透明度、速度、区域、字重、颜色、描边、位置、背景、屏蔽词等全部自由调。
    private var danmakuStylePanel: some View {
        FitHeightScroll(maxHeight: panelPlacement == "right" ? 520 : 292) {
            VStack(alignment: .leading, spacing: 11) {
                settingSection("同屏密度（同时显示上限 \(danmakuMaxCount) 条）") {
                    settingIntChips([30, 60, 90, 140, 200], suffix: "条", selected: danmakuMaxCount) { danmakuMaxCount = $0 }
                    HStack(spacing: 8) {
                        Text("疏").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.52))
                        Slider(value: Binding(get: { Double(danmakuMaxCount) }, set: { danmakuMaxCount = Int($0) }),
                               in: 20...220, step: 10).tint(Color.rose)
                        Text("密").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white.opacity(0.52))
                    }.frame(height: 24)
                }
                settingSection("字号") {
                    HStack(spacing: 10) {
                        Slider(value: $danmakuScale, in: 0.75...1.8, step: 0.05).tint(Color.rose)
                        Text("\(Int((danmakuScale * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.76)).frame(width: 44, alignment: .trailing)
                    }.frame(height: 28)
                }
                settingSection("不透明度") {
                    HStack(spacing: 10) {
                        Slider(value: $danmakuOpacity, in: 0.2...1.0, step: 0.05).tint(Color.rose)
                        Text("\(Int((danmakuOpacity * 100).rounded()))%")
                            .font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.76)).frame(width: 44, alignment: .trailing)
                    }.frame(height: 28)
                }
                settingSection("滚动速度") {
                    settingChips([("slow", "慢"), ("standard", "标准"), ("fast", "快"), ("ultraFast", "极速")], selected: danmakuSpeed) { danmakuSpeed = $0 }
                }
                settingSection("显示区域") {
                    settingChips([("third", "1/3 屏"), ("half", "1/2 屏"), ("twoThirds", "2/3 屏"), ("full", "全屏")], selected: danmakuArea) { danmakuArea = $0 }
                }
                settingSection("字体字重") {
                    settingChips([("regular", "常规"), ("semibold", "加粗"), ("heavy", "特粗")], selected: danmakuWeight) { danmakuWeight = $0 }
                }
                settingSection("显示类型") {
                    HStack(spacing: 6) {
                        hudToggle("滚动", $danmakuAllowScroll, "arrow.right")
                        hudToggle("顶部", $danmakuAllowTop, "arrow.up.to.line")
                        hudToggle("底部", $danmakuAllowBottom, "arrow.down.to.line")
                    }
                }
                settingSection("弹幕颜色") {
                    settingChips([("original", "原彩色"), ("white", "统一白色"), ("custom", "自选颜色")], selected: danmakuColorMode) { danmakuColorMode = $0 }
                    if danmakuColorMode == "custom" {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(SubtitleStyleValue.palette, id: \.id) { item in
                                    Button { danmakuCustomColor = item.id } label: {
                                        HStack(spacing: 5) {
                                            Circle().fill(item.color).frame(width: 13, height: 13)
                                                .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 0.6))
                                            Text(item.name).font(.system(size: 12, weight: .bold)).lineLimit(1)
                                        }.padding(.horizontal, 10).frame(height: 30).glass(10, selected: danmakuCustomColor == item.id)
                                    }.buttonStyle(Press())
                                }
                            }
                        }
                    }
                }
                settingSection("描边与背景") {
                    HStack(spacing: 6) {
                        hudToggle("保留描边", $danmakuStroke, "textformat")
                        hudToggle("半透明底", $danmakuBackground, "rectangle.fill")
                    }
                    if danmakuStroke {
                        settingChips([("4", "细"), ("8", "标准"), ("12", "粗"), ("16", "超粗")],
                                     selected: String(Int(danmakuStrokeWidth.rounded()))) { value in
                            danmakuStrokeWidth = Double(value) ?? 8
                        }
                    }
                }
                settingSection("弹幕整体位置（负值上移 / 正值下移）") {
                    HStack(spacing: 10) {
                        Slider(value: $danmakuVerticalOffset, in: -140...140, step: 5).tint(Color.rose)
                        Text(danmakuOffsetLabel)
                            .font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.76)).frame(width: 62, alignment: .trailing)
                    }.frame(height: 28)
                }
                settingSection("重复与屏蔽") {
                    HStack(spacing: 6) {
                        hudToggle("合并重复刷屏", $danmakuMergeDuplicates, "square.stack.3d.down.right")
                    }
                    TextField("关键词屏蔽：空格或逗号分隔，例如 广告 前排 打卡", text: $danmakuBlockKeywords)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.system(size: 11.5)).padding(.horizontal, 10).frame(height: 34).panel(10)
                    Text("设置实时生效并自动记住；屏蔽词会同时从屏幕弹幕里过滤掉。")
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.52)).lineSpacing(1.5)
                }
                HStack(spacing: 10) {
                    Text("弹幕样式对所有剧集和猫源弹幕生效。")
                        .font(.caption2).foregroundStyle(.white.opacity(0.56)).lineLimit(2)
                    Spacer(minLength: 6)
                    Button {
                        if canAnimate { withAnimation(.snappy) { resetDanmakuStyle() } } else { resetDanmakuStyle() }
                        flashHUD(HUDMessage(symbol: "arrow.counterclockwise", text: "弹幕样式已恢复默认"), delay: 0.8)
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise").font(.system(size: 11.5, weight: .bold))
                            .padding(.horizontal, 10).frame(height: 30).glass(10)
                    }.buttonStyle(Press())
                }
            }
        }
    }
    private var danmakuOffsetLabel: String {
        if abs(danmakuVerticalOffset) < 0.5 { return "默认" }
        let value = Int(abs(danmakuVerticalOffset))
        return danmakuVerticalOffset < 0 ? "上移 \(value)pt" : "下移 \(value)pt"
    }
    private func resetDanmakuStyle() {
        danmakuScale = 1.0
        danmakuOpacity = 1.0
        danmakuSpeed = "standard"
        danmakuArea = "twoThirds"
        danmakuDensity = "standard"
        danmakuMaxCount = 90
        danmakuAllowScroll = true
        danmakuAllowTop = true
        danmakuAllowBottom = true
        danmakuColorMode = "original"
        danmakuStroke = true
        danmakuStrokeWidth = 8.0
        danmakuWeight = "semibold"
        danmakuCustomColor = "white"
        danmakuVerticalOffset = 0.0
        danmakuBackground = false
        danmakuBlockKeywords = ""
        danmakuMergeDuplicates = false
    }
    private var panelErrorView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(panelError).font(.footnote).foregroundStyle(.white.opacity(0.9)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                if let line = failedLine { Button("重试 \(line.site.name) · \(line.optionTitle)") { switchTo(line) } }
                if isAuthorizationProblem(panelError) { Button("去网盘登录") { openLogin() } }
                Spacer(minLength: 0)
            }.font(.footnote.bold()).foregroundStyle(Color.rose)
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    private var speedsPanel: some View {
        FitHeightScroll(maxHeight: panelPlacement == "right" ? 220 : 108) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("当前倍速").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { value in
                                Button(rateText(value)) {
                                    engine.setRate(value)
                                    updateShowPrefs { $0.rate = value }
                                    clearPanel()
                                    flashHUD(HUDMessage(symbol: "speedometer", text: "播放速度 \(rateText(value))", detail: "本剧后续集数沿用此倍速"), delay: 0.8)
                                    resetTimer()
                                }.font(.subheadline.bold()).padding(.horizontal, 13).frame(height: 36).panel(12, selected: engine.rate == value).buttonStyle(Press())
                            }
                        }.padding(.vertical, 1)
                    }
                }
                HStack(spacing: 8) {
                    Text("长按快进倍速").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([1.5, 2.0, 3.0, 4.0], id: \.self) { value in
                                Button(rateText(Float(value))) {
                                    holdRate = value
                                    flashHUD(HUDMessage(symbol: "forward.fill", text: "长按快进 \(rateText(Float(value)))", detail: "按住屏幕时使用，松手恢复当前倍速"), delay: 0.9)
                                    resetTimer()
                                }.font(.subheadline.bold()).padding(.horizontal, 13).frame(height: 36).panel(12, selected: abs(holdRate - value) < 0.01).buttonStyle(Press())
                            }
                        }.padding(.vertical, 1)
                    }
                }
            }.padding(.vertical, 1)
        }
    }
    private var tracksPanel: some View {
        FitHeightScroll(maxHeight: 200) {
            VStack(alignment: .leading, spacing: 7) {
                trackRow(title: "音轨", choices: engine.audioChoices, selected: engine.selectedAudio, offTitle: nil,
                         emptyText: "默认音轨（此视频只有一条音轨）") { id in
                    engine.selectAudio(id)
                    let title = engine.audioChoices.first { $0.id == id }?.title ?? "音轨 \(id + 1)"
                    engine.rememberAudio(title)
                    updateShowPrefs { $0.audioTitle = title }
                    flashHUD(HUDMessage(symbol: "waveform", text: "已切换音轨", detail: "\(title) · 本剧后续集数沿用"), delay: 1.0)
                }
                trackRow(title: "视频轨", choices: engine.videoChoices, selected: engine.selectedVideo, offTitle: nil,
                         emptyText: "默认画面轨（只有一条画面轨，可在下一行切清晰度）") { id in
                    engine.selectVideo(id)
                    let title = engine.videoChoices.first { $0.id == id }?.title ?? "视频轨 \(id + 1)"
                    flashHUD(HUDMessage(symbol: "film", text: "已切换视频轨", detail: title), delay: 0.9)
                }
                HStack(alignment: .center, spacing: 8) {
                    Text("清晰度").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                    if engine.qualityChoices.isEmpty {
                        Text("正在解析清晰度…").font(.caption).foregroundStyle(.white.opacity(0.55))
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(Array(engine.qualityChoices.enumerated()), id: \.offset) { index, name in
                                    trackChip(name, selected: engine.qualityIndex == index) {
                                        guard engine.qualityIndex != index else { return }
                                        engine.selectQuality(index)
                                        flashHUD(HUDMessage(symbol: "arrow.triangle.2.circlepath", text: "正在切换清晰度", detail: name), delay: 0.9)
                                    }
                                }
                            }
                        }
                    }
                }
                trackRow(title: "字幕", choices: engine.subtitleChoices, selected: engine.selectedSubtitle, offTitle: "关闭",
                         emptyText: "此视频无内嵌字幕") { id in
                    engine.selectSubtitle(id)
                    let title = id < 0 ? "" : (engine.subtitleChoices.first { $0.id == id }?.title ?? "")
                    engine.rememberSubtitle(title)
                    if id >= 0 {
                        onlineSubtitleOn = false; subtitlePreferred = false
                        updateShowPrefs { $0.onlineSubtitleOn = false; $0.subtitleTitle = title }
                    } else {
                        updateShowPrefs { $0.subtitleTitle = "" }
                    }
                    flashHUD(HUDMessage(symbol: "captions.bubble", text: "字幕：\(id < 0 ? "关闭" : (title.isEmpty ? "字幕" : title))", detail: "本剧后续集数沿用此字幕设置"), delay: 1.0)
                }
                if !engine.trackSummary.isEmpty {
                    Text(engine.trackSummary.joined(separator: " · ")).font(.caption2).foregroundStyle(.white.opacity(0.56)).lineLimit(1)
                }
            }
        }
    }
    private func trackRow(title: String, choices: [TrackChoice], selected: Int, offTitle: String?, emptyText: String, action: @escaping (Int) -> Void) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            if choices.isEmpty && offTitle == nil {
                Text(emptyText).font(.caption).foregroundStyle(.white.opacity(0.56)).lineLimit(1)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        if let offTitle { trackChip(offTitle, selected: selected < 0) { action(-1) } }
                        ForEach(choices) { choice in
                            trackChip(choice.title, selected: selected == choice.id) { action(choice.id) }
                        }
                    }
                }
            }
        }
    }
    private func trackChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .bold)).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 30).glass(11, selected: selected)
        }.buttonStyle(Press())
    }
    private var skipPanel: some View {
        let layout = panelPlacement == "right"
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text("片头").font(.subheadline.bold())
                        Text(introRangeText).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.rose.opacity(skip.introOn && skip.hasIntro ? 0.24 : 0.08), in: Capsule())
                            .foregroundStyle(Color.white.opacity(skip.introOn && skip.hasIntro ? 1 : 0.62))
                        Spacer(minLength: 4)
                        Button { toggleIntroOn() } label: {
                            Label(skip.introOn ? "自动跳过 开" : "自动跳过 关", systemImage: skip.introOn ? "checkmark.circle.fill" : "circle")
                                .font(.caption.bold()).foregroundStyle(skip.introOn ? Color.rose : Color.white.opacity(0.55))
                        }.buttonStyle(Press())
                    }
                    HStack(spacing: 7) {
                        Button("当前设为片头开始") { setIntroStart() }.font(.caption.bold()).padding(.horizontal, 10).frame(height: 30).panel(11).buttonStyle(Press())
                        Button("当前设为片头结束") { setIntroEnd() }.font(.caption.bold()).padding(.horizontal, 10).frame(height: 30).panel(11).buttonStyle(Press())
                    }
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).panel(14)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text("片尾").font(.subheadline.bold())
                        Text(outroRangeText).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.rose.opacity(skip.outroOn && skip.hasOutro ? 0.24 : 0.08), in: Capsule())
                            .foregroundStyle(Color.white.opacity(skip.outroOn && skip.hasOutro ? 1 : 0.62))
                        Spacer(minLength: 4)
                        Button { toggleOutroOn() } label: {
                            Label(skip.outroOn ? "自动跳过 开" : "自动跳过 关", systemImage: skip.outroOn ? "checkmark.circle.fill" : "circle")
                                .font(.caption.bold()).foregroundStyle(skip.outroOn ? Color.rose : Color.white.opacity(0.55))
                        }.buttonStyle(Press())
                    }
                    HStack(spacing: 7) {
                        Button("当前设为片尾开始") { setOutroStart() }.font(.caption.bold()).padding(.horizontal, 10).frame(height: 30).panel(11).buttonStyle(Press())
                        Text("结束位置 = 片尾").font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).panel(14)
            }
            HStack(spacing: 10) {
                Text("播放到片头最后一秒点「当前设为片头结束」，之后自动跳过；片尾同理，每集生效。")
                    .font(.caption2).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                Spacer(minLength: 0)
                Button("默认 90 秒") { defaultSkip() }.font(.caption.bold()).foregroundStyle(Color.rose).buttonStyle(Press())
                Button("清除定位") { clearSkip() }.font(.caption.bold()).foregroundStyle(.secondary).buttonStyle(Press())
            }
        }
    }
    private var infoPanel: some View {
        let quality = [engine.quality.isEmpty ? (engine.streamInfo?.quality ?? "") : engine.quality, engine.resolution]
            .filter { !$0.trimmed.isEmpty }.joined(separator: " · ")
        let line = [source?.site.name, source?.optionTitle, (source?.drive != source?.optionTitle ? source?.drive : nil)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let size = [engine.streamInfo?.size ?? "", engine.bytesTransferred > 0 ? "已下载 \(formatBytes(engine.bytesTransferred))" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let rows: [(String, String)] = [
            ("视频名称", session.show.displayName),
            ("当前剧集", current.label),
            ("画面清晰度", quality.isEmpty ? "解析中" : quality),
            ("下载速度", formatSpeed(engine.speed)),
            ("网络码率", String(format: "%.2f Mbps", max(0, engine.speed) * 8)),
            ("播放线路", line.isEmpty ? "—" : line),
            ("文件大小", size.isEmpty ? "—" : size)
        ]
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(row.0 + "：").font(.system(size: 12.5, weight: .bold)).foregroundStyle(.white.opacity(0.62))
                    Text(row.1).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 360, alignment: .leading)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
    }
    private func infoRow(_ label: String, _ value: String) -> some View {
        let clean = value.trimmed
        return HStack(alignment: .top, spacing: 10) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
            Text(clean.isEmpty ? "—" : clean).font(.caption).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
            Spacer(minLength: 0)
        }
    }
    // MARK: - 全屏设置（内核 / 缓存 / 面板 / HUD / 手势 / 字幕）
    private var hudAlignment: Alignment {
        switch hudPosition {
        case "topLeft": return .topLeading
        case "bottomLeft": return .bottomLeading
        case "bottomRight": return .bottomTrailing
        default: return .topTrailing
        }
    }
    private var hudItems: [String] {
        var items: [String] = []
        if hudShowSpeed { items.append("↓ \(formatSpeed(engine.speed))") }
        if hudShowBuffer { items.append(String(format: "缓冲 %.1fs", engine.bufferSeconds)) }
        if hudShowResolution, !engine.resolution.isEmpty { items.append(engine.resolution) }
        if hudShowQuality, !engine.quality.isEmpty { items.append(engine.quality) }
        if hudShowTime, engine.duration > 0 { items.append("\(clockText(engine.elapsed)) / \(clockText(engine.duration))") }
        if hudShowSource, !sourceLabel.isEmpty { items.append(sourceLabel) }
        return items
    }
    private var hudStrip: some View {
        HStack(spacing: 8) {
            ForEach(Array(hudItems.enumerated()), id: \.offset) { _, item in
                Text(item).monospacedDigit().lineLimit(1)
            }
        }
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(.white.opacity(0.94))
        .padding(.horizontal, 11).frame(height: 28)
        .glass(14)
    }
    private var settingsPanel: some View {
        FitHeightScroll(maxHeight: panelPlacement == "right" ? 520 : 232) {
            VStack(alignment: .leading, spacing: 10) {
                settingSection("播放内核") {
                    settingChips([("auto", "Aether 自动"), ("hardware", "硬件优先"), ("software", "软件解码")], selected: kernelMode) { mode in
                        kernelMode = mode
                        UserDefaults.standard.set(mode != "software", forKey: "hardwareDecode")
                        engine.applyPlaybackSettings()
                        flashHUD(HUDMessage(symbol: "cpu", text: "已切换内核", detail: mode == "software" ? "Aether 软件解码" : (mode == "hardware" ? "硬件优先" : "Aether 自动")), delay: 1.0)
                    }
                }
                settingSection("缓存（决定进度条灰条长度）") {
                    settingIntChips([30, 60, 120, 180, 300, 600], suffix: "秒", selected: forwardBufferSeconds) { value in
                        forwardBufferSeconds = value
                        engine.applyPlaybackSettings()
                        flashHUD(HUDMessage(symbol: "arrow.down.to.line", text: "前向缓存 \(value) 秒", detail: "灰条会缓存更多内容"), delay: 0.95)
                    }
                }
                settingSection("磁盘缓存上限") {
                    settingIntChips([512, 1024, 2048, 4096, 8192], suffix: "MB", selected: cacheBudgetMB) { value in
                        cacheBudgetMB = value
                        engine.applyPlaybackSettings()
                        flashHUD(HUDMessage(symbol: "internaldrive", text: "磁盘缓存 \(value >= 1024 ? "\(value / 1024) GB" : "\(value) MB")"), delay: 0.85)
                    }
                }
                settingSection("全屏面板位置") {
                    settingChips([("bottom", "底部面板"), ("right", "右侧面板")], selected: panelPlacement) { value in
                        panelPlacement = value
                        flashHUD(HUDMessage(symbol: value == "right" ? "sidebar.right" : "rectangle.bottomthird.inset.filled", text: value == "right" ? "选源/设置面板：右侧" : "选源/设置面板：底部"), delay: 0.8)
                    }
                }
                settingSection("全屏 HUD 位置") {
                    settingChips([("topLeft", "左上"), ("topRight", "右上"), ("bottomLeft", "左下"), ("bottomRight", "右下")], selected: hudPosition) { hudPosition = $0 }
                }
                settingSection("全屏 HUD 显示项") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 6)], spacing: 6) {
                        hudToggle("下载速度", $hudShowSpeed, "speedometer")
                        hudToggle("缓冲时长", $hudShowBuffer, "hourglass")
                        hudToggle("分辨率", $hudShowResolution, "rectangle.inset.filled")
                        hudToggle("清晰度", $hudShowQuality, "sparkles.tv")
                        hudToggle("播放时间", $hudShowTime, "clock")
                        hudToggle("当前线路", $hudShowSource, "square.stack.3d.up")
                    }
                }
                settingSection("手势快进区间 / 步长 / 长按倍速") {
                    settingIntChips([10, 18, 30, 45, 60], suffix: "秒/整屏", selected: scrubSpan) { scrubSpan = $0 }
                    settingIntChips([5, 10, 15, 30, 60], suffix: "秒/点按", selected: jumpStep) { jumpStep = $0 }
                    settingChips([("1.5", "1.5×"), ("2.0", "2×"), ("3.0", "3×"), ("4.0", "4×")], selected: String(format: "%.1f", holdRate)) { value in
                        if let rate = Double(value) { holdRate = rate }
                    }
                }
                settingSection("字幕") {
                    Button {
                        if canAnimate { withAnimation(.snappy) { panel = .subtitleStyle } } else { panel = .subtitleStyle }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "captions.bubble").font(.system(size: 12, weight: .bold))
                            Text("字幕设置").font(.system(size: 12.5, weight: .bold))
                            Spacer(minLength: 8)
                            Text("字号 · 描边 · 颜色 · 位置").font(.system(size: 11)).foregroundStyle(.white.opacity(0.58)).lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                        }
                        .padding(.horizontal, 11).frame(height: 34)
                        .frame(maxWidth: .infinity)
                        .glass(10)
                    }.buttonStyle(Press())
                }
                Text("提示：原画优先/代理优先已移到「选源」面板；内核 / 缓存修改会热重载并保留当前进度。字幕样式在「字幕设置」里单独调整。")
                    .font(.caption2).foregroundStyle(.white.opacity(0.6)).lineSpacing(2)
            }
        }
    }
    private var subtitleStylePanel: some View {
        let sizePreset = subtitleScale < 0.95 ? "0.85" : (subtitleScale < 1.15 ? "1.0" : (subtitleScale < 1.4 ? "1.25" : "1.5"))
        return FitHeightScroll(maxHeight: panelPlacement == "right" ? 520 : 292) {
            VStack(alignment: .leading, spacing: 11) {
                settingSection("字幕大小") {
                    settingChips([("0.85", "小"), ("1.0", "标准"), ("1.25", "大"), ("1.5", "超大")], selected: sizePreset) { value in
                        if let scale = Double(value) { subtitleScale = scale }
                    }
                }
                settingSection("描边") {
                    settingChips([("on", "保留描边"), ("off", "取消描边")], selected: subtitleStroke ? "on" : "off") { value in
                        subtitleStroke = value == "on"
                    }
                }
                settingSection("字体颜色") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(SubtitleStyleValue.palette, id: \.id) { item in
                                Button { subtitleColor = item.id } label: {
                                    HStack(spacing: 5) {
                                        Circle().fill(item.color).frame(width: 13, height: 13)
                                            .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 0.6))
                                        Text(item.name).font(.system(size: 12, weight: .bold)).lineLimit(1)
                                    }.padding(.horizontal, 10).frame(height: 30).glass(10, selected: subtitleColor == item.id)
                                }.buttonStyle(Press())
                            }
                        }
                    }
                }
                settingSection("字幕位置（快捷）") {
                    settingChips([("bottom", "底部默认"), ("middle", "画面居中"), ("top", "画面上方")], selected: subtitleVerticalPreset) { value in
                        if canAnimate { withAnimation(.snappy) {
                            switch value {
                            case "bottom": subtitleShiftY = 0
                            case "middle": subtitleShiftY = -190
                            default: subtitleShiftY = -360
                            }
                        } } else {
                            switch value {
                            case "bottom": subtitleShiftY = 0
                            case "middle": subtitleShiftY = -190
                            default: subtitleShiftY = -360
                            }
                        }
                    }
                }
                settingSection("位置微调（上下左右挪移）") {
                    HStack(spacing: 6) {
                        nudgeButton("上移", "arrow.up", dx: 0, dy: -20)
                        nudgeButton("下移", "arrow.down", dx: 0, dy: 20)
                        nudgeButton("左移", "arrow.left", dx: -24, dy: 0)
                        nudgeButton("右移", "arrow.right", dx: 24, dy: 0)
                        Button {
                            if canAnimate { withAnimation(.snappy) { subtitleShiftX = 0; subtitleShiftY = 0 } } else { subtitleShiftX = 0; subtitleShiftY = 0 }
                        } label: {
                            Text("重置").font(.system(size: 12, weight: .bold)).lineLimit(1)
                                .padding(.horizontal, 10).frame(height: 30).glass(10)
                        }.buttonStyle(Press())
                    }
                    Text("当前偏移：水平 \(Int(subtitleShiftX)) pt，垂直 \(Int(subtitleShiftY)) pt（正数向右 / 向下，每点一次移动 20pt 左右）")
                        .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)).lineSpacing(1.5)
                }
                Text("内嵌字幕与在线字幕共用这套样式，设置自动记住，对所有剧集生效。")
                    .font(.caption2).foregroundStyle(.white.opacity(0.58)).lineSpacing(1.5)
            }
        }
    }
    private var subtitleVerticalPreset: String {
        if subtitleShiftY > -95 { return "bottom" }
        if subtitleShiftY > -275 { return "middle" }
        return "top"
    }
    private func nudgeButton(_ title: String, _ symbol: String, dx: Double, dy: Double) -> some View {
        Button {
            let apply = {
                subtitleShiftX = min(360, max(-360, subtitleShiftX + dx))
                subtitleShiftY = min(360, max(-360, subtitleShiftY + dy))
            }
            if canAnimate { withAnimation(.snappy) { apply() } } else { apply() }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 12, weight: .bold)).lineLimit(1)
            }.padding(.horizontal, 9).frame(height: 30).glass(10)
        }.buttonStyle(Press())
    }

    private func settingSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.bold()).foregroundStyle(.white.opacity(0.64))
            content()
        }
    }
    private func settingChips(_ items: [(String, String)], selected: String, action: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button { action(item.0) } label: {
                        Text(item.1).font(.system(size: 12, weight: .bold)).lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 30).glass(10, selected: selected == item.0)
                    }.buttonStyle(Press())
                }
            }
        }
    }
    private func settingIntChips(_ values: [Int], suffix: String, selected: Int, action: @escaping (Int) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(values, id: \.self) { value in
                    Button { action(value) } label: {
                        Text("\(value)\(suffix)").font(.system(size: 12, weight: .bold)).lineLimit(1)
                            .padding(.horizontal, 10).frame(height: 30).glass(10, selected: selected == value)
                    }.buttonStyle(Press())
                }
            }
        }
    }
    private func hudToggle(_ title: String, _ binding: Binding<Bool>, _ symbol: String) -> some View {
        Button { binding.wrappedValue.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: binding.wrappedValue ? "checkmark.circle.fill" : "circle").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(binding.wrappedValue ? Color.rose : .white.opacity(0.5))
                Text(title).font(.system(size: 11, weight: .bold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 30).frame(maxWidth: .infinity)
            .glass(10, selected: binding.wrappedValue)
        }.buttonStyle(Press())
    }

    private func failureOverlay(_ failure: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: isAuthorizationProblem(failure) ? "lock.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 26, weight: .semibold)).foregroundStyle(Color.rose)
            Text(failure).font(.subheadline).multilineTextAlignment(.center).lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
            Text("当前线路：\(failedLine?.site.name ?? source?.site.name ?? "") · \(failedLine?.optionTitle ?? source?.optionTitle ?? "")\(engine.quality.isEmpty ? "" : " · \(engine.quality)")")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 18) {
                Button("重试") { retryCurrent() }
                Button("换源") { showSources() }
                if engine.qualityChoices.count > 1 { Button("切清晰度") { openPanel(.tracks) } }
                if isAuthorizationProblem(failure) { Button("去网盘登录") { openLogin() } }
                Button("退出") { exit() }
            }.font(.subheadline.bold()).foregroundStyle(Color.rose)
        }.padding(18).frame(maxWidth: 500)
            .glass(22)
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


/// 自定义进度条：支持点击直接定位、按住拖动预览；白色已播、灰条为已缓存前向内容。
/// 拖动状态完全留在本组件内部，不驱动父级全屏视图重绘，4K 下拖动也能顺滑跟手。
struct GlassProgressBar: View {
    let value: Double
    let duration: Double
    let buffered: Double
    let enabled: Bool
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var dragTime: Double? = nil
    @State private var lastNotify = Date.distantPast

    private func fraction(_ x: CGFloat, _ width: CGFloat) -> Double {
        guard width > 1 else { return 0 }
        return max(0, min(1, Double(x / width)))
    }
    private func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60) }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let total = max(0.1, duration)
            let shown = dragTime ?? value
            let progress = CGFloat(max(0, min(1, shown / total)))
            let cached = max(progress, CGFloat(max(0, min(1, buffered / total))))
            let dragging = dragTime != nil
            let knob: CGFloat = dragging ? 17 : 12
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16)).frame(height: dragging ? 9 : 5)
                Capsule().fill(Color.white.opacity(0.42)).frame(width: width * cached, height: dragging ? 9 : 5)
                Capsule().fill(Color.rose).frame(width: width * progress, height: dragging ? 9 : 5)
                Circle().fill(Color.white).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: max(0, min(width - knob, width * progress - knob / 2)))
                if let dragTime {
                    Text(clock(dragTime)).font(.system(size: 11, weight: .bold)).monospacedDigit()
                        .padding(.horizontal, 8).frame(height: 24)
                        .glassCapsule()
                        .overlay(Capsule().stroke(Color.rose.opacity(0.7), lineWidth: 0.8))
                        .position(x: max(34, min(width - 34, width * progress)), y: -10)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard enabled else { return }
                        let target = fraction(gesture.location.x, width) * duration
                        dragTime = target
                        if Date().timeIntervalSince(lastNotify) > 0.3 {
                            lastNotify = Date()
                            onScrub(target)
                        }
                    }
                    .onEnded { gesture in
                        guard enabled else { dragTime = nil; return }
                        let target = dragTime ?? fraction(gesture.location.x, width) * duration
                        dragTime = nil
                        onScrub(target)
                        onCommit(target)
                    }
            )
            .opacity(enabled ? 1 : 0.45)
        }
        .frame(height: 30)
    }
}

/// 全屏字幕样式：字号、描边开关、字体颜色、整块字幕的上下左右偏移；内嵌字幕和在线字幕共用。
struct SubtitleStyleValue {
    var scale: Double = 1.0
    var stroke: Bool = true
    var color: Color = .white
    var shiftX: CGFloat = 0
    var shiftY: CGFloat = 0

    struct ColorOption: Identifiable {
        let id: String
        let name: String
        let color: Color
    }
    static let palette: [ColorOption] = [
        ColorOption(id: "white", name: "白", color: Color(red: 0.98, green: 0.98, blue: 0.98)),
        ColorOption(id: "yellow", name: "黄", color: Color(red: 1.0, green: 0.86, blue: 0.30)),
        ColorOption(id: "cyan", name: "青", color: Color(red: 0.45, green: 0.90, blue: 1.0)),
        ColorOption(id: "green", name: "绿", color: Color(red: 0.56, green: 0.95, blue: 0.56)),
        ColorOption(id: "pink", name: "粉", color: Color(red: 1.0, green: 0.62, blue: 0.78)),
        ColorOption(id: "orange", name: "橙", color: Color(red: 1.0, green: 0.66, blue: 0.32)),
        ColorOption(id: "blue", name: "蓝", color: Color(red: 0.58, green: 0.74, blue: 1.0))
    ]
    static func color(for id: String) -> Color {
        palette.first { $0.id == id }?.color ?? .white
    }
}

/// AetherEngine 只负责解出字幕 cue，宿主必须自己把 cue 画到画面上；这里统一渲染文本、富文本和 PGS 图形字幕。
struct SubtitleOverlay: View {
    let cues: [SubtitleCue]
    let time: Double
    let active: Bool
    let style: SubtitleStyleValue
    let bottomInset: CGFloat

    private var current: SubtitleCue? {
        guard active, !cues.isEmpty else { return nil }
        return cues.last { $0.startTime <= time + 0.06 && $0.endTime >= time - 0.06 }
    }
    private var baseSize: CGFloat { CGFloat(22 * max(0.6, style.scale)) }

    var body: some View {
        GeometryReader { geo in
            if let cue = current {
                switch cue.body {
                case .text(let value):
                    textView(Text(value), top: (cue.placement?.alignment ?? 0) >= 7)
                case .richText(let runs):
                    textView(Text(attributed(runs)), top: (cue.placement?.alignment ?? 0) >= 7)
                case .image(let image):
                    imageView(image, in: geo.size)
                }
            }
        }
    }
    @ViewBuilder private func textView(_ text: Text, top: Bool) -> some View {
        text
            .font(.system(size: baseSize, weight: .bold))
            .foregroundStyle(style.color)
            .multilineTextAlignment(.center)
            .shadow(color: .black.opacity(style.stroke ? 0.95 : 0), radius: 3, x: 0, y: 2)
            .shadow(color: .black.opacity(style.stroke ? 0.65 : 0), radius: 8, x: 0, y: 0)
            .padding(.horizontal, 26).padding(.vertical, 5)
            .background(style.stroke ? Color.black.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: top ? .top : .bottom)
            .padding(.top, top ? 56 : 0)
            .padding(.bottom, top ? 0 : bottomInset)
            .offset(x: style.shiftX, y: style.shiftY)
    }
    private func attributed(_ runs: [SubtitleTextRun]) -> AttributedString {
        var out = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            if let color = run.color {
                part.foregroundColor = Color(red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255)
            } else {
                // 字幕源没单独指定颜色时，跟随用户选的字体颜色（默认白色）。
                part.foregroundColor = style.color
            }
            var font = Font.system(size: baseSize, weight: run.isBold ? .heavy : .bold)
            if run.isItalic { font = font.italic() }
            part.font = font
            if run.isUnderlined { part.underlineStyle = .single }
            if run.isStruckThrough { part.strikethroughStyle = .single }
            out += part
        }
        return out
    }
    private func imageView(_ subtitle: SubtitleImage, in size: CGSize) -> some View {
        let rect = subtitle.position
        let width = max(1, rect.width * size.width)
        let height = max(1, rect.height * size.height)
        return Image(decorative: subtitle.cgImage, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: height)
            .position(x: rect.midX * size.width, y: rect.midY * size.height)
            .offset(x: style.shiftX, y: style.shiftY)
    }
}
