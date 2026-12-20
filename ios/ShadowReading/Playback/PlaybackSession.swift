import Foundation

/// 播放模式（与具体播放引擎无关）。
enum PlaybackMode: String, CaseIterable, Codable {
    case autoPause
    case continuous
    case loopSentence

    var title: String {
        switch self {
        case .autoPause: return "自动暂停"
        case .continuous: return "连续播放"
        case .loopSentence: return "单句循环"
        }
    }

    var icon: String {
        switch self {
        case .autoPause: return "pause.circle"
        case .continuous: return "play.circle"
        case .loopSentence: return "repeat.1.circle"
        }
    }
}

/// 学习会话的初始跳转来源。
enum PlaybackSeekOrigin: Equatable {
    case favorite(lineIndex: Int, start: Double)
    case history(position: Double)
    case line(index: Int)
}

/// 会话要求播放引擎执行的动作；引擎适配层（VLCKit / 迁移期 AVPlayer）负责真正执行。
enum PlaybackAction: Equatable {
    case seek(time: Double, precise: Bool)
    /// 收藏跳转播完后精确回句首（VLC 适配层需要延迟 Seek 并锁 UI 时间）。
    case rewind(time: Double)
    case play
    case pause
    case setAwaitingReplay(Bool)
    case log(String)
}

struct PlaybackSessionConfig {
    /// 句边界容差：VLC 与 AVPlayer 统一使用 60ms。
    var boundaryTolerance: Double = 0.06
    /// pending 必须越过目标 30ms 才清除，避开 Seek 提前落点 / 时间回抖。
    var pendingClearMargin: Double = 0.03
    /// Seek 越过目标超过该值则放弃 pending，按实际时间更新。
    var pendingOvershootWindow: Double = 0.75
    /// 初始/跳句 Seek 超时（墙钟秒）。
    var pendingTimeout: TimeInterval = 3.0
    /// pending 清除后的稳定窗口，窗口内锁定目标句。
    var graceDuration: TimeInterval = 0.5
    /// 收藏跳转播完后回到句首的提前量，避免 Seek 落在句首前。
    var rewindLead: Double = 0.02
    /// 自动暂停时，若实际时间明显越过句尾则回拉到句尾。
    var autoPauseSeekThreshold: Double = 0.05
}

/// 引擎无关的学习会话状态机（纯 Foundation，不依赖 SwiftUI/AVFoundation/VLCKit）。
///
/// 负责：台本当前句、自动暂停/连续/单句循环、跳句、续播、收藏跳转与回句首、
/// pending Seek 边界保护、grace 锁定、录音目标句。播放器只负责执行 `PlaybackAction`
/// 并把时间/播放状态回传给 `tick`。
final class PlaybackSession {
    let config: PlaybackSessionConfig

    private(set) var lines: [SubtitleLine] = []
    private(set) var currentIndex: Int = -1
    private(set) var currentTime: Double = 0
    private(set) var isPlaying: Bool = false
    private(set) var mode: PlaybackMode = .autoPause
    private(set) var awaitingReplay: Bool = false
    /// 收藏跳转的目标句；首次播完后回到句首暂停，之后恢复正常行为。
    private(set) var favoriteJumpLineIndex: Int?
    private(set) var pendingNavigationIndex: Int?
    private(set) var pendingSeekTarget: Double?

    private var subtitleOffset: Double = 0
    private var pendingDeadline: TimeInterval?
    /// 仅“启动初始定位”允许越界回退；跳句/往回跳时 Seek 落地前看到的旧时间可能远大于目标，不能据此清 pending。
    private var pendingIsInitial = false
    private var graceUntil: TimeInterval?
    private var lastSubtitleTime: Double?

    init(config: PlaybackSessionConfig = PlaybackSessionConfig(), lines: [SubtitleLine] = []) {
        self.config = config
        load(lines: lines)
    }

    var currentLine: SubtitleLine? {
        guard lines.indices.contains(currentIndex) else { return nil }
        return lines[currentIndex]
    }

    /// 供引擎适配层/压力测试读取的诊断信息（不参与状态机决策）。
    var navigationGraceRemaining: TimeInterval? {
        graceUntil.map { $0 - Date().timeIntervalSinceReferenceDate }
    }

    var lastSubtitleTimeValue: Double? { lastSubtitleTime }

    func load(lines: [SubtitleLine]) {
        self.lines = lines
        currentIndex = -1
        currentTime = 0
        isPlaying = false
        awaitingReplay = false
        favoriteJumpLineIndex = nil
        pendingNavigationIndex = nil
        pendingSeekTarget = nil
        pendingDeadline = nil
        pendingIsInitial = false
        graceUntil = nil
        lastSubtitleTime = nil
    }

    func setMode(_ mode: PlaybackMode) {
        self.mode = mode
    }

    func setSubtitleOffset(_ offset: Double) {
        subtitleOffset = offset
    }

    func setAwaitingReplay(_ value: Bool) {
        awaitingReplay = value
    }

