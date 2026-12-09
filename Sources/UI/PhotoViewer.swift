import SwiftUI
import UIKit
import AVKit
import AVFoundation

// MARK: - 大图

struct PhotoViewer: View {
    @ObservedObject var vault: Vault
    let items: [VaultItem]
    let startIndex: Int
    let onDelete: (VaultItem) -> Void
    let onClose: (() -> Void)?
    let onReady: (() -> Void)?
    let onIndexChanged: ((Int) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: AppState
    @State private var index: Int
    @State private var showDeleteConfirm = false
    @State private var exportMessage: String?
    @State private var exporting = false
    /// 视频页锁定后：不能翻到别的照片，顶部按钮也一并隐藏
    @State private var locked = false

    init(vault: Vault, items: [VaultItem], startIndex: Int,
         onDelete: @escaping (VaultItem) -> Void,
         onClose: (() -> Void)? = nil,
         onReady: (() -> Void)? = nil,
         onIndexChanged: ((Int) -> Void)? = nil) {
        self.vault = vault
        self.items = items
        self.startIndex = startIndex
        self.onDelete = onDelete
        self.onClose = onClose
        self.onReady = onReady
        self.onIndexChanged = onIndexChanged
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
                            VideoPage(vault: vault, item: item, locked: $locked,
                                      onClose: { closeViewer() },
                                      onReady: {
                                          if item.id == items[startIndex].id { onReady?() }
                                      })
                        } else {
                            PhotoPage(vault: vault, item: item, onLoad: {
                                if item.id == items[startIndex].id { onReady?() }
                            })
                        }
                    }
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            // 锁定时整页不接收触摸：既不能左右翻到别的照片，也不能误触页面里的手势
            .allowsHitTesting(!locked)

            if !locked {
                VStack {
                    HStack(spacing: 18) {
                        Button {
                            closeViewer()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(Color.black.opacity(0.45)))
                                .contentShape(Circle())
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
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                            .contentShape(Circle())
                        }
                        Button {
                            showDeleteConfirm = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(Color.black.opacity(0.45)))
                                .contentShape(Circle())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)

                    Spacer()
                }
            }

            if locked {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            locked = false
                        } label: {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                                .frame(width: 56, height: 56)
                                .background(Circle().fill(Color.black.opacity(0.4)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 14)
                        .padding(.bottom, 22)
                    }
                }
            }

            if app.obscured {
                Color.black.ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if items.indices.contains(startIndex), items[startIndex].kind == "video" {
                onReady?()
            }
        }
        .onChange(of: index) { value in
            onIndexChanged?(value)
        }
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
                closeViewer()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会先放进回收站。")
        }
    }

    private func closeViewer() {
        if let onClose {
            onClose()
        } else {
            dismiss()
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
    let onLoad: (() -> Void)?
    @State private var image: UIImage?

    init(vault: Vault, item: VaultItem, onLoad: (() -> Void)? = nil) {
        self.vault = vault
        self.item = item
        self.onLoad = onLoad
    }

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
            onLoad?()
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

/// 整行都能点的投屏行：图标在右，点文字也走同一个系统投屏面板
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
        // AVRoutePickerView 没有公开的“打开面板”接口，借它内部按钮的点击动作
        let button = picker.subviews.first(where: { $0 is UIButton }) as? UIButton
            ?? picker.subviews.first(where: { $0 is UIControl }) as? UIControl
        button?.sendActions(for: .touchUpInside)
    }

    // 图标本身用系统原生触摸，别被这层的点按重复触发
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !picker.frame.contains(touch.location(in: self))
    }
}

/// 系统投屏控件，靠在行尾、整行可点
struct AirPlayRow: UIViewRepresentable {
    func makeUIView(context: Context) -> AirPlayRowView { AirPlayRowView() }
    func updateUIView(_ uiView: AirPlayRowView, context: Context) {}
}

/// 播放设置：倍速 + 投屏
struct VideoOptionsSheet: View {
    @Binding var rate: Float
    @Environment(\.dismiss) private var dismiss

    private let rates: [Float] = [0.5, 1.0, 1.5, 2.0]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.28))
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
                        rate = value
                        Haptics.selection()
                    } label: {
                        Text(String(format: "%.1f×", value))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(rate == value ? .black : .white.opacity(0.85))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(rate == value ? Color.white : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)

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

            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.12).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

struct VideoPage: View {
    let vault: Vault
    let item: VaultItem
    /// 锁定状态归查看器统一管：锁住后不能翻页，解锁按钮也由查看器绘制
    @Binding var locked: Bool
    /// 下拉关闭走查看器统一入口（查看器已不由 fullScreenCover 呈现）
    var onClose: (() -> Void)? = nil
    /// 播放器就绪（用于把缩略图快照换成真正的播放器）
    var onReady: (() -> Void)? = nil

    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var loadToken = 0
    @State private var statusObserver: NSKeyValueObservation?
    @State private var itemStatusObserver: NSKeyValueObservation?
    @State private var timeObserver: Any?

