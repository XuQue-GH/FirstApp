import SwiftUI
import UIKit
import AVKit
import AVFoundation

// MARK: - 大图

struct ViewerTarget: Identifiable {
    let id = UUID()
    let index: Int
}

struct PhotoViewer: View {
    @ObservedObject var vault: Vault
    let items: [VaultItem]
    let startIndex: Int
    let onDelete: (VaultItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppState
    @State private var index: Int
    @State private var showDeleteConfirm = false
    @State private var exportMessage: String?
    @State private var exporting = false

    init(vault: Vault, items: [VaultItem], startIndex: Int, onDelete: @escaping (VaultItem) -> Void) {
        self.vault = vault
        self.items = items
        self.startIndex = startIndex
        self.onDelete = onDelete
        _index = State(initialValue: startIndex)
    }

    private var currentKind: String {
        guard index < items.count else { return "photo" }
        return items[index].kind
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $index) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    Group {
                        if item.kind == "video" {
                            VideoPage(vault: vault, item: item)
                        } else {
                            PhotoPage(vault: vault, item: item)
                        }
                    }
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack {
                HStack(spacing: 18) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    Spacer()
                    Text("\(min(index + 1, items.count)) / \(items.count)")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.8))
                    Spacer()
                    Button {
                        exportCurrent()
                    } label: {
                        Group {
                            if exporting {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                        }
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    Button {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)

                Spacer()
            }

            if app.obscured {
                Color.black.ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear {
            Vault.clearTempPlayback()
        }
        .alert("导出", isPresented: Binding(
            get: { exportMessage != nil },
            set: { if !$0 { exportMessage = nil } }
        )) {
            Button("好", role: .cancel) { exportMessage = nil }
        } message: {
            Text(exportMessage ?? "")
        }
        .confirmationDialog(currentKind == "video" ? "删除这段视频？" : "删除这张照片？",
                            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard index < items.count else { return }
                onDelete(items[index])
                dismiss()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会先放进回收站。")
        }
    }

    private func exportCurrent() {
        guard index < items.count, !exporting else { return }
        exporting = true
        let item = items[index]
        Task { @MainActor in
            let outcome = await PhotoExporter.save(items: [item], vault: vault)
            exportMessage = PhotoExporter.message(outcome)
            exporting = false
            if case .saved = outcome { Haptics.success() } else { Haptics.warning() }
        }
    }
}

// MARK: - 单张照片（可双指缩放）

struct PhotoPage: View {
    let vault: Vault
    let item: VaultItem
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                ZoomableImage(image: image)
                    .id(item.id)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: item.id) {
            let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                vault.displayImage(for: item)
            }.value
            image = loaded
        }
    }
}

/// 双指缩放 + 双击放大；1 倍时把手势让给翻页
struct ZoomableImage: View {
    let image: UIImage

    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    private var zoomed: Bool { scale > 1.01 }

    var body: some View {
        let picture = Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(magnification)
            .onTapGesture(count: 2) { toggleZoom() }

        if zoomed {
            picture.highPriorityGesture(pan)
        } else {
            picture
        }
    }

    private var magnification: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(baseScale * value, 1), 5)
            }
            .onEnded { _ in
                baseScale = scale
                if !zoomed { reset() }
            }
    }

    private var pan: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(width: baseOffset.width + value.translation.width,
                                height: baseOffset.height + value.translation.height)
            }
            .onEnded { _ in
                baseOffset = offset
            }
    }

    private func toggleZoom() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if zoomed {
                reset()
            } else {
                scale = 2.5
                baseScale = 2.5
            }
        }
        Haptics.tap()
    }

    private func reset() {
        scale = 1
        baseScale = 1
        offset = .zero
        baseOffset = .zero
    }
}

// MARK: - 单个视频

/// 用 AVPlayerLayer 替掉系统 VideoPlayer，这样控件能自己画
struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerHostView, context: Context) {
        uiView.playerLayer.player = player
    }
}

final class PlayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct VideoPage: View {
    let vault: Vault
    let item: VaultItem

    @EnvironmentObject private var app: AppState
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var statusObserver: NSKeyValueObservation?
    @State private var timeObserver: Any?
    @State private var duration: Double = 0
    @State private var currentTime: Double = 0
    @State private var isPlaying = false
    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let p = player {
                PlayerSurface(player: p)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { toggleControls() }
            } else if failed {
                Text("视频读取失败")
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }

