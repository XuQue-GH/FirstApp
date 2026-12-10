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
                            // 只实例化当前页和左右相邻页，远处的视频页保持纯黑，
                            // 避免 TabView 一次创建几十个 VLC 播放器。
                            if abs(idx - index) <= 1 {
                                VideoPlayerView(
                                    vault: vault, item: item, allItems: items, index: idx,
                                    isActive: idx == index,
                                    locked: $locked,
                                    onClose: { closeViewer() },
                                    onReady: {
                                        if item.id == items[startIndex].id { onReady?() }
                                    },
                                    onSelect: { newIndex in
                                        guard items.indices.contains(newIndex) else { return }
                                        withAnimation(.easeInOut(duration: 0.2)) { index = newIndex }
                                    },
                                    onExport: { exportCurrent() },
                                    onDelete: { showDeleteConfirm = true },
                                    onAdvance: {
                                        guard items.count > 1 else { return }
                                        let next = (idx + 1) % items.count
                                        withAnimation(.easeInOut(duration: 0.2)) { index = next }
                                    }
                                )
                            } else {
                                Color.black
                            }
                        } else if abs(idx - index) <= 1 {
                            PhotoPage(vault: vault, item: item, onLoad: {
                                if item.id == items[startIndex].id { onReady?() }
                            })
                        } else {
                            Color.black
                        }
                    }
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            // 锁定时整页不接收触摸：既不能左右翻到别的照片，也不能误触页面里的手势
            .allowsHitTesting(!locked)

            // 视频页自己画顶栏（静音、列表、更多）；照片仍用查看器顶栏
            if !locked, currentKind != "video" {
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
