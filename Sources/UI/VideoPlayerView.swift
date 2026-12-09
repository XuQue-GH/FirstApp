import SwiftUI
import UIKit
import AVKit
import AVFoundation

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
/// 播放进度用 AVPlayer 的 time observer 每 0.1 秒取一次，
/// 进度条本身再用 TimelineView 按屏幕刷新率读 player.currentTime()，
/// 这样拖动和进度条都是连续的，又不会让整页控件每秒重排几十次。
@MainActor
final class VideoPlayerModel: ObservableObject {
    let vault: Vault
    let item: VaultItem

    @Published private(set) var player: AVPlayer?
    @Published private(set) var duration: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isReady = false
    @Published private(set) var isDecrypting = true
    @Published private(set) var failed = false
    @Published private(set) var isBuffering = false
    @Published private(set) var reachedEnd = false

    @Published var rate: Float = 1
    @Published var isMuted = false
    @Published var loopMode: VideoLoopMode = .off
    @Published var fillMode: VideoFillMode = .fit
    @Published var showControls = true
    @Published var showPlaybackSheet = false
    @Published var showPlaylist = false
    @Published var dragging = false
    @Published var dragValue: Double = 0
    @Published var scrubRate: Double = 1

    private var scrubStart: Double = 0

    /// 列表循环播完时由页面接到下一段
    var onAdvance: (() -> Void)?

    private var itemStatus: NSKeyValueObservation?
    private var timeControlStatus: NSKeyValueObservation?
    private var keepUpStatus: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var hideTask: Task<Void, Never>?
    private var readyTask: Task<Void, Never>?
    private var loadID = UUID()
    private var resumeAfterInterruption = false

    private static let rateKey = "video.playbackRate"

    init(vault: Vault, item: VaultItem) {
        self.vault = vault
        self.item = item
        duration = max(0, item.duration ?? 0)
        let saved = UserDefaults.standard.double(forKey: Self.rateKey)
        if saved >= 0.5, saved <= 2.0 {
            rate = Float(saved)
        }
    }

    func load() async {
        stop(removeFile: false)
        let id = UUID()
        loadID = id
        failed = false
        isDecrypting = true
        isReady = false
        isBuffering = true
        reachedEnd = false
        currentTime = 0
        duration = max(0, item.duration ?? 0)

        let url = await Task.detached(priority: .userInitiated) { [vault, item] () -> URL? in
            vault.makeTempPlaintext(for: item, ext: "mov")
        }.value

        guard loadID == id, !Task.isCancelled else { return }
        guard let url else {
            isDecrypting = false
            isBuffering = false
            failed = true
            return
        }

        let made = AVPlayer(url: url)
        made.actionAtItemEnd = .pause
        made.isMuted = isMuted
        player = made
        isDecrypting = false
        observe(made, id: id)
        PlaybackAudio.activate()
        made.play()
        made.rate = rate
        scheduleHide()
    }

    func retry() {
        stop()
        Task { await load() }
    }

    // MARK: 播放控制

