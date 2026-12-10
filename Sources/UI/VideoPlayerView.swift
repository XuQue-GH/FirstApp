import SwiftUI
import UIKit
import AVKit
import AVFoundation
import QuartzCore
import MobileVLCKit

// MARK: - 循环与画面模式

enum VideoLoopMode: String, CaseIterable, Identifiable {
    case off = "关闭"
    case one = "单曲"
    case all = "列表"
    var id: String { rawValue }
}

enum VideoFillMode: String, CaseIterable, Identifiable {
    case fit = "适应"
    case fill = "填充"
    var id: String { rawValue }
}

// MARK: - 播放器模型

/// 一个视频页的全部状态。
/// 播放内核从 AVPlayer 换成 MobileVLCKit：解密出来的临时文件直接交给 VLC，
/// 这样 MKV、AVI、RMVB 这类 AVFoundation 解不了的封装也能播放。
/// 进度由 VLC 的 0.25 秒定时器与 timeChanged 回调更新到一个非 @Published 的
/// currentTime；进度条用本地插值 + TimelineView 刷新，不再每帧调用 VLC。
final class VideoPlayerModel: NSObject, ObservableObject {
    let vault: Vault
    let item: VaultItem

    let player = VLCMediaPlayer()

    @Published private(set) var isLoaded = false
    @Published private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isReady = false
    @Published private(set) var isDecrypting = true
    @Published private(set) var failed = false
    @Published private(set) var isBuffering = false
    @Published private(set) var reachedEnd = false
    /// 用户主动定位后让暂停中的进度条重画一次；播放中的常规刷新不碰它。
    @Published private(set) var seekRevision = 0

    @Published var rate: Float = 1
    @Published var isMuted = false {
        didSet { player.audio?.isMuted = isMuted }
    }
    @Published var loopMode: VideoLoopMode = .off
    @Published var fillMode: VideoFillMode = .fit {
        didSet { applyFillMode() }
    }
    @Published var showControls = true
    @Published var showPlaybackSheet = false
    @Published var showPlaylist = false
    @Published var dragging = false
    @Published var dragValue: Double = 0
    @Published var scrubRate: Double = 1

    private var scrubStart: Double = 0

    /// 列表循环播完时由页面接到下一段
    var onAdvance: (() -> Void)?

    private let delegateProxy = VLCDelegateProxy()
    private var url: URL?
    private var drawableView: UIView?
    private var pendingStart = false
    private var started = false
    private var stopping = false
    private var ignoreStopUntil: Date?
    private var timer: Timer?
    private var timeLockUntil: Date?
    private var lastPosition: Double = 0
    private var lastTimeValue: Double = 0
    private var lastTimeUpdateAt: CFTimeInterval = CACurrentMediaTime()
    private var liveRate: Float = 1
    private var appliedScaleFactor: Float = -1
    private var audioActive = false
    private var wasPlaying = false
    private var hideTask: Task<Void, Never>?
    private var readyTask: Task<Void, Never>?
    private var watchdog: DispatchWorkItem?
    private var loadID = UUID()
    private var interruptObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var resumeAfterInterruption = false

    private static let rateKey = "video.playbackRate"

    init(vault: Vault, item: VaultItem) {
        self.vault = vault
        self.item = item
        duration = max(0, item.duration ?? 0)
        super.init()

        delegateProxy.model = self
        player.delegate = delegateProxy
        player.scaleFactor = 0

        let saved = UserDefaults.standard.double(forKey: Self.rateKey)
        if saved >= 0.5, saved <= 2.0 {
            rate = Float(saved)
        }

        registerAudioObservers()
    }

