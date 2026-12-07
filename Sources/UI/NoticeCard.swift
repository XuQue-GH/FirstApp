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

/// 顶部安全区被系统算塌时补回来；恢复后自动归零，不会叠加。
enum SafeAreaRepair {
    private static var appliedTop: CGFloat = 0
    private static var appliedBottom: CGFloat = 0
    private static var scheduled = false

    static func run(delay: Double = 0.4) {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            scheduled = false
            apply()
        }
    }

    private static func apply() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController else { return }

        let current = root.view.safeAreaInsets
        let baseTop = max(0, current.top - appliedTop)
        let baseBottom = max(0, current.bottom - appliedBottom)
        let needTop = min(max(0, ScreenInsets.expectedTop - baseTop), 80)
        let needBottom = min(max(0, ScreenInsets.expectedBottom - baseBottom), 60)

        var extra = root.additionalSafeAreaInsets
        guard abs(needTop - extra.top) > 1 || abs(needBottom - extra.bottom) > 1 else { return }
        extra.top = needTop
        extra.bottom = needBottom
        root.additionalSafeAreaInsets = extra
        appliedTop = needTop
        appliedBottom = needBottom
    }
}
