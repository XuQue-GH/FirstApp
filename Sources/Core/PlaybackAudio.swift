import Foundation
import AVFoundation

/// 视频播放时的音频通道：走 .playback，静音开关拨到静音也照样出声。
/// 只在播放页激活，离开就交还，避免长期占着别的 App 的音乐。
enum PlaybackAudio {
    static func activate() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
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