    deinit {
        timer?.invalidate()
        watchdog?.cancel()
        if let interruptObserver { NotificationCenter.default.removeObserver(interruptObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        player.delegate = nil
        player.stop()
    }

    // MARK: 加载与停止

    @MainActor
    func load() async {
        stop(removeFile: false)
        let id = UUID()
        loadID = id
        failed = false
        isDecrypting = true
        isLoaded = false
        isReady = false
        isBuffering = true
        reachedEnd = false
        setCurrentTime(0)
        duration = max(0, item.duration ?? 0)

        // 相邻页只是暂停时保留已解密文件，回来直接复用，避免重复解密整个视频。
        if let cached = self.url, FileManager.default.fileExists(atPath: cached.path) {
            self.isDecrypting = false
            self.isLoaded = true
            self.isBuffering = true
            self.player.media = VLCMedia(url: cached)
            if self.drawableView != nil {
                self.beginPlayback()
            } else {
                self.pendingStart = true
            }
            return
        }

        let url = await Task.detached(priority: .userInitiated) { [vault, item] () -> URL? in
            vault.makeTempPlaintext(for: item, ext: "mov")
        }.value

        await MainActor.run { [weak self] in
            guard let self else { return }
            guard self.loadID == id else {
                if let url { try? FileManager.default.removeItem(at: url) }
                return
            }
            guard let url else {
                self.isDecrypting = false
                self.isBuffering = false
                self.failed = true
                return
            }
            self.url = url
            self.isDecrypting = false
            self.isLoaded = true
            self.isBuffering = true
            self.player.media = VLCMedia(url: url)
            if self.drawableView != nil {
                self.beginPlayback()
            } else {
                self.pendingStart = true
            }
        }
    }

    func retry() {
        stop()
        Task { await load() }
    }

    func attach(_ view: UIView) {
        drawableView = view
        player.drawable = view
        applyFillMode()
        if pendingStart { beginPlayback() }
    }

    func detach(_ view: UIView) {
        if let current = player.drawable as? UIView, current === view {
            player.drawable = nil
        }
        if drawableView === view {
            drawableView = nil
        }
    }

    func stop(removeFile: Bool = true) {
        let wasLoaded = isLoaded
        loadID = UUID()
        pendingStart = false
        started = false
        cancelHide()
        readyTask?.cancel()
        readyTask = nil
        watchdog?.cancel()
        watchdog = nil
        stopTimer()
        stopping = true
        player.stop()
        player.drawable = nil
        // 注意：drawableView 不清空。TabView 换页时 SwiftUI 不会重建
        // VLCVideoSurface，清空后回来就没有 drawable 可以重新挂载。
        if wasLoaded { deactivateAudio() }
        isLoaded = false
        isPlaying = false
        isBuffering = false
        appliedScaleFactor = -1
        setCurrentTime(0)
        if removeFile, let url {
            try? FileManager.default.removeItem(at: url)
            self.url = nil
        }
    }

    private func beginPlayback() {
        guard isLoaded else { return }
        pendingStart = false
        stopping = false
        ignoreStopUntil = Date().addingTimeInterval(1.2)
        lastTimeValue = currentTime
        lastTimeUpdateAt = CACurrentMediaTime()
        liveRate = rate
        if let drawableView { player.drawable = drawableView }
        applyPlaybackPreferences()
        activateAudio()
        player.play()
        started = true
        startTimer()
        armWatchdog()
        scheduleHide()
    }

    // MARK: 播放控制

    func togglePlay() {
        if reachedEnd {
            replay()
            return
        }
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard isLoaded else { return }
        if reachedEnd || (duration > 0 && currentTime >= duration - 0.2) {
            replay()
            return
        }
        lastTimeValue = currentTime
        lastTimeUpdateAt = CACurrentMediaTime()
        liveRate = rate
        activateAudio()
        player.play()
        player.rate = rate
        isPlaying = true
        isBuffering = true
        if timer == nil { startTimer() }
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        scheduleHide()
    }

    func pause() {
        guard isLoaded else { return }
        let snapshot = liveTime
        player.pause()
        setCurrentTime(snapshot)
        isPlaying = false
        isBuffering = false
        stopTimer()
        deactivateAudio()
        cancelHide()
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
    }

    func replay() {
        guard let url else { return }
        stopping = true
        player.stop()
        player.media = VLCMedia(url: url)
        stopping = false

        failed = false
        reachedEnd = false
        setCurrentTime(0)
        lastPosition = 0
        wasPlaying = false
        isPlaying = true
        isBuffering = true
        ignoreStopUntil = Date().addingTimeInterval(1.2)
        liveRate = rate
        player.rate = rate
        applyFillMode()
        activateAudio()
        player.play()
        if timer == nil { startTimer() }
        scheduleHide()
    }

    func skip(_ seconds: Double) {
        guard duration > 0 else { return }
        seek(to: liveTime + seconds)
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        scheduleHide()
    }

    func seek(to seconds: Double) {
        guard isLoaded, duration > 0 else { return }
        let target = min(max(0, seconds), duration)
        seekRevision += 1
        if reachedEnd {
            seekFromEnded(to: target)
            return
        }
        player.time = vlcTime(target)
        setCurrentTime(target)
        if target < duration - 0.2 { reachedEnd = false }
    }

    private func seekFromEnded(to target: Double) {
        guard let url else { return }
        stopping = true
        player.stop()
        player.media = VLCMedia(url: url)
        stopping = false

        failed = false
        reachedEnd = false
        isBuffering = true
        setCurrentTime(target)
        lastPosition = duration > 0 ? min(max(target / duration, 0), 1) : 0
        isPlaying = true
        ignoreStopUntil = Date().addingTimeInterval(1.2)
        liveRate = rate
        player.rate = rate
        applyFillMode()
        activateAudio()
        player.play()
        if timer == nil { startTimer() }
        timeLockUntil = Date().addingTimeInterval(1.2)

        // VLC 只有在开始播放后才接受定位，定位两次保证生效；
        // 与 VLCPlayer 的 0.4.9 一样，定位成功后继续播放，不再要求用户点播放键。
        let applySeek = { [weak self] in
            guard let self else { return }
            self.player.time = self.vlcTime(target)
            self.setCurrentTime(target)
            self.lastPosition = self.duration > 0 ? min(max(target / self.duration, 0), 1) : 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: applySeek)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.player.time = self.vlcTime(target)
            self.setCurrentTime(target)
            self.lastPosition = self.duration > 0 ? min(max(target / self.duration, 0), 1) : 0
            if !self.stopping, self.player.isPlaying {
                self.isPlaying = true
            }
            self.isBuffering = false
        }
    }

    func setRate(_ value: Float) {
        let snapshot = liveTime
        setCurrentTime(snapshot)
        rate = value
        liveRate = value
        UserDefaults.standard.set(Double(value), forKey: Self.rateKey)
        if player.isPlaying {
            player.rate = value
        }
    }

    func setBoost(_ active: Bool) {
        guard isLoaded else { return }
        let snapshot = liveTime
        setCurrentTime(snapshot)
        liveRate = active ? 2 : rate
        player.rate = active ? 2 : rate
    }

    func toggleMute() {
        isMuted.toggle()
        player.audio?.isMuted = isMuted
        Haptics.selection()
        scheduleHide()
    }

    func toggleFill() {
        fillMode = fillMode == .fit ? .fill : .fit
    }

    func lock() {
        cancelHide()
        withAnimation(.easeOut(duration: 0.18)) {
            showControls = false
        }
    }

    func unlock() {
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        scheduleHide()
    }

    // MARK: 拖动进度

    func beginScrub() {
        guard duration > 0 else { return }
        dragging = true
        scrubStart = liveTime
        dragValue = liveTime
        scrubRate = 1
        cancelHide()
    }

    func updateScrub(translation: CGSize, width: CGFloat) {
        guard dragging, width > 1 else { return }
        if translation.height < -50 {
            scrubRate = 0.25
        } else if translation.height > 50 {
            scrubRate = 4
        } else {
            scrubRate = 1
        }
        let perPoint = duration / Double(width)
        let target = scrubStart + Double(translation.width) * perPoint * scrubRate
        dragValue = min(max(0, target), duration)
    }

    func endScrub() {
        guard dragging else { return }
        seek(to: dragValue)
        dragging = false
        scrubRate = 1
        scheduleHide()
    }

    var scrubHint: String? {
        guard dragging else { return nil }
        if scrubRate <= 0.3 { return "精细 ¼×" }
        if scrubRate >= 3 { return "高速 4×" }
        return nil
    }

    // MARK: 显隐

    func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() } else { cancelHide() }
    }

    func scheduleHide() {
        cancelHide()
        guard isPlaying, !showPlaybackSheet, !showPlaylist, !dragging else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.isPlaying, !self.showPlaybackSheet, !self.showPlaylist else { return }
                withAnimation(.easeOut(duration: 0.2)) { self.showControls = false }
            }
        }
    }

    func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    // MARK: VLC 状态

    func handleStateChanged() {
        guard isLoaded else { return }
        switch player.state {
        case .opening, .buffering:
            isBuffering = true
        case .playing:
            failed = false
            isBuffering = false
            isPlaying = true
            ignoreStopUntil = nil
            watchdog?.cancel()
            watchdog = nil
            applyPlaybackPreferences()
            if timer == nil { startTimer() }
            if !isReady { markReadySoon() }
            scheduleHide()
        case .paused:
            isPlaying = false
            isBuffering = false
            stopTimer()
            cancelHide()
            withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        case .stopped, .ended:
            isPlaying = false
            isBuffering = false
            guard !stopping else { return }
            if let until = ignoreStopUntil, Date() < until { return }
            if player.state == .ended
                || lastPosition >= 0.97
                || player.position >= 0.97
                || (duration > 0 && currentTime >= duration - 1) {
                finish()
            }
        case .error:
            failed = true
            isBuffering = false
            isPlaying = false
            stopTimer()
            watchdog?.cancel()
            watchdog = nil
            deactivateAudio()
        default:
            break
        }
    }

    func handleTimeChanged() {
        guard isLoaded, player.isPlaying, !reachedEnd else { return }
        if let lock = timeLockUntil {
            if Date() < lock { return }
            timeLockUntil = nil
        }
        let time = Double(player.time.intValue) / 1000
        if time.isFinite, time >= 0 {
            setCurrentTime(time)
        }
    }

    private func markReadySoon() {
        guard !isReady else { return }
        readyTask?.cancel()
        readyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.isLoaded, !self.failed else { return }
                self.isReady = true
            }
        }
    }

    private func finish() {
        guard !stopping, !reachedEnd else { return }
        reachedEnd = true
        isPlaying = false
        isBuffering = false
        setCurrentTime(duration)
        stopTimer()
        deactivateAudio()
        cancelHide()
        switch loopMode {
        case .one:
            DispatchQueue.main.async { [weak self] in self?.replay() }
        case .all:
            if let onAdvance {
                onAdvance()
            } else {
                withAnimation(.easeOut(duration: 0.18)) { showControls = true }
            }
        case .off:
            withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        }
    }

    // MARK: 定时刷新

    private func startTimer() {
        timer?.invalidate()
        let next = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard isLoaded else { return }
        let locked = timeLockUntil.map { Date() < $0 } ?? false
        if !locked, !reachedEnd, player.isPlaying {
            timeLockUntil = nil
            let time = Double(player.time.intValue) / 1000
            if time.isFinite, time >= 0 {
                setCurrentTime(time)
            }
        }

        let length = Double(player.media?.length.intValue ?? 0) / 1000
        if length.isFinite, length > 0, abs(duration - length) > 0.05 {
            duration = length
        }
        if fillMode == .fill { applyFillMode() }

        let playing = player.isPlaying
        if isPlaying != playing { isPlaying = playing }
        lastPosition = duration > 0 ? min(max(currentTime / duration, 0), 1) : 0
        if playing {
            if isBuffering { isBuffering = false }
            watchdog?.cancel()
            watchdog = nil
        } else if wasPlaying, player.state != .paused,
                  lastPosition >= 0.97 || (duration > 0 && currentTime >= duration - 1) {
            finish()
        }
        wasPlaying = playing
    }

    private func armWatchdog() {
        watchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isLoaded, !self.isPlaying, !self.failed else { return }
            self.failed = true
            self.isBuffering = false
            self.player.stop()
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    // MARK: 音频通道

    private func registerAudioObservers() {
        interruptObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                self.resumeAfterInterruption = self.isPlaying
                self.pause()
            } else if type == .ended, self.resumeAfterInterruption {
                self.resumeAfterInterruption = false
                self.play()
            }
        }

        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable else { return }
            self.pause()
        }
    }

    // MARK: 画面

    var liveTime: Double {
        if dragging { return dragValue }
        guard isPlaying, !isBuffering else { return currentTime }
        let elapsed = max(0, CACurrentMediaTime() - lastTimeUpdateAt)
        let value = lastTimeValue + elapsed * Double(max(0, liveRate))
        if duration > 0 {
            return min(max(0, value), duration)
        }
        return max(0, value)
    }

    private func setCurrentTime(_ value: Double, at now: CFTimeInterval = CACurrentMediaTime()) {
        let clamped = value.isFinite ? max(0, value) : 0
        currentTime = clamped
        lastTimeValue = clamped
        lastTimeUpdateAt = now
    }

    private func activateAudio() {
        guard !audioActive else { return }
        audioActive = true
        PlaybackAudio.activate()
    }

    private func deactivateAudio() {
        guard audioActive else { return }
        audioActive = false
        PlaybackAudio.deactivate()
    }

    private func applyFillMode() {
        guard let view = drawableView,
              player.videoSize.width > 0,
              player.videoSize.height > 0 else {
            applyScaleFactor(0)
            return
        }
        if fillMode == .fit {
            applyScaleFactor(0)
            return
        }
        let screenScale = view.window?.screen.scale ?? UIScreen.main.scale
        let widthScale = (view.bounds.width * screenScale) / player.videoSize.width
        let heightScale = (view.bounds.height * screenScale) / player.videoSize.height
        applyScaleFactor(Float(max(widthScale, heightScale)))
    }

    private func applyScaleFactor(_ value: Float) {
        guard abs(appliedScaleFactor - value) > 0.01 else { return }
        appliedScaleFactor = value
        player.scaleFactor = value
    }

    private func applyPlaybackPreferences() {
        player.rate = rate
        liveRate = player.rate > 0 ? player.rate : rate
        player.audio?.volume = 100
        player.audio?.isMuted = isMuted
    }

    private func vlcTime(_ seconds: Double) -> VLCTime {
        let milliseconds = max(0, min(Double(Int32.max), seconds * 1000))
        return VLCTime(int: Int32(milliseconds))
    }
}

