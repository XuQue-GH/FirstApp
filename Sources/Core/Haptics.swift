import UIKit

/// 触感统一出口。实例常驻，避免每次点按现造 generator 导致的延迟。
/// 外壳上所有按键只用同一种触感——不随输入内容变化，否则旁人靠手感就能察觉到这不是普通计算器。
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let notify = UINotificationFeedbackGenerator()
    private static let select = UISelectionFeedbackGenerator()

    static func prepare() {
        light.prepare()
        soft.prepare()
        medium.prepare()
        notify.prepare()
        select.prepare()
    }

    /// 计算器按键：全外壳统一这一种
    static func key() {
        light.impactOccurred(intensity: 0.7)
    }

    /// 播放器长按 2 倍速：比 tap 重一点，能明确感到「已经进倍速了」
    static func bump() {
        medium.impactOccurred(intensity: 0.9)
    }

    static func tap() {
        soft.impactOccurred()
    }

    static func success() {
        notify.notificationOccurred(.success)
    }

    static func warning() {
        notify.notificationOccurred(.warning)
    }

    static func error() {
        notify.notificationOccurred(.error)
    }

    static func selection() {
        select.selectionChanged()
    }
}
