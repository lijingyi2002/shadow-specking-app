import Foundation

/// 英/中字幕开关的纯逻辑状态，避免 VLC 与旧播放器出现行为分叉。
struct SubtitleVisibilityState: Equatable {
    var english: Bool
    var chinese: Bool
}

enum SubtitleVisibilityPolicy {
    /// 关闭英文时联动关闭中文；重新打开英文时保留中文当前状态。
    static func togglingEnglish(_ current: SubtitleVisibilityState) -> SubtitleVisibilityState {
        if current.english {
            return SubtitleVisibilityState(english: false, chinese: false)
        }
        return SubtitleVisibilityState(english: true, chinese: current.chinese)
    }

    /// 中文开关只管中文，不影响英文。
    static func togglingChinese(_ current: SubtitleVisibilityState) -> SubtitleVisibilityState {
        SubtitleVisibilityState(english: current.english, chinese: !current.chinese)
    }

    /// 中英一起开关保持原行为：任一开启则全关，否则全开。
    static func togglingBoth(_ current: SubtitleVisibilityState) -> SubtitleVisibilityState {
        let show = !(current.english || current.chinese)
        return SubtitleVisibilityState(english: show, chinese: show)
    }
}

enum PlaybackRangeResumePolicy {
    /// 活跃播放器仍持有旧 MRL；回前台只能在没有播放器时重建 Range 监听。
    static func shouldResetRangeServer(hasActivePlayback: Bool) -> Bool {
        !hasActivePlayback
    }
}