    func togglePlay() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            PlaybackAudio.deactivate()
            cancelHide()
            withAnimation(.easeOut(duration: 0.18)) { showControls = true }
            return
        }
        play()
    }

    func play() {
        guard let player else { return }
        if reachedEnd || (duration > 0 && currentTime >= duration - 0.2) {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = 0
            reachedEnd = false
        }
        PlaybackAudio.activate()
        player.play()
        player.rate = rate
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        scheduleHide()
    }

    func pause() {
        player?.pause()
        PlaybackAudio.deactivate()
        cancelHide()
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
    }

    func skip(_ seconds: Double) {
        guard duration > 0 else { return }
        seek(to: currentTime + seconds)
        withAnimation(.easeOut(duration: 0.18)) { showControls = true }
        scheduleHide()
    }

    func seek(to seconds: Double) {
        guard let player, duration > 0 else { return }
        let target = min(max(0, seconds), duration)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
        if target < duration - 0.2 { reachedEnd = false }
    }

    func setRate(_ value: Float) {
        rate = value
        UserDefaults.standard.set(Double(value), forKey: Self.rateKey)
        guard let player else { return }
        if player.timeControlStatus != .paused {
            player.rate = value
        }
    }

    func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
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
        scrubStart = currentTime
        dragValue = currentTime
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
            await MainActor.run {
                guard let self, self.isPlaying, !self.showPlaybackSheet, !self.showPlaylist else { return }
                withAnimation(.easeOut(duration: 0.2)) { self.showControls = false }
            }
        }
    }

    func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    // MARK: KVO 与通知

    private func observe(_ player: AVPlayer, id: UUID) {
        if let current = player.currentItem {
            duration = max(duration, seconds(current.duration))

            itemStatus = current.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.loadID == id else { return }
                    switch item.status {
                    case .readyToPlay:
                        self.duration = max(self.duration, seconds(item.duration))
                        self.isBuffering = false
                        // 等播放器真正出第一帧再把缩略图换掉，避免闪黑
                        self.readyTask?.cancel()
                        self.readyTask = Task { [weak self] in
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            guard !Task.isCancelled, let self, self.loadID == id, !self.failed else { return }
                            self.isReady = true
                        }
                    case .failed:
                        self.failed = true
                        self.isDecrypting = false
                        self.isBuffering = false
                    default:
                        break
                    }
                }
            }

            keepUpStatus = current.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.loadID == id else { return }
                    self.isBuffering = !item.isPlaybackLikelyToKeepUp && self.isPlaying
                }
            }
        }

        timeControlStatus = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.loadID == id else { return }
                switch observed.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                    PlaybackAudio.activate()
                    self.scheduleHide()
                case .waitingToPlayAtSpecifiedRate:
                    self.isPlaying = true
                    self.isBuffering = true
                    PlaybackAudio.activate()
                    self.cancelHide()
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                    PlaybackAudio.deactivate()
                    self.cancelHide()
                    withAnimation(.easeOut(duration: 0.18)) { self.showControls = true }
                @unknown default:
                    break
                }
            }
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, self.loadID == id else { return }
                let secondsValue = seconds(time)
                if secondsValue.isFinite {
                    self.currentTime = secondsValue
                }
                if self.duration <= 0, let d = player.currentItem?.duration {
                    self.duration = max(0, seconds(d))
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.loadID == id else { return }
                self.reachedEnd = true
                self.currentTime = self.duration
                self.isPlaying = false
                self.isBuffering = false
                PlaybackAudio.deactivate()
                self.cancelHide()
                switch self.loopMode {
                case .one:
                    self.play()
                case .all:
                    self.onAdvance?()
                case .off:
                    withAnimation(.easeOut(duration: 0.2)) { self.showControls = true }
                }
            }
        }

        interruptObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in
                guard let self else { return }
                if type == .began {
                    self.resumeAfterInterruption = self.isPlaying
                    self.pause()
                } else if type == .ended, self.resumeAfterInterruption {
                    self.resumeAfterInterruption = false
                    self.play()
                }
            }
        }

        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor in self?.pause() }
        }
    }

    func stop(removeFile: Bool = true) {
        loadID = UUID()
        cancelHide()
        readyTask?.cancel()
        readyTask = nil
        itemStatus?.invalidate()
        itemStatus = nil
        keepUpStatus?.invalidate()
        keepUpStatus = nil
        timeControlStatus?.invalidate()
        timeControlStatus = nil
        if let token = timeObserver, let player {
            player.removeTimeObserver(token)
        }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let interruptObserver { NotificationCenter.default.removeObserver(interruptObserver) }
        interruptObserver = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        player?.pause()
        player = nil
        PlaybackAudio.deactivate()
        if removeFile {
            try? FileManager.default.removeItem(
                at: Vault.playbackDir.appendingPathComponent("\(item.id).mov"))
        }
    }
}

private func seconds(_ time: CMTime) -> Double {
    let value = CMTimeGetSeconds(time)
    return value.isFinite ? value : 0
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
         locked: Binding<Bool>, onClose: @escaping () -> Void,
         onReady: @escaping () -> Void, onSelect: @escaping (Int) -> Void,
         onExport: @escaping () -> Void, onDelete: @escaping () -> Void,
         onAdvance: @escaping () -> Void) {
        self.vault = vault
        self.item = item
        self.allItems = allItems
        self.index = index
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
            } else if let player = model.player {
                VideoSurface(player: player, fill: model.fillMode)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            } else {
                decryptingView
            }

            if !locked, model.player != nil {
                gestureLayer
            }

            if !locked, model.showControls {
                chrome
            }

            if !locked, model.isBuffering, model.player != nil {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
            }

            if !locked, !model.isPlaying, model.player != nil, model.showControls {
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
        .task(id: "\(item.id)-\(retryToken)") { await model.load() }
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

            if model.player != nil {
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

            HStack {
                Text(timeText(model.dragging ? model.dragValue : model.currentTime))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.82))
                Spacer()
                Text(timeText(model.duration))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
            }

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
        guard !boosting, model.isPlaying, model.player != nil else { return }
        boosting = true
        Haptics.bump()
        model.cancelHide()
        withAnimation(.easeOut(duration: 0.15)) { model.showControls = false }
        model.player?.rate = 2
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        if model.isPlaying, let player = model.player {
            player.rate = model.rate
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

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - 进度条

struct VideoProgressBar: View {
    @ObservedObject var model: VideoPlayerModel

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                        paused: !model.isPlaying || model.dragging)) { _ in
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
        if model.dragging { return model.dragValue }
        if model.isPlaying, let player = model.player {
            let value = CMTimeGetSeconds(player.currentTime())
            if value.isFinite { return value }
        }
        return model.currentTime
    }
}

// MARK: - 播放设置

struct VideoPlaybackSheet: View {
    @ObservedObject var model: VideoPlayerModel
    @Environment(\.dismiss) private var dismiss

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

            ZStack {
                HStack {
                    Text("隔空播放")
                        .font(.system(size: 15))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))

                AirPlayRow()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)

            Spacer(minLength: 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.12).ignoresSafeArea())
        .preferredColorScheme(.dark)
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
