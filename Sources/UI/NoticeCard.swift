import SwiftUI
import UIKit

/// 自绘的结果弹窗。不用系统 alert：iOS 16 上弹窗一关，导航栏的顶部安全区就会被算成 0，
/// 标题直接跳到状态栏底下，而且不重启回不来。自己画就绕开这套 presentation。
struct NoticeCard: View {
    let title: String
    let message: String
    var deleteCount: Int = 0
    var canRetry: Bool = false
    var onDelete: () -> Void = {}
    var onRetry: () -> Void = {}
    var onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.001)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                VStack(spacing: 9) {
                    Text(title)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.primary)
                    if !message.isEmpty {
                        Text(message)
                            .font(.system(size: 15))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 22)
                .padding(.bottom, 18)

                Divider().opacity(0.45)

                VStack(spacing: 0) {
                    if deleteCount > 0 {
                        row("删除原图（\(deleteCount)）", color: .red) {
                            onDelete()
                        }
                        Divider().opacity(0.45)
                    }
                    if canRetry {
                        row("重试失败的", color: Theme.blue) {
                            onRetry()
                        }
                        Divider().opacity(0.45)
                    }
                    row("好", color: Theme.blue, weight: .semibold) {
                        onClose()
                    }
                }
            }
            .frame(width: 300)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.22), radius: 26, y: 12)
        }
    }

    private func row(_ text: String, color: Color, weight: Font.Weight = .regular,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 17, weight: weight))
                .foregroundColor(color)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 安全区兜底

enum ScreenInsets {
    /// 这台设备本该有的安全区。系统抽风时会返回 0 或 20，靠屏幕尺寸反推。
    static var expectedTop: CGFloat {
        let long = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height)
        switch long {
        case 932, 852: return 59
        case 926, 844: return 47
        case 896, 812: return 44
        default: return 20
        }
    }

    static var expectedBottom: CGFloat { expectedTop >= 44 ? 34 : 0 }
}

/// 系统偶尔会把某一层容器的顶部安全区抹成 0：导航栏直接顶到状态栏底下，而且不会自己恢复。
/// 这里从根控制器往下按层找，谁塌了就给谁补一层 additionalSafeAreaInsets；系统恢复后自动撤回。
enum SafeAreaRepair {
    private static var applied: [ObjectIdentifier: (top: CGFloat, bottom: CGFloat)] = [:]
    private static var scheduled = false

    static func run(delay: Double = 0.2) {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            scheduled = false
            pass(remaining: 2)
        }
    }

    private static func pass(remaining: Int) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController else { return }

        var queue: [UIViewController] = [root]
        var fixedOne = false

        while !queue.isEmpty {
            let vc = queue.removeFirst()
            guard let view = vc.viewIfLoaded else { continue }
            let saved = applied[ObjectIdentifier(vc)] ?? (0, 0)
            let baseTop = max(0, view.safeAreaInsets.top - saved.top)
            let baseBottom = max(0, view.safeAreaInsets.bottom - saved.bottom)

            // 系统已经恢复正常：把我们加的补丁撤掉，避免越补越多
            if saved.top > 0 || saved.bottom > 0,
               baseTop >= ScreenInsets.expectedTop - 1,
               baseBottom >= ScreenInsets.expectedBottom - 1 {
                var insets = vc.additionalSafeAreaInsets
                insets.top = max(0, insets.top - saved.top)
                insets.bottom = max(0, insets.bottom - saved.bottom)
                vc.additionalSafeAreaInsets = insets
                applied[ObjectIdentifier(vc)] = nil
            }

            if !fixedOne, baseTop < ScreenInsets.expectedTop - 8 {
                let need = ScreenInsets.expectedTop - baseTop
                var insets = vc.additionalSafeAreaInsets
                insets.top += need
                vc.additionalSafeAreaInsets = insets
                applied[ObjectIdentifier(vc)] = (saved.top + need, saved.bottom)
                vc.view.setNeedsLayout()
                fixedOne = true
                break
            }

            queue.append(contentsOf: vc.children)
        }

        // 修完一层，下一层可能还塌着，过一会儿再看一遍
        if fixedOne && remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                pass(remaining: remaining - 1)
            }
        }
    }
}