/// VLCKit 的 delegate 回调不保证在主线程，统一转回主线程再改 UI 状态。
final class VLCDelegateProxy: NSObject, VLCMediaPlayerDelegate {
    weak var model: VideoPlayerModel?

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.model?.handleStateChanged()
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.model?.handleTimeChanged()
        }
    }
}

// MARK: - VLC 画面

struct VLCVideoSurface: UIViewRepresentable {
    let model: VideoPlayerModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        model.attach(view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // drawable 只在 makeUIView 里挂一次，重复赋值会让 VLC 重建视频输出层。
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.model.detach(uiView)
    }

    final class Coordinator {
        let model: VideoPlayerModel
        init(model: VideoPlayerModel) { self.model = model }
    }
}

// MARK: - AVPlayerLayer

struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let fill: VideoFillMode

    func makeUIView(context: Context) -> VideoHostView {
        let view = VideoHostView()
        view.playerLayer.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: VideoHostView, context: Context) {
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
    }
}

final class VideoHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - 播放器页面

struct VideoPlayerView: View {
    let vault: Vault
    let item: VaultItem
    let allItems: [VaultItem]
    let index: Int
    /// 只有当前页才解密、起播；否则 TabView 预加载的相邻页会一起解码视频。
    let isActive: Bool
    @Binding var locked: Bool
    let onClose: () -> Void
    let onReady: () -> Void
    let onSelect: (Int) -> Void
    let onExport: () -> Void
    let onDelete: () -> Void
    let onAdvance: () -> Void