            if showControls, player != nil {
                controls
                    .transition(.opacity)
            }
        }
        .task(id: item.id) { await load() }
        .onChange(of: isPlaying) { playing in
            if !playing {
                cancelHide()
                withAnimation(.easeOut(duration: 0.2)) { showControls = true }
            }
        }
        .onChange(of: app.obscured) { hidden in
            if hidden {
                cancelHide()
                player?.pause()
            } else {
                PlaybackAudio.activate()
                player?.play()
                scheduleHide()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
            PlaybackAudio.deactivate()
            withAnimation(.easeOut(duration: 0.2)) { showControls = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                player?.pause()
            } else if type == .ended {
                PlaybackAudio.activate()
                player?.play()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            // 拔耳机就暂停，别突然外放
            if reason == .oldDeviceUnavailable {
                player?.pause()
            }
        }
        .onDisappear {
            statusObserver?.invalidate()
            statusObserver = nil
            if let token = timeObserver, let p = player {
                p.removeTimeObserver(token)
            }
            timeObserver = nil
            hideTask?.cancel()
            hideTask = nil
            player?.pause()
            player = nil
            PlaybackAudio.deactivate()
            Vault.clearTempPlayback()
        }
    }

    // MARK: 控件

    private var controls: some View {
        VStack {
            Spacer()
            VStack(spacing: 12) {
                progressBar
                HStack {
                    Text(timeText(dragging ? dragValue : currentTime))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Text(timeText(duration))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.6))
                }
                HStack(spacing: 52) {
                    Button { skip(-15) } label: {
                        Image(systemName: "gobackward.15")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                    }
                    Button { togglePlay() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundColor(.white)
                            .frame(width: 56, height: 56)
                    }
                    Button { skip(15) } label: {
                        Image(systemName: "goforward.15")
                            .font(.system(size: 24))
                            .foregroundColor(.white)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .padding(.horizontal, 24)
            .padding(.top, 36)
            .padding(.bottom, 24)
            .background(
                LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.72)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let total = duration > 0 ? duration : 1
            let shown = dragging ? dragValue : currentTime
            let ratio = min(1, max(0, shown / total))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(height: 4)
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(4, width * ratio), height: 4)
                Circle()
                    .fill(Color.white)
                    .frame(width: 14, height: 14)
                    .offset(x: max(0, width * ratio - 7))
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragging = true
                        cancelHide()
                        dragValue = total * Double(min(1, max(0, value.location.x / max(1, width))))
                    }
                    .onEnded { _ in
                        seek(to: dragValue)
                        dragging = false
                        scheduleHide()
                    }
            )
        }
        .frame(height: 22)
    }

    // MARK: 行为

    private func load() async {
        let url = await Task.detached(priority: .userInitiated) { () -> URL? in
            vault.makeTempPlaintext(for: item, ext: "mov")
        }.value
        guard let url else {
            failed = true
            return
        }
        let made = AVPlayer(url: url)
        player = made
        if let d = made.currentItem?.duration, d.isNumeric {
            let seconds = CMTimeGetSeconds(d)
            if seconds.isFinite && seconds > 0 { duration = seconds }
        }
        observeStatus(made)
        timeObserver = made.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { time in
            currentTime = CMTimeGetSeconds(time)
            if duration <= 0, let d = made.currentItem?.duration, d.isNumeric {
                let seconds = CMTimeGetSeconds(d)
                if seconds.isFinite && seconds > 0 { duration = seconds }
            }
        }
        PlaybackAudio.activate()
        made.play()
        scheduleHide()
    }

    /// 播 → 占通道；暂停/播完 → 交还，别人的音乐自动恢复
    private func observeStatus(_ player: AVPlayer) {
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { observed, _ in
            let playing = observed.timeControlStatus == .playing
            DispatchQueue.main.async {
                isPlaying = playing
                if playing {
                    PlaybackAudio.activate()
                    scheduleHide()
                } else {
                    PlaybackAudio.deactivate()
                }
            }
        }
    }

    private func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() } else { cancelHide() }
    }

    private func togglePlay() {
        guard let p = player else { return }
        if isPlaying {
            p.pause()
        } else {
            PlaybackAudio.activate()
            p.play()
        }
        withAnimation(.easeOut(duration: 0.2)) { showControls = true }
        scheduleHide()
    }

    private func skip(_ delta: Double) {
        guard duration > 0 else { return }
        seek(to: currentTime + delta)
        withAnimation(.easeOut(duration: 0.2)) { showControls = true }
        scheduleHide()
    }

    private func seek(to seconds: Double) {
        guard let p = player, duration > 0 else { return }
        let target = min(max(0, seconds), duration)
        p.seek(to: CMTime(seconds: target, preferredTimescale: 600),
               toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    private func scheduleHide() {
        cancelHide()
        guard isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if Task.isCancelled { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) { showControls = false }
            }
        }
    }

    private func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
