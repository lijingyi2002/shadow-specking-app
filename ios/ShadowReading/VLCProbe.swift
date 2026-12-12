import Foundation
import MobileVLCKit

/// 仅用于确认 MobileVLCKit 静态库链接成功；实际播放封装在 VLCPlayerView。
enum VLCProbe {
    static var isAvailable: Bool {
        let player = VLCMediaPlayer()
        defer { player.stop() }
        return player.time != nil
    }
}
