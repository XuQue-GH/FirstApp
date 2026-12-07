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
    /// 这台设备本该有的安全区。系统抽风时会给出 0 或 20，用屏幕尺寸反推。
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

/// 系统偶发把某一层的顶部安全区算成 0，导航栏就顶到状态栏下面。
/// 处理原则：先看它会不会自己恢复（多数情况半秒内会），连续两次都塌着才补，且只补一层，绝不叠。
enum SafeAreaRepair {
    private static var applied: [ObjectIdentifier: (top: CGFloat, bottom: CGFloat)] = [:]
    private static var candidate: ObjectIdentifier?
    private static var scheduled = false
    private static var checking = false

    static func run(delay: Double = 0.4) {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            scheduled = false
            pass()
        }
    }

    private static func pass() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController else { return }

        restore(in: root)

        guard let hit = shallowestBroken(root) else {
            candidate = nil
            return
        }
        let id = ObjectIdentifier(hit.vc)
        guard applied[id] == nil else { return }   // 补过还没生效，别再叠
        guard !checking else { return }

        // 只记下来，过半秒再看一次；中途自己恢复了就当没发生
        candidate = id
        checking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            checking = false
            safeAreaCheckAgain()
        }
    }

    private static func safeAreaCheckAgain() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController,
              let hit = shallowestBroken(root) else {
            candidate = nil
            return
        }
        let id = ObjectIdentifier(hit.vc)
        guard candidate == id, applied[id] == nil else {
            candidate = nil
            return
        }
        var insets = hit.vc.additionalSafeAreaInsets
        insets.top += hit.need
        hit.vc.additionalSafeAreaInsets = insets
        applied[id] = (hit.need, 0)
        hit.vc.view.setNeedsLayout()
        candidate = nil
        // 半秒后复查：要是系统其实已经好了，把补丁撤掉
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            SafeAreaRepair.run(delay: 0)
        }
    }

    /// 系统恢复正常后把我们加的补丁撤掉，避免越补越多
    private static func restore(in root: UIViewController) {
        var queue: [UIViewController] = [root]
        while !queue.isEmpty {
            let vc = queue.removeFirst()
            guard let view = vc.viewIfLoaded, let saved = applied[ObjectIdentifier(vc)], saved.top > 0 else {
                queue.append(contentsOf: vc.children)
                continue
            }
            if view.safeAreaInsets.top - saved.top >= ScreenInsets.expectedTop - 1 {
                var insets = vc.additionalSafeAreaInsets
                insets.top = max(0, insets.top - saved.top)
                vc.additionalSafeAreaInsets = insets
                applied[ObjectIdentifier(vc)] = nil
            }
            queue.append(contentsOf: vc.children)
        }
    }

    private static func shallowestBroken(_ root: UIViewController) -> (vc: UIViewController, need: CGFloat)? {
        var queue: [UIViewController] = [root]
        while !queue.isEmpty {
            let vc = queue.removeFirst()
            guard let view = vc.viewIfLoaded else { continue }
            let base = max(0, view.safeAreaInsets.top - (applied[ObjectIdentifier(vc)]?.top ?? 0))
            if view.window != nil, base < ScreenInsets.expectedTop - 8 {
                return (vc, ScreenInsets.expectedTop - base)
            }
            queue.append(contentsOf: vc.children)
        }
        return nil
    }
}