    @State private var duration: Double = 0
    @State private var currentTime: Double = 0
    @State private var isPlaying = false

    @State private var dragging = false
    @State private var dragValue: Double = 0
    @State private var scrubStart: Double = 0
    @State private var scrubRate: Double = 1

    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var tapWork: DispatchWorkItem?

    @State private var boosting = false
    @State private var rateSetting: Float = 1
    @State private var showOptions = false
    @State private var dragOffset: CGFloat = 0

    @State private var reachedEnd = false
    @State private var seekHint: String?
    @State private var hintTask: Task<Void, Never>?
    @State private var sideStart: Date?
    @State private var sideTimer: Task<Void, Never>?
    @State private var lastSideTap = Date.distantPast

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let p = player {
                PlayerSurface(player: p)
                    .ignoresSafeArea()
            } else if failed {
                failureView
            } else {
                loadingView
            }

            if player != nil, !locked {
                gestureLayer
            }

            if !locked, showControls, player != nil {
                controls
            }

            if boosting {
                Text("2×")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
            }

            if let hint = seekHint {
                Text(hint)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .offset(y: -40)
            }

            if let label = scrubLabel {
                Text(label)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .offset(y: -70)
            }
        }
        .offset(y: dragOffset)
        .task(id: loadToken) { await load() }
        .onChange(of: isPlaying) { playing in
            if !playing {
                cancelHide()
                withAnimation(.easeOut(duration: 0.2)) { showControls = true }
            }
        }
        .onChange(of: showOptions) { shown in
            if !shown { scheduleHide() }
        }
        .onChange(of: rateSetting) { value in
            if isPlaying, let p = player {
                p.rate = value
            }
        }
        .onChange(of: app.obscured) { hidden in
            if hidden {
                cancelHide()
                player?.pause()
            } else {
                PlaybackAudio.activate()
                player?.play()
                if isPlaying, let p = player { p.rate = rateSetting }
                scheduleHide()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
            PlaybackAudio.deactivate()
            reachedEnd = true
            currentTime = duration
            cancelHide()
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
                if let p = player { p.rate = rateSetting }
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
        .sheet(isPresented: $showOptions) {
            VideoOptionsSheet(rate: $rateSetting)
                .presentationDetents([.height(330)])
        }
        .onDisappear { teardown() }
    }

    // MARK: 状态视图

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.15)
            Text("正在解密…")
                .font(.system(size: 14))
                .foregroundColor(.white.opacity(0.8))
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
                retry()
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

    // MARK: 手势层

    private var gestureLayer: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: geo.size.width * 0.28)
                    .contentShape(Rectangle())
                    .gesture(sideGesture(backward: true))
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { handleDoubleTap() }
                    .onTapGesture { handleSingleTap() }
                    .gesture(closeGesture)
                Color.clear
                    .frame(width: geo.size.width * 0.28)
                    .contentShape(Rectangle())
                    .gesture(sideGesture(backward: false))
            }
        }
    }

    // 左右两侧：按住 0.35 秒进 2 倍速，连点两下 ±5 秒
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
        // 按太久但没进倍速（比如暂停中），不算点击
        guard held < 0.5 else { return }
        let now = Date()
        if now.timeIntervalSince(lastSideTap) < 0.45 {
            lastSideTap = .distantPast
            jump(backward ? -5 : 5, hint: backward ? "后退 5 秒" : "前进 5 秒")
        } else {
            lastSideTap = now
        }
    }

    private var closeGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                guard value.translation.height > 0,
                      abs(value.translation.height) > abs(value.translation.width) else { return }
                cancelHide()
                dragOffset = value.translation.height
            }
            .onEnded { value in
                if value.translation.height > 130 {
                    if let onClose {
                        onClose()
                    } else {
                        dismiss()
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { dragOffset = 0 }
                }
                scheduleHide()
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
                // 五枚按钮均分整行：整块都算命中区，中间没有点不中的缝
                // 各按钮边界首尾相接但不重叠，不会误触到相邻按钮
                HStack(spacing: 0) {
                    Button { togglePlay() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .contentShape(Rectangle())
                    }
                    Button { skip(-15) } label: {
                        Image(systemName: "gobackward.15")
                            .font(.system(size: 21))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .contentShape(Rectangle())
                    }
                    Button { skip(15) } label: {
                        Image(systemName: "goforward.15")
                            .font(.system(size: 21))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .contentShape(Rectangle())
                    }
                    Button { showOptions = true; cancelHide() } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .contentShape(Rectangle())
                    }
                    Button { lockControls() } label: {
                        Image(systemName: "lock.open")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .contentShape(Rectangle())
                    }
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(.plain)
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
            .frame(height: 30)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            scrubStart = currentTime
                            cancelHide()
                        }
                        // 上滑变精细、下滑变高速
                        let dy = value.translation.height
                        if dy < -50 {
                            scrubRate = 0.25
                        } else if dy > 50 {
                            scrubRate = 4
                        } else {
                            scrubRate = 1
                        }
                        let perPoint = total / max(1, width)
                        let target = scrubStart + Double(value.translation.width) * perPoint * scrubRate
                        dragValue = min(max(0, target), total)
                    }
                    .onEnded { _ in
                        seek(to: dragValue)
                        dragging = false
                        scrubRate = 1
                        scheduleHide()
                    }
            )
        }
        .frame(height: 30)
    }

    private var scrubLabel: String? {
        guard dragging else { return nil }
        if scrubRate <= 0.3 { return "精细 ¼×" }
        if scrubRate >= 3 { return "高速 4×" }
        return nil
    }

    // MARK: 行为

    private func load() async {
        failed = false
        let url = await Task.detached(priority: .userInitiated) { () -> URL? in
            vault.makeTempPlaintext(for: item, ext: "mov")
        }.value
        guard let url else {
            failed = true
            return
        }
        let made = AVPlayer(url: url)
        player = made
        onReady?()
        if let d = made.currentItem?.duration, d.isNumeric {
            let seconds = CMTimeGetSeconds(d)
            if seconds.isFinite && seconds > 0 { duration = seconds }
        }
        observeStatus(made)
        itemStatusObserver = made.currentItem?.observe(\.status, options: [.new]) { item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async { failPlayback() }
        }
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
        if rateSetting != 1 { made.rate = rateSetting }
        scheduleHide()
    }

    private func retry() {
        teardown()
        failed = false
        player = nil
        duration = 0
        currentTime = 0
        loadToken += 1
    }

    private func teardown() {
        statusObserver?.invalidate()
        statusObserver = nil
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        if let token = timeObserver, let p = player {
            p.removeTimeObserver(token)
        }
        timeObserver = nil
        hideTask?.cancel()
        hideTask = nil
        tapWork?.cancel()
        tapWork = nil
        sideTimer?.cancel()
        sideTimer = nil
        hintTask?.cancel()
        hintTask = nil
        player?.pause()
        PlaybackAudio.deactivate()
        // 只删自己的临时文件。原来整目录清空，会把隔壁已加载的视频一起删掉，
        // 滑动切到下一个视频时就卡住不播。
        try? FileManager.default.removeItem(
            at: Vault.playbackDir.appendingPathComponent("\(item.id).mov"))
    }

    private func failPlayback() {
        teardown()
        player = nil
        failed = true
    }

    /// 播 → 占通道；暂停/播完 → 交还，别人的音乐自动恢复
    private func observeStatus(_ player: AVPlayer) {
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { observed, _ in
            let status = observed.timeControlStatus
            DispatchQueue.main.async {
                switch status {
                case .playing, .waitingToPlayAtSpecifiedRate:
                    // 起播/缓冲时保持音频通道，关掉 session 反而可能起不来
                    isPlaying = true
                    PlaybackAudio.activate()
                    scheduleHide()
                case .paused:
                    isPlaying = false
                    PlaybackAudio.deactivate()
                @unknown default:
                    break
                }
            }
        }
    }

    private func startBoost() {
        guard !boosting, isPlaying, let p = player else { return }
        boosting = true
        Haptics.bump()
        cancelHide()
        withAnimation(.easeOut(duration: 0.15)) { showControls = false }
        p.rate = 2
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        if isPlaying, let p = player {
            p.rate = rateSetting
        }
        scheduleHide()
    }

    private func handleSingleTap() {
        tapWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }
            if showControls { scheduleHide() } else { cancelHide() }
        }
        tapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    private func handleDoubleTap() {
        tapWork?.cancel()
        tapWork = nil
        togglePlay()
    }

    private func lockControls() {
        cancelHide()
        withAnimation(.easeOut(duration: 0.2)) {
            locked = true
            showControls = false
        }
    }

    private func togglePlay() {
        guard let p = player else { return }
        if isPlaying {
            p.pause()
        } else {
            // 播完后再按播放 = 从头开始
            if reachedEnd || (duration > 0 && currentTime >= duration - 0.15) {
                p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                currentTime = 0
                reachedEnd = false
            }
            PlaybackAudio.activate()
            p.play()
            p.rate = rateSetting
        }
        withAnimation(.easeOut(duration: 0.2)) { showControls = true }
        scheduleHide()
    }

    private func jump(_ delta: Double, hint: String) {
        guard duration > 0 else { return }
        seek(to: currentTime + delta)
        showHint(hint)
        withAnimation(.easeOut(duration: 0.2)) { showControls = true }
        scheduleHide()
    }

    private func showHint(_ text: String) {
        hintTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { seekHint = text }
        hintTask = Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            if Task.isCancelled { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) { seekHint = nil }
            }
        }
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
        if target < duration - 0.15 { reachedEnd = false }
    }

    private func scheduleHide() {
        cancelHide()
        guard isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !locked else { return }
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