    @EnvironmentObject private var app: AppState
    @StateObject private var model: VideoPlayerModel
    @State private var retryToken = 0
    @State private var announcedReady = false
    @State private var dragOffset: CGFloat = 0
    @State private var sideStart: Date?
    @State private var sideTimer: Task<Void, Never>?
    @State private var boosting = false
    @State private var lastSideTap = Date.distantPast
    @State private var tapWork: DispatchWorkItem?
    @State private var hint: String?
    @State private var hintTask: Task<Void, Never>?
    @State private var resumeOnActive = false

    init(vault: Vault, item: VaultItem, allItems: [VaultItem], index: Int,
         isActive: Bool, locked: Binding<Bool>, onClose: @escaping () -> Void,
         onReady: @escaping () -> Void, onSelect: @escaping (Int) -> Void,
         onExport: @escaping () -> Void, onDelete: @escaping () -> Void,
         onAdvance: @escaping () -> Void) {
        self.vault = vault
        self.item = item
        self.allItems = allItems
        self.index = index
        self.isActive = isActive
        _locked = locked
        self.onClose = onClose
        self.onReady = onReady
        self.onSelect = onSelect
        self.onExport = onExport
        self.onDelete = onDelete
        self.onAdvance = onAdvance
        _model = StateObject(wrappedValue: VideoPlayerModel(vault: vault, item: item))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if model.failed {
                failureView
            } else if model.isLoaded {
                VLCVideoSurface(model: model)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            } else {
                decryptingView
            }

            if !locked, model.isLoaded {
                gestureLayer
            }

            if !locked, model.showControls {
                chrome
            }

            if !locked, model.isBuffering, model.isLoaded {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
            }

            if !locked, !model.isPlaying, model.isLoaded, model.showControls {
                Button {
                    model.play()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 68, height: 68)
                        .background(Circle().fill(Color.black.opacity(0.42)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(false)
                .opacity(model.isBuffering ? 0 : 1)
            }

            if boosting {
                Text("2×")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
            }

            if let hint {
                Text(hint)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .offset(y: -36)
                    .transition(.opacity)
            }

            if model.scrubHint != nil {
                Text(model.scrubHint ?? "")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .offset(y: -70)
            }

            if app.obscured {
                Color.black.ignoresSafeArea()
            }
        }
        .offset(y: dragOffset)
        .task(id: "\(item.id)-\(retryToken)-\(isActive)") {
            if isActive {
                await model.load()
            } else {
                // 只停播，不删除临时文件；真正离开查看器时由 onDisappear 删除。
                model.stop(removeFile: false)
            }
        }
        .onAppear { model.onAdvance = onAdvance }
        .onChange(of: model.isReady) { ready in
            guard ready, !announcedReady else { return }
            announcedReady = true
            onReady()
        }
        .onChange(of: model.showPlaybackSheet) { shown in
            if !shown { model.scheduleHide() }
        }
        .onChange(of: model.showPlaylist) { shown in
            if !shown { model.scheduleHide() }
        }
        .onChange(of: locked) { value in
            if value {
                model.lock()
            } else {
                model.unlock()
            }
        }
        .onChange(of: app.obscured) { hidden in
            if hidden {
                resumeOnActive = model.isPlaying
                model.pause()
            } else if resumeOnActive {
                resumeOnActive = false
                model.play()
            }
        }
        .sheet(isPresented: $model.showPlaybackSheet) {
            VideoPlaybackSheet(model: model)
                .presentationDetents([.height(465)])
                .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $model.showPlaylist) {
            VideoPlaylistSheet(vault: vault, items: allItems, current: index) { newIndex in
                onSelect(newIndex)
            }
            .presentationDetents([.medium, .large])
        }
        .onDisappear {
            model.stop()
            sideTimer?.cancel()
            sideTimer = nil
            hintTask?.cancel()
            hintTask = nil
            tapWork?.cancel()
            tapWork = nil
        }
    }

    // MARK: 顶部与底部

    private var chrome: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 14)
                .padding(.top, 6)

