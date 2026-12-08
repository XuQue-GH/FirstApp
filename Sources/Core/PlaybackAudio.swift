import Foundation
import AVFoundation

/// 视频播放时的音频通道：走 .playback，静音开关拨到静音也照样出声。
/// 只在播放页激活，离开就交还，避免长期占着别的 App 的音乐。
enum PlaybackAudio {
    /// 设置里的「静音也出声」，默认开
    static var loudEnabled: Bool {
        if UserDefaults.standard.object(forKey: "video.loud") == nil { return true }
        return UserDefaults.standard.bool(forKey: "video.loud")
    }

    static func activate() {
        let session = AVAudioSession.sharedInstance()
        do {
            if loudEnabled {
                // 忽略静音开关，代价是播放时灵动岛会显示音频活动
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
            } else {
                // 跟随静音开关，不占“正在播放”，也不打断别的音乐
                try session.setCategory(.ambient, mode: .moviePlayback, options: [])
            }
            try session.setActive(true)
        } catch {
            // 起不来就按系统默认走，不阻断播放
        }
    }

    static func deactivate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }
}
