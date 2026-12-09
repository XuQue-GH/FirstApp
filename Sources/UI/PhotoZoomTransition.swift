import SwiftUI
import UIKit

/// 从列表缩略图连续放大到全屏的大图查看器，关闭时再原路缩回。
/// 覆盖层放在相册根视图上，才能盖住导航栏和底部标签栏。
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
    @Published private(set) var progress: CGFloat = 1
    @Published private(set) var chromeVisible = false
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
        viewerReady = false

        guard sourceFrame != .zero else {
            progress = 1
            chromeVisible = true
            viewerReady = true
            return
        }

        progress = 0
        chromeVisible = false
        let sessionID = session.id
        Task { @MainActor in
            await Task.yield()
            guard self.session?.id == sessionID else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                progress = 1
            }
            try? await Task.sleep(nanoseconds: 360_000_000)
            guard self.session?.id == sessionID else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                chromeVisible = true
            }
            // 大图解密偶尔会慢；不能让用户卡在一张没有关闭按钮的快照上
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard self.session?.id == sessionID else { return }
            if !viewerReady {
                withAnimation(.easeInOut(duration: 0.16)) {
                    viewerReady = true
                }
            }
        }
    }

    func markReady() {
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
        chromeVisible = false
        viewerReady = false
        guard sourceFrame != .zero else {
            self.session = nil
            image = nil
            progress = 1
            return
        }
        withAnimation(.easeInOut(duration: 0.28)) {
            progress = 0
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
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
            let rect = interpolate(from: startRect, to: fullRect, progress: p)
            let showViewer = coordinator.chromeVisible && coordinator.viewerReady

            ZStack {
                Color.black
                    .opacity(Double(p))
                    .contentShape(Rectangle())

                if let image = coordinator.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: rect.width, height: rect.height)
                        .clipped()
                        .position(x: rect.midX, y: rect.midY)
                        .opacity(showViewer ? 0 : 1)
                }

                if let session = coordinator.session {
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