            Spacer(minLength: 0)

            if model.isLoaded {
                bottomBar
                    .padding(.horizontal, 22)
                    .padding(.bottom, 18)
            }
        }
        .transition(.opacity)
    }

    private var topBar: some View {
        ZStack {
            Text("\(min(index + 1, allItems.count)) / \(allItems.count)")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.75))

            HStack(spacing: 10) {
                circleButton("xmark") { onClose() }

                Spacer(minLength: 0)

                circleButton(model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                    model.toggleMute()
                }
                circleButton("list.bullet") {
                    model.showPlaylist = true
                    model.cancelHide()
                }
                Menu {
                    Button {
                        onExport()
                    } label: {
                        Label("导出到相簿", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        model.showPlaybackSheet = true
                        model.cancelHide()
                    } label: {
                        Label("播放设置", systemImage: "slider.horizontal.3")
                    }
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("删除视频", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.black.opacity(0.38)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 8)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.62), .clear],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private func circleButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.black.opacity(0.38)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            VideoProgressBar(model: model)

            VideoTimeRow(model: model)

            HStack(spacing: 0) {
                Button { model.skip(-15) } label: {
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 27, weight: .medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }
                Button { model.skip(15) } label: {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }
                Button {
                    model.showPlaybackSheet = true
                    model.cancelHide()
                } label: {
                    Text(String(format: "%.1f×", model.rate))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { locked = true }
                } label: {
                    Image(systemName: "lock.open")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 24)
        .padding(.bottom, 4)
        .background(
            LinearGradient(colors: [.clear, Color.black.opacity(0.76)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private var decryptingView: some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white).scaleEffect(1.12)
            Text("正在解密…")
                .font(.system(size: 14))
                .foregroundColor(.white.opacity(0.72))
        }
    }

    private var failureView: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(.white.opacity(0.7))
            Text("视频读取失败")
                .font(.system(size: 15))
                .foregroundColor(.white.opacity(0.8))
            Button {
                retryToken += 1
            } label: {
                Text("重试")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.black)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    // MARK: 手势

    private var gestureLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: geo.size.width * 0.28)
                    .contentShape(Rectangle())
                    .gesture(sideGesture(backward: true))
                    .simultaneousGesture(closeGesture)

                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { handleDoubleTap() }
                    .onTapGesture { handleSingleTap() }
                    .gesture(closeGesture)

                Color.clear
                    .frame(width: geo.size.width * 0.28)
                    .contentShape(Rectangle())
                    .gesture(sideGesture(backward: false))
                    .simultaneousGesture(closeGesture)
            }
        }
    }

    private func sideGesture(backward: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in sidePressBegan() }
            .onEnded { _ in sidePressEnded(backward: backward) }
    }

    private func sidePressBegan() {
        guard sideStart == nil else { return }
        sideStart = Date()
        sideTimer?.cancel()
        sideTimer = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            await MainActor.run { startBoost() }
        }
    }

    private func sidePressEnded(backward: Bool) {
        sideTimer?.cancel()
        sideTimer = nil
        let held = sideStart.map { Date().timeIntervalSince($0) } ?? 0
        sideStart = nil
        if boosting {
            endBoost()
            return
        }
        guard held < 0.5 else { return }
        let now = Date()
        if now.timeIntervalSince(lastSideTap) < 0.45 {
            lastSideTap = .distantPast
            model.skip(backward ? -5 : 5)
            showHint(backward ? "后退 5 秒" : "前进 5 秒")
        } else {
            lastSideTap = now
        }
    }

    private var closeGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                guard value.translation.height > 0,
                      abs(value.translation.height) > abs(value.translation.width) else { return }
                model.cancelHide()
                dragOffset = value.translation.height
            }
            .onEnded { value in
                if value.translation.height > 130 {
                    onClose()
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { dragOffset = 0 }
                }
                model.scheduleHide()
            }
    }

    private func startBoost() {
        guard !boosting, model.isPlaying, model.isLoaded else { return }
        boosting = true
        Haptics.bump()
        model.cancelHide()
        withAnimation(.easeOut(duration: 0.15)) { model.showControls = false }
        model.setBoost(true)
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        if model.isPlaying {
            model.setBoost(false)
        }
        model.scheduleHide()
    }

    private func handleSingleTap() {
        tapWork?.cancel()
        let work = DispatchWorkItem {
            model.toggleControls()
        }
        tapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    private func handleDoubleTap() {
        tapWork?.cancel()
        tapWork = nil
        model.togglePlay()
    }

    private func showHint(_ text: String) {
        hintTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { hint = text }
        hintTask = Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            if Task.isCancelled { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) { hint = nil }
            }
        }
    }

}