    /// 与 VLC/AVPlayer 一致的句索引：60ms 边界容差。
    func lineIndex(at time: Double) -> Int {
        guard !lines.isEmpty else { return -1 }
        let adjusted = time + config.boundaryTolerance
        if adjusted < (lines.first?.start ?? 0) { return -1 }
        var index = 0
        for (offset, line) in lines.enumerated() where line.start <= adjusted {
            index = offset
        }
        return index
    }

    /// 录音目标句：严格以当前高亮句为准；无效时才按时间兜底。
    func recordingLineIndex() -> Int {
        guard !lines.isEmpty else { return 0 }
        if lines.indices.contains(currentIndex) { return currentIndex }
        let t = currentTime - subtitleOffset
        return lines.lastIndex(where: { $0.start <= t + config.boundaryTolerance }) ?? 0
    }

    /// 打开视频后的首次定位：收藏跳转 / 历史续播 / 指定句。
    /// 返回引擎需执行的动作（seek + play）。
    func begin(_ origin: PlaybackSeekOrigin, now: TimeInterval) -> [PlaybackAction] {
        guard !lines.isEmpty else { return [] }
        var target: Double = 0
        var resolved: Int = -1
        var favorite: Int?
        var precise = false

        switch origin {
        case .favorite(let lineIndex, let start):
            target = max(0, start)
            let subtitleTarget = target - subtitleOffset
            let byTime = lines.lastIndex(where: { $0.start <= subtitleTarget + config.boundaryTolerance }) ?? -1
            if lines.indices.contains(lineIndex), abs(lines[lineIndex].start - subtitleTarget) <= 1.0 {
                resolved = lineIndex
            } else {
                resolved = byTime
            }
            favorite = resolved >= 0 ? resolved : nil
            precise = true
        case .history(let position):
            target = max(0, position)
            resolved = lines.lastIndex(where: { $0.start <= position - subtitleOffset + config.boundaryTolerance }) ?? 0
            precise = false
        case .line(let index):
            let idx = min(max(index, 0), lines.count - 1)
            target = max(0, lines[idx].start + subtitleOffset + 0.01)
            resolved = idx
            precise = true
        }

        currentIndex = resolved
        favoriteJumpLineIndex = favorite
        graceUntil = nil
        awaitingReplay = false
        lastSubtitleTime = nil
        if resolved >= 0 {
            pendingNavigationIndex = resolved
            pendingSeekTarget = target
            pendingDeadline = now + config.pendingTimeout
            pendingIsInitial = true
        } else {
            pendingNavigationIndex = nil
            pendingSeekTarget = nil
            pendingDeadline = nil
            pendingIsInitial = false
        }
        return [.seek(time: target, precise: precise), .play]
    }

    func seekToLine(_ index: Int, now: TimeInterval) -> [PlaybackAction] {
        guard lines.indices.contains(index) else { return [] }
        favoriteJumpLineIndex = nil
        graceUntil = nil
        lastSubtitleTime = nil
        currentIndex = index
        awaitingReplay = false
        let target = max(0, lines[index].start + subtitleOffset + 0.01)
        pendingNavigationIndex = index
        pendingSeekTarget = target
        pendingDeadline = now + config.pendingTimeout
        pendingIsInitial = false
        return [.seek(time: target, precise: true), .play]
    }

    func jump(by offset: Int, now: TimeInterval) -> [PlaybackAction] {
        guard !lines.isEmpty else { return [] }
        let base = currentIndex < 0 ? 0 : currentIndex
        let target = min(max(base + offset, 0), lines.count - 1)
        return seekToLine(target, now: now)
    }

    func replayCurrent(now: TimeInterval) -> [PlaybackAction] {
        guard !lines.isEmpty else { return [] }
        let target = lines.indices.contains(currentIndex) ? currentIndex : 0
        return seekToLine(target, now: now)
    }

    /// 用户手动拖动进度条 / 从头开始：清空 pending 与收藏回句首状态。
    func seek(to time: Double, now: TimeInterval) -> [PlaybackAction] {
        let clamped = max(0, time)
        pendingNavigationIndex = nil
        pendingSeekTarget = nil
        pendingDeadline = nil
        pendingIsInitial = false
        favoriteJumpLineIndex = nil
        graceUntil = nil
        lastSubtitleTime = nil
        awaitingReplay = false
        currentTime = clamped
        currentIndex = lineIndex(at: clamped - subtitleOffset)
        return [.seek(time: clamped, precise: false)]
    }

