import Foundation
import AVFoundation

/// 视频播放时的音频通道：固定走 .playback，静音开关拨到静音也照样出声。
/// 只在播放页激活，离开就交还，避免长期占着别的 App 的音乐。
///
/// TabView 换页时新旧两页的 `.task` 执行顺序不固定，如果每一页都直接
/// setActive(false)，旧页停止可能把新页刚激活的会话掐掉。这里用引用计数
/// 保证只有最后一个播放器离开时才真正交还会话。
enum PlaybackAudio {
    private static var activeCount = 0

    static func activate() {
        activeCount += 1
        guard activeCount == 1 else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // 忽略静音开关，代价是播放时灵动岛会显示音频活动
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            // 起不来就按系统默认走，不阻断播放
        }
    }

    static func deactivate() {
        activeCount = max(0, activeCount - 1)
        guard activeCount == 0 else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }
}
