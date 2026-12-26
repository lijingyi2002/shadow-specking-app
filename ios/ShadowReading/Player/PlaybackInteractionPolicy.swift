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

/// 手动倍速菜单只保留少量常用档位，避免选项过多。
enum PlaybackRateOptions {
    static let rates: [Float] = [0.6, 0.75, 0.9, 1.0, 1.2, 1.5]

    /// 把历史保存的旧档位归一到最近的新档位；平手时取较慢档。
    static func normalized(_ rate: Float) -> Float {
        guard rate.isFinite, rate > 0 else { return 1.0 }
        var best = rates[0]
        var bestDistance = abs(best - rate)
        for candidate in rates.dropFirst() {
            let distance = abs(candidate - rate)
            if distance + 0.0001 < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }

    static func next(after rate: Float) -> Float {
        let current = normalized(rate)
        let index = rates.firstIndex(where: { abs($0 - current) < 0.0001 }) ?? 0
        return rates[(index + 1) % rates.count]
    }
}

/// 播放页右侧台本的手动宽度范围与默认值。
enum TranscriptLayoutPolicy {
    static let minimumWidth: CGFloat = 240
    static let maximumWidth: CGFloat = 500
    static let defaultWidth: CGFloat = 340

    static func clamp(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return defaultWidth }
        return min(max(width, minimumWidth), maximumWidth)
    }
}