    /// 引擎时间/播放状态回报；返回需要执行的暂停/跳转等动作。
    func tick(time: Double, isPlaying: Bool, now: TimeInterval) -> [PlaybackAction] {
        guard time.isFinite else { return [] }
        currentTime = time
        self.isPlaying = isPlaying
        guard !lines.isEmpty else { return [] }

        // 自动暂停后保持目标句高亮与 awaitingReplay：暂停态下时间不再推进，
        // 不能再按边界容差把当前句滚到下一句（否则短句自动暂停会被误判失败）。
        if awaitingReplay, !isPlaying {
            return []
        }

        // 1) pending：初始定位 / 跳句
        if let pending = pendingNavigationIndex, lines.indices.contains(pending) {
            let target = pendingSeekTarget ?? (lines[pending].start + subtitleOffset)
            let deadline = pendingDeadline ?? .infinity

            if time >= target + config.pendingClearMargin, time <= target + config.pendingOvershootWindow {
                pendingNavigationIndex = nil
                pendingSeekTarget = nil
                pendingDeadline = nil
                pendingIsInitial = false
                currentIndex = pending
                graceUntil = now + config.graceDuration
                lastSubtitleTime = time - subtitleOffset
                return []
            }
            if pendingIsInitial, time > target + config.pendingOvershootWindow {
                // 仅启动初始定位：Seek 明显越过目标时放弃 pending；跳句不能走这里
                // （往回跳时 Seek 落地前旧时间远大于目标，会被误判为越界）。
                pendingNavigationIndex = nil
                pendingSeekTarget = nil
                pendingDeadline = nil
                pendingIsInitial = false
                if favoriteJumpLineIndex == pending {
                    // 收藏跳转：VLC4 初始 Seek 较慢时时间可能已经越过目标句尾，
                    // 仍要锁定目标句并保留回句首标记，交由 grace/句尾自动暂停执行 rewind。
                    currentIndex = pending
                    graceUntil = now + config.graceDuration
                    lastSubtitleTime = time - subtitleOffset
                    return []
                }
                favoriteJumpLineIndex = nil
                currentIndex = lineIndex(at: time - subtitleOffset)
                lastSubtitleTime = time - subtitleOffset
                return []
            }
            if now >= deadline {
                // 超时也不回退旧句：保持目标句，交给 grace/播放修正。
                pendingNavigationIndex = nil
                pendingSeekTarget = nil
                pendingDeadline = nil
                pendingIsInitial = false
                currentIndex = pending
                graceUntil = now + config.graceDuration
                lastSubtitleTime = time - subtitleOffset
                return []
            }
            return []
        }

        let subtitleTime = time - subtitleOffset

        // 2) grace：Seek 后短时间内锁定目标句，避免时间回抖/提前落点导致跳回旧句
        if let grace = graceUntil {
            if now < grace {
                let locked = currentIndex
                lastSubtitleTime = subtitleTime
                if mode == .autoPause, isPlaying, !awaitingReplay, lines.indices.contains(locked) {
                    let end = lines[locked].end + subtitleOffset
                    if subtitleTime >= end - config.boundaryTolerance {
                        return autoPauseActions(for: locked, at: time)
                    }
                }
                return []
            }
            graceUntil = nil
        }

        let previousIndex = currentIndex
        let previousObserved = lastSubtitleTime
        lastSubtitleTime = subtitleTime

        // 3) 跨过上一句句尾（时间跳变场景）
        if mode == .autoPause, isPlaying, !awaitingReplay, lines.indices.contains(previousIndex) {
            let end = lines[previousIndex].end + subtitleOffset
            let crossedForward = previousObserved == nil || previousObserved! < end + 0.02
            if crossedForward, subtitleTime >= end - config.boundaryTolerance {
                return autoPauseActions(for: previousIndex, at: time)
            }
        }

        // 4) 更新当前句
        let index = lineIndex(at: subtitleTime)
        if index != currentIndex {
            currentIndex = index
            awaitingReplay = false
        }

        guard index >= 0, lines.indices.contains(index) else { return [] }
        let line = lines[index]
        guard line.end > line.start, subtitleTime >= line.end - config.boundaryTolerance else { return [] }

        switch mode {
        case .continuous:
            return []
        case .loopSentence:
            guard isPlaying, !awaitingReplay else { return [] }
            let target = max(0, line.start + subtitleOffset + 0.01)
            currentIndex = index
            lastSubtitleTime = target - subtitleOffset
            return [.seek(time: target, precise: true)]
        case .autoPause:
            guard isPlaying, !awaitingReplay else { return [] }
            return autoPauseActions(for: index, at: time)
        }
    }

    private func autoPauseActions(for index: Int, at time: Double) -> [PlaybackAction] {
        let line = lines[index]
        let end = line.end + subtitleOffset
        let start = line.start + subtitleOffset
        let rewindToStart = favoriteJumpLineIndex == index

        currentIndex = index
        awaitingReplay = true
        graceUntil = nil
        var actions: [PlaybackAction] = [.pause, .setAwaitingReplay(true)]

        if rewindToStart {
            let target = max(0, start + config.rewindLead)
            favoriteJumpLineIndex = nil
            actions.append(.rewind(time: target))
            actions.append(.log("autopause favorite line=\(index) rewind=\(Self.fmt(target))"))
        } else {
            if time > end + config.autoPauseSeekThreshold {
                actions.append(.seek(time: max(0, end), precise: false))
            }
            actions.append(.log("autopause line=\(index) end=\(Self.fmt(end))"))
        }
        return actions
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
