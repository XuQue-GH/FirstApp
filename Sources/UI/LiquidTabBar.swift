import SwiftUI

/// 底部两枚标签的液态选中背景。
/// 切换时先沿目标方向拉长到同时盖住起点和终点，再收进目标，最后用弹簧轻轻回弹。
struct LiquidTabBar: View {
    @Binding var selection: Int

    @State private var indicator: CGRect = .zero
    @State private var animationToken = UUID()

    private let tabs: [(title: String, icon: String)] = [
        ("相册", "square.grid.2x2.fill"),
        ("设置", "gearshape.fill")
    ]

    private let barHeight: CGFloat = 60
    private let sideMargin: CGFloat = 16
    private let containerHeight: CGFloat = 48
    private let innerPadding: CGFloat = 4
    private let gap: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let containerWidth = max(0, geo.size.width - sideMargin * 2)
            let itemWidth = max(0, (containerWidth - innerPadding * 2 - gap) / 2)
            let itemHeight = max(0, containerHeight - innerPadding * 2)
            let baseX = sideMargin + innerPadding
            let y = (geo.size.height - containerHeight) / 2 + innerPadding
            let frames = [
                CGRect(x: baseX, y: y, width: itemWidth, height: itemHeight),
                CGRect(x: baseX + itemWidth + gap, y: y, width: itemWidth, height: itemHeight)
            ]

            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Capsule()
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .frame(width: containerWidth, height: containerHeight)
                    .offset(x: sideMargin, y: (geo.size.height - containerHeight) / 2)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Theme.blue.opacity(0.92), Theme.blue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        Capsule()
                            .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
                    }
                    .frame(width: max(0, indicator.width), height: max(0, indicator.height))
                    .offset(x: indicator.minX, y: indicator.minY)
                    .shadow(color: Theme.blue.opacity(0.28), radius: 8, y: 4)

                HStack(spacing: gap) {
                    tabButton(index: 0, width: itemWidth, height: itemHeight)
                    tabButton(index: 1, width: itemWidth, height: itemHeight)
                }
                .padding(.horizontal, sideMargin + innerPadding)
                .padding(.top, y)
            }
            .onAppear {
                indicator = frames[selection]
            }
            .onChange(of: selection) { value in
                animate(to: value, frames: frames)
            }
            .onChange(of: geo.size) { _ in
                // 从后台回来或安全区重算时，直接落到当前标签，避免停在旧宽度上
                if indicator == .zero || indicator.width == 0 {
                    indicator = frames[selection]
                }
            }
        }
        .frame(height: barHeight)
    }

    private func tabButton(index: Int, width: CGFloat, height: CGFloat) -> some View {
        Button {
            guard selection != index else { return }
            selection = index
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tabs[index].icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(tabs[index].title)
                    .font(.system(size: 10, weight: .medium))
            }
            .frame(width: width, height: height)
            .foregroundColor(selection == index ? .white : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: selection)
    }

    private func animate(to value: Int, frames: [CGRect]) {
        guard frames.indices.contains(value) else { return }
        let target = frames[value]
        let current = indicator.width > 0 && indicator.height > 0 ? indicator : target
        // 先并集：起点到终点整段都盖住，看起来像被目标方向拉长
        let stretched = current.union(target)
        let token = UUID()
        animationToken = token

        withAnimation(.easeInOut(duration: 0.14)) {
            indicator = stretched
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard animationToken == token else { return }
            withAnimation(.spring(response: 0.24, dampingFraction: 0.68)) {
                indicator = target
            }
        }
    }
}
