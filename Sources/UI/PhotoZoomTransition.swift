import SwiftUI
import UIKit

/// 从列表缩略图连续放大到全屏的大图查看器，关闭时再原路缩回。
/// 覆盖层放在相册根视图上，才能盖住导航栏和底部标签栏。
///
/// 动画期间只画一张快照，不挂载真正的查看器；等放大结束再挂载，
/// 否则查看器会一边解密所有页面一边跟着每一帧重排，卡成幻灯片。
@MainActor
final class PhotoViewerCoordinator: ObservableObject {
    struct Session: Identifiable {
        let id = UUID()
        let vault: Vault
        let items: [VaultItem]
        let startIndex: Int
        let frameFor: (String) -> CGRect?
    }

    @Published private(set) var session: Session?
    /// 0 = 缩略图原位，1 = 全屏
    @Published private(set) var progress: CGFloat = 1
    /// 查看器是否已经挂载（只在动画结束后为 true）
    @Published private(set) var viewerMounted = false
    /// 挂载后页面里的原图是否已就绪，就绪才把快照换掉
    @Published private(set) var viewerReady = false
    @Published private(set) var sourceFrame: CGRect = .zero
    @Published private(set) var image: UIImage?

    var isPresented: Bool { session != nil }

    func present(vault: Vault, items: [VaultItem], startIndex: Int,
                 sourceFrame: CGRect, frameFor: @escaping (String) -> CGRect?,
                 image: UIImage?) {
        guard items.indices.contains(startIndex) else { return }
        let session = Session(vault: vault, items: items, startIndex: startIndex, frameFor: frameFor)
        self.session = session
        self.sourceFrame = sourceFrame
        self.image = image ?? ThumbCache.shared.cached(items[startIndex].id)
        viewerMounted = false
        viewerReady = false

        guard sourceFrame != .zero else {
            progress = 1
            viewerMounted = true
            viewerReady = true
            return
        }

        progress = 0
        let sessionID = session.id
        Task { @MainActor in
            await Task.yield()
            guard self.session?.id == sessionID else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) {
                progress = 1
            }
            // 放大基本结束再挂载，动画期间画面上只有一张快照
            try? await Task.sleep(nanoseconds: 330_000_000)
            guard self.session?.id == sessionID else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                viewerMounted = true
            }
            // 原图偶尔解密很慢；不能让用户卡在一张没有关闭按钮的快照上
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard self.session?.id == sessionID else { return }
            if !viewerReady {
                withAnimation(.easeInOut(duration: 0.16)) {
                    viewerReady = true
                }
            }
        }
    }

    func markReady() {
        // 视频可能在放大动画结束前就准备好了；先记下，等 viewerMounted 后一起显示
        guard session != nil, !viewerReady else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            viewerReady = true
        }
    }

    func updateIndex(_ index: Int) {
        guard let session, session.items.indices.contains(index) else { return }
        let item = session.items[index]
        if let frame = session.frameFor(item.id), frame.width > 0, frame.height > 0 {
            sourceFrame = frame
        }
        if let cached = ThumbCache.shared.cached(item.id) {
            image = cached
            return
        }
        let sessionID = session.id
        let vault = session.vault
        Task { @MainActor in
            let loaded = await ThumbCache.shared.thumb(vault: vault, item: item)
            guard self.session?.id == sessionID else { return }
            self.image = loaded
        }
    }

    func close() {
        guard let session else { return }
        let sessionID = session.id
        // 先把查看器摘掉，露出全屏快照，再缩回原位
        withAnimation(.easeOut(duration: 0.1)) {
            viewerReady = false
        }
        viewerMounted = false
        guard sourceFrame != .zero else {
            self.session = nil
            image = nil
            progress = 1
            return
        }
        withAnimation(.easeInOut(duration: 0.26)) {
            progress = 0
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 290_000_000)
            guard self.session?.id == sessionID else { return }
            self.session = nil
            self.image = nil
            self.progress = 1
        }
    }
}

struct PhotoZoomOverlay: View {
    @ObservedObject var coordinator: PhotoViewerCoordinator

    var body: some View {
        GeometryReader { geo in
            let fullRect = CGRect(origin: .zero, size: geo.size)
            let globalOrigin = geo.frame(in: .global).origin
            let rawStart = coordinator.sourceFrame
            let startRect = rawStart == .zero
                ? fullRect
                : CGRect(x: rawStart.minX - globalOrigin.x,
                         y: rawStart.minY - globalOrigin.y,
                         width: rawStart.width,
                         height: rawStart.height)
            let p = min(max(coordinator.progress, 0), 1)
            // 容器从缩略图矩形走到全屏
            let container = interpolate(from: startRect, to: fullRect, progress: p)
            // 图片本身从「填满缩略图」走到「全屏等比完整显示」，两段都不跳变
            let fitRect = aspectFitRect(for: coordinator.image, in: fullRect)
            let picture = interpolate(from: startRect, to: fitRect, progress: p)
            let showViewer = coordinator.viewerMounted && coordinator.viewerReady
            let showSnapshot = coordinator.image != nil && !showViewer

            ZStack {
                Color.black
                    .opacity(Double(p))
                    .contentShape(Rectangle())

                if showSnapshot, let image = coordinator.image {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: max(1, picture.width), height: max(1, picture.height))
                        .position(x: picture.midX, y: picture.midY)
                        .frame(width: max(1, container.width), height: max(1, container.height))
                        .position(x: container.midX, y: container.midY)
                        .clipped()
                }

                if coordinator.viewerMounted, let session = coordinator.session {
                    PhotoViewer(
                        vault: session.vault,
                        items: session.items,
                        startIndex: session.startIndex,
                        onDelete: { item in session.vault.trash([item]) },
                        onClose: { coordinator.close() },
                        onReady: { coordinator.markReady() },
                        onIndexChanged: { coordinator.updateIndex($0) }
                    )
                    .opacity(showViewer ? 1 : 0)
                    .allowsHitTesting(showViewer)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }

    private func aspectFitRect(for image: UIImage?, in bounds: CGRect) -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return bounds }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return CGRect(x: bounds.midX - size.width / 2,
                      y: bounds.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    private func interpolate(from start: CGRect, to end: CGRect, progress: CGFloat) -> CGRect {
        CGRect(
            x: start.minX + (end.minX - start.minX) * progress,
            y: start.minY + (end.minY - start.minY) * progress,
            width: start.width + (end.width - start.width) * progress,
            height: start.height + (end.height - start.height) * progress
        )
    }
}

/// 收集每个缩略图在屏幕上的位置，供放大动画从准确的原点起飞。
struct ThumbFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}