// MARK: - 进度条

private func videoTimeText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "00:00" }
    let total = Int(seconds.rounded())
    if total >= 3600 {
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
    return String(format: "%02d:%02d", total / 60, total % 60)
}

/// 只让这一行按 2Hz 刷新，避免播放进度把整页播放器都带着重画。
struct VideoTimeRow: View {
    @ObservedObject var model: VideoPlayerModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            HStack {
                Text(videoTimeText(model.liveTime))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                Spacer()
                Text(videoTimeText(model.duration))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
            }
        }
    }
}

struct VideoProgressBar: View {
    @ObservedObject var model: VideoPlayerModel

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                        paused: !model.isPlaying && !model.dragging)) { _ in
                    let shown = displayTime
                    let total = max(model.duration, 0.1)
                    let ratio = min(1, max(0, shown / total))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.24))
                            .frame(height: 4)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(4, width * ratio), height: 4)
                        Circle()
                            .fill(Color.white)
                            .frame(width: model.dragging ? 18 : 14,
                                   height: model.dragging ? 18 : 14)
                            .offset(x: max(0, width * ratio - (model.dragging ? 9 : 7)))
                            .animation(.easeOut(duration: 0.12), value: model.dragging)
                    }
                }
                .id(model.seekRevision)

                // 手势挂在不随进度重画的透明层上，拖动过程中不会被 TimelineView 刷新打断
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if !model.dragging { model.beginScrub() }
                                model.updateScrub(translation: value.translation, width: width)
                            }
                            .onEnded { _ in model.endScrub() }
                    )
            }
            .frame(height: 44)
        }
        .frame(height: 44)
    }

    private var displayTime: Double {
        model.liveTime
    }
}

