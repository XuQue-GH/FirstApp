import UIKit

/// 回前台后检查相册的布局有没有被挤到状态栏下面。
/// 症状是导航栏和大标题整体上移一个状态栏高度，控件压在时间/灵动岛上。
enum LayoutProbe {
    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    /// 有没有「还在显示、但顶部已经越过安全区」的导航栏
    static func albumTopIsBroken() -> Bool {
        guard let window = keyWindow else { return false }
        let top = window.safeAreaInsets.top
        guard top > 1 else { return false }

        var broken = false
        func walk(_ view: UIView) {
            if broken { return }
            if let bar = view as? UINavigationBar, isVisible(bar, in: window) {
                let frame = bar.convert(bar.bounds, to: window)
                // 正常是贴着安全区下沿（minY ≈ top）；被挤上去就会明显小于 top
                if frame.minY < top - 2, frame.maxY > top, frame.intersects(window.bounds) {
                    broken = true
                    return
                }
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(window)
        return broken
    }

    private static func isVisible(_ view: UIView, in window: UIWindow) -> Bool {
        var cursor: UIView? = view
        while let current = cursor {
            if current.isHidden || current.alpha < 0.01 { return false }
            if current === window { break }
            cursor = current.superview
        }
        return view.window === window
    }
}
