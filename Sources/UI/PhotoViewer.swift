import SwiftUI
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

struct VideoPage: View {
    let vault: Vault
    let item: VaultItem

    @EnvironmentObject private var app: AppState
    @State private var player: AVPlayer?
    @State private var failed = false
    /// 看着 timeControlStatus：播放时才占音频通道，暂停/播完立刻交还
    @State private var statusObserver: NSKeyValueObservation?

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if failed {
                Text("视频读取失败")
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.7))
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: item.id) {
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                vault.makeTempPlaintext(for: item, ext: "mov")
            }.value
            guard let url else {
                failed = true
                return
            }
            let made = AVPlayer(url: url)
            player = made
            observeStatus(made)
            // 静音开关也出声：只有真播起来的那一刻才抢占音频通道
            PlaybackAudio.activate()
            made.play()
        }
        .onChange(of: app.obscured) { hidden in
            if hidden {
                player?.pause()
                PlaybackAudio.deactivate()
            } else {
                PlaybackAudio.activate()
                player?.play()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
            PlaybackAudio.deactivate()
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
            player?.pause()
            player = nil
            PlaybackAudio.deactivate()
            Vault.clearTempPlayback()
        }
    }

    /// 播 → 占通道；暂停/播完 → 交还，别人的音乐自动恢复
    private func observeStatus(_ player: AVPlayer) {
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { observed, _ in
            switch observed.timeControlStatus {
            case .playing:
                PlaybackAudio.activate()
            case .paused:
                PlaybackAudio.deactivate()
            default:
                break
            }
        }
    }
}