// MARK: - 播放设置

struct VideoPlaybackSheet: View {
    @ObservedObject var model: VideoPlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var showAirPlayTip = false

    private let rates: [Float] = [0.5, 1.0, 1.5, 2.0]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.24))
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)
                .padding(.bottom, 16)

            Text("播放设置")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 22)

            Text("倍速")
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.5))
                .padding(.horizontal, 22)
                .padding(.top, 18)

            HStack(spacing: 10) {
                ForEach(rates, id: \.self) { value in
                    Button {
                        model.setRate(value)
                        Haptics.selection()
                    } label: {
                        Text(String(format: "%.1f×", value))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(model.rate == value ? .black : .white.opacity(0.85))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(model.rate == value ? Color.white : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)

            HStack(spacing: 14) {
                Text("循环")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.5))
                Picker("循环", selection: $model.loopMode) {
                    ForEach(VideoLoopMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .colorScheme(.dark)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)

            HStack(spacing: 14) {
                Text("画面")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.5))
                Picker("画面", selection: $model.fillMode) {
                    ForEach(VideoFillMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .colorScheme(.dark)
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)

            Text("投屏")
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.5))
                .padding(.horizontal, 22)
                .padding(.top, 20)

            Button {
                showAirPlayTip = true
            } label: {
                HStack {
                    Text("隔空播放")
                        .font(.system(size: 15))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Image(systemName: "airplayvideo")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.white.opacity(0.75))
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.top, 8)

            Spacer(minLength: 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.12).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .alert("隔空播放", isPresented: $showAirPlayTip) {
            Button("好", role: .cancel) { }
        } message: {
            Text("VLC 播放引擎不支持 App 内 AirPlay 投屏。请从控制中心打开「屏幕镜像」，把整块屏幕投到电视或 Apple TV。")
        }
    }
}

// MARK: - 列表

struct VideoPlaylistSheet: View {
    let vault: Vault
    let items: [VaultItem]
    let current: Int
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.24))
                .frame(width: 36, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 14)

            HStack {
                Text("播放列表")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Text("\(items.count) 项")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.45))
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 10)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        Button {
                            onSelect(idx)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ThumbCell(vault: vault, item: item)
                                    .frame(width: 58, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.kind == "video" ? "视频" : "照片")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(.white.opacity(0.9))
                                    Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 11))
                                        .foregroundColor(.white.opacity(0.42))
                                }

                                Spacer(minLength: 0)

                                if idx == current {
                                    Image(systemName: "waveform")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(Theme.blue)
                                } else if item.kind == "video" {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(.white.opacity(0.4))
                                }
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 66)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(idx == current ? Color.white.opacity(0.09) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .background(Color(white: 0.12).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

// MARK: - 投屏

final class AirPlayRowView: UIView, UIGestureRecognizerDelegate {
    private let picker = AVRoutePickerView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        picker.tintColor = .white
        picker.activeTintColor = .white
        picker.prioritizesVideoDevices = true
        addSubview(picker)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 46
        picker.frame = CGRect(x: bounds.width - side - 8,
                              y: (bounds.height - side) / 2,
                              width: side, height: side)
    }

    @objc private func handleTap() {
        let button = picker.subviews.first(where: { $0 is UIButton }) as? UIButton
            ?? picker.subviews.first(where: { $0 is UIControl }) as? UIControl
        button?.sendActions(for: .touchUpInside)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !picker.frame.contains(touch.location(in: self))
    }
}

struct AirPlayRow: UIViewRepresentable {
    func makeUIView(context: Context) -> AirPlayRowView { AirPlayRowView() }
    func updateUIView(_ uiView: AirPlayRowView, context: Context) {}
}
