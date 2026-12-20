import Foundation

// 纯逻辑测试：不依赖 NAS / 播放器 / 设备；运行 ./scripts/test-playback-session.sh

var failures = 0
var passed = 0

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failures += 1
        print("FAIL [line \(line)] \(message)")
    }
}

func hasSeek(_ actions: [PlaybackAction], time: Double, precise: Bool? = nil, tol: Double = 0.001) -> Bool {
    actions.contains { action in
        switch action {
        case .seek(let t, let p):
            return abs(t - time) <= tol && (precise == nil || p == precise)
        case .rewind(let t):
            // 收藏回句首是精确 Seek；precise == false 时不匹配
            return abs(t - time) <= tol && (precise == nil || precise == true)
        default:
            return false
        }
    }
}

func hasRewind(_ actions: [PlaybackAction], time: Double, tol: Double = 0.001) -> Bool {
    actions.contains { action in
        if case .rewind(let t) = action { return abs(t - time) <= tol }
        return false
    }
}

func hasPause(_ actions: [PlaybackAction]) -> Bool {
    actions.contains { $0 == .pause }
}

func hasPlay(_ actions: [PlaybackAction]) -> Bool {
    actions.contains { $0 == .play }
}

func lines(_ pairs: [(Double, Double)]) -> [SubtitleLine] {
    pairs.enumerated().map { SubtitleLine(id: $0.offset, start: $0.element.0, end: $0.element.1, en: "line \($0.offset)", cn: nil) }
}

let loveMonster = lines([
    (321.80, 327.64), // 0: 5:21 Love Monster knew...
    (333.08, 336.12), // 1: 5:33 Hey, you look like...
    (336.28, 338.84), // 2: 5:36 This song always helps...
    (345.00, 350.00), // 3
])

let bluey = lines([
    (6.20, 7.467),   // 0: [music stops]
    (7.467, 17.867), // 1: * Mum * Dad
])

@main
struct PlaybackSessionTests {
    static func main() {
        testNormalAutoPause()
        testConsecutiveFavoriteLine51()
        testConsecutiveFavoriteLine52EarlyLanding()
        testVLCBoundaryFavoriteAtPreviousEnd()
        testSeekToLinePausesAtEndNotRewind()
        testBackwardSeekNotClearedByOldTime()
        testHistoryResume()
        testOvershootFallback()
        testLoopAndContinuous()
        testPendingTimeout()
        testRecordingLineIndex()
        testFavoriteOffsetResolution()

        print("\n\(passed) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func testNormalAutoPause() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        check(s.tick(time: 321.90, isPlaying: true, now: 0) == [], "normal: first tick only updates state")
        check(s.currentIndex == 0, "normal: current line 0")

        let actions = s.tick(time: 327.60, isPlaying: true, now: 1)
        check(hasPause(actions), "normal: pause at line end")
        check(s.awaitingReplay, "normal: awaiting replay")
        check(s.currentIndex == 0, "normal: still line 0")
        check(!actions.contains { if case .seek = $0 { return true }; return false }, "normal: no rewind seek when already near end")

        // 暂停后下一帧：不得把高亮滚到下一句 / 清 awaitingReplay
        let paused = s.tick(time: 327.60, isPlaying: false, now: 1.1)
        check(paused == [], "normal: paused tick no actions")
        check(s.currentIndex == 0 && s.awaitingReplay, "normal: paused tick keeps target line and awaitingReplay")
    }

    static func testConsecutiveFavoriteLine51() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        let start = s.begin(.favorite(lineIndex: 1, start: 333.08), now: 0)
        check(hasSeek(start, time: 333.08, precise: true) && hasPlay(start), "fav51: seek+play at 333.08")
        check(s.currentIndex == 1 && s.favoriteJumpLineIndex == 1, "fav51: target line 1")

        check(s.tick(time: 333.08, isPlaying: true, now: 0.1) == [], "fav51: early landing before target+30ms stays pending")
        check(s.pendingNavigationIndex == 1, "fav51: pending kept")
        check(s.tick(time: 333.20, isPlaying: true, now: 0.2) == [], "fav51: clears at 333.20")
        check(s.pendingNavigationIndex == nil, "fav51: pending cleared")
        check(s.currentIndex == 1, "fav51: index 1 after clear")
        check(s.tick(time: 333.30, isPlaying: true, now: 0.3) == [], "fav51: grace keeps line 1")

        let actions = s.tick(time: 336.10, isPlaying: true, now: 3.0)
        check(hasPause(actions), "fav51: pauses after target line")
        check(hasRewind(actions, time: 333.10) && hasSeek(actions, time: 333.10, precise: true), "fav51: rewinds to line start + 20ms")
        check(s.currentIndex == 1, "fav51: stays on line 1")
        check(s.favoriteJumpLineIndex == nil, "fav51: favorite jump consumed")
        check(s.awaitingReplay, "fav51: awaiting replay")

        check(s.tick(time: 333.10, isPlaying: false, now: 3.1) == [], "fav51: paused at start, no extra action")
        check(s.currentIndex == 1, "fav51: line 1 highlighted at 5:33")
    }

    static func testConsecutiveFavoriteLine52EarlyLanding() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        _ = s.begin(.favorite(lineIndex: 2, start: 336.28), now: 0)

        // 旧 bug：Seek 落在 336.26 / 336.27，提前清 pending 会算回上一句并停在 5:36。
        check(s.tick(time: 336.26, isPlaying: true, now: 0.1) == [], "fav52: 336.26 stays pending")
        check(s.tick(time: 336.27, isPlaying: true, now: 0.2) == [], "fav52: 336.27 stays pending")
        check(s.pendingNavigationIndex == 2, "fav52: pending kept through boundary jitter")
        check(s.currentIndex == 2, "fav52: index still target while pending")

        check(s.tick(time: 336.40, isPlaying: true, now: 0.3) == [], "fav52: clears after passing target")
        check(s.pendingNavigationIndex == nil, "fav52: pending cleared")
        check(s.currentIndex == 2, "fav52: index 2 after clear")

        // 回抖也不应跳回上一句
        check(s.tick(time: 336.39, isPlaying: true, now: 0.4) == [], "fav52: grace absorbs slight jitter")
        check(s.currentIndex == 2, "fav52: index stays 2 under grace")

        let actions = s.tick(time: 338.80, isPlaying: true, now: 3.0)
        check(hasPause(actions), "fav52: pauses after target line")
        check(hasSeek(actions, time: 336.30, precise: true), "fav52: rewinds to 336.30")
        check(s.currentIndex == 2, "fav52: stays on line 2 (not line 1)")
        check(s.favoriteJumpLineIndex == nil, "fav52: favorite jump consumed")
        check(!hasSeek(actions, time: 336.12), "fav52: never seeks to previous line end")
    }

    static func testVLCBoundaryFavoriteAtPreviousEnd() {
        let s = PlaybackSession()
        s.load(lines: bluey)
        _ = s.begin(.favorite(lineIndex: 1, start: 7.467), now: 0)
        check(s.tick(time: 7.47, isPlaying: true, now: 0.1) == [], "vlc: 7.47 still pending (target 7.467+30ms)")
        check(s.pendingNavigationIndex == 1, "vlc: pending kept at boundary")
        check(s.tick(time: 7.57, isPlaying: true, now: 0.2) == [], "vlc: clears at 7.57")
        check(s.currentIndex == 1, "vlc: target line 1")
        check(s.tick(time: 7.60, isPlaying: true, now: 0.3) == [], "vlc: grace")

        let actions = s.tick(time: 17.82, isPlaying: true, now: 11.0)
        check(hasPause(actions), "vlc: pauses at target end")
        check(hasSeek(actions, time: 7.487, precise: true), "vlc: rewinds to 7.467+20ms")
        check(s.currentIndex == 1, "vlc: stays line 1")
    }

    static func testSeekToLinePausesAtEndNotRewind() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        let start = s.seekToLine(1, now: 0)
        check(hasSeek(start, time: 333.09, precise: true) && hasPlay(start), "nav: seek line start+10ms and play")
        check(s.favoriteJumpLineIndex == nil, "nav: not a favorite jump")
        check(s.tick(time: 333.10, isPlaying: true, now: 0.1) == [], "nav: pending before target+30ms")
        check(s.tick(time: 333.20, isPlaying: true, now: 0.2) == [], "nav: clears at 333.20")
        check(s.currentIndex == 1, "nav: line 1")

        let actions = s.tick(time: 336.10, isPlaying: true, now: 3.0)
        check(hasPause(actions), "nav: pauses at end")
        check(!hasSeek(actions, time: 333.10), "nav: does NOT rewind to start")
        check(s.awaitingReplay, "nav: awaiting replay")
    }

    static func testBackwardSeekNotClearedByOldTime() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        // 当前停在靠后的 line 2（336.28-338.84），往回跳到 line 0（321.8）；Seek 落地前旧时间 338.8 不能把 pending 清掉。
        _ = s.tick(time: 338.80, isPlaying: true, now: 0)
        _ = s.seek(to: 338.80, now: 1)
        let actions = s.seekToLine(0, now: 2)
        check(hasSeek(actions, time: 321.81, precise: true) && hasPlay(actions), "back: seeks to line 0")
        check(s.currentIndex == 0, "back: target index set immediately")
        check(s.tick(time: 338.80, isPlaying: true, now: 2.1) == [], "back: old time does not clear pending")
        check(s.pendingNavigationIndex == 0, "back: pending kept while old time is far ahead")
        check(s.currentIndex == 0, "back: not rolled back to stale line")
        check(s.tick(time: 321.90, isPlaying: true, now: 2.3) == [], "back: seek lands, pending clears")
        check(s.pendingNavigationIndex == nil, "back: pending cleared after landing")
        check(s.currentIndex == 0, "back: line 0 active")
        check(s.tick(time: 327.60, isPlaying: true, now: 4.0).contains(.pause), "back: auto-pause at line 0 end")
    }

    static func testHistoryResume() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        let start = s.begin(.history(position: 326.50), now: 0)
        check(hasSeek(start, time: 326.50, precise: false) && hasPlay(start), "history: seek position+play")
        check(s.currentIndex == 0, "history: resolves line 0")
        check(s.tick(time: 326.50, isPlaying: true, now: 0.1) == [], "history: pending before target+30ms")
        check(s.tick(time: 326.60, isPlaying: true, now: 0.2) == [], "history: clears")
        check(s.currentIndex == 0, "history: line 0")
        let actions = s.tick(time: 327.60, isPlaying: true, now: 3.0)
        check(hasPause(actions), "history: pauses at line end")
        check(!hasSeek(actions, time: 321.80), "history: no favorite rewind")
    }

    static func testOvershootFallback() {
        let history = PlaybackSession()
        history.load(lines: loveMonster)
        _ = history.begin(.history(position: 333.08), now: 0)
        let historyActions = history.tick(time: 340.00, isPlaying: true, now: 0.1)
        check(historyActions == [], "overshoot history: no immediate autopause")
        check(history.pendingNavigationIndex == nil, "overshoot history: pending cleared")
        check(history.favoriteJumpLineIndex == nil, "overshoot history: no favorite state")
        check(history.currentIndex == 2, "overshoot history: follows actual time (line 2)")

        // 收藏初始 Seek 慢于目标句尾时，不能丢掉“回句首”标记。
        let favorite = PlaybackSession()
        favorite.load(lines: loveMonster)
        _ = favorite.begin(.favorite(lineIndex: 1, start: 333.08), now: 0)
        let actions = favorite.tick(time: 340.00, isPlaying: true, now: 0.1)
        check(actions == [], "overshoot favorite: no immediate autopause")
        check(favorite.pendingNavigationIndex == nil, "overshoot favorite: pending cleared")
        check(favorite.favoriteJumpLineIndex == 1, "overshoot favorite: rewind marker kept")
        check(favorite.currentIndex == 1, "overshoot favorite: target line kept")
        let rewind = favorite.tick(time: 340.10, isPlaying: true, now: 0.2)
        check(hasPause(rewind), "overshoot favorite: pauses")
        check(hasRewind(rewind, time: 333.10), "overshoot favorite: rewinds to line start")
    }

    static func testLoopAndContinuous() {
        let loop = PlaybackSession()
        loop.load(lines: loveMonster)
        loop.setMode(.loopSentence)
        _ = loop.tick(time: 321.90, isPlaying: true, now: 0)
        let loopActions = loop.tick(time: 327.60, isPlaying: true, now: 1)
        check(hasSeek(loopActions, time: 321.81, precise: true), "loop: seek back to line start+10ms")
        check(loop.currentIndex == 0 && !loop.awaitingReplay, "loop: stays line 0, not awaiting replay")

        let cont = PlaybackSession()
        cont.load(lines: loveMonster)
        cont.setMode(.continuous)
        _ = cont.tick(time: 321.90, isPlaying: true, now: 0)
        let contActions = cont.tick(time: 327.60, isPlaying: true, now: 1)
        check(contActions == [], "continuous: no pause")
        check(!cont.awaitingReplay, "continuous: not awaiting replay")
    }

    static func testPendingTimeout() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        _ = s.begin(.favorite(lineIndex: 2, start: 336.28), now: 0)
        let actions = s.tick(time: 0.00, isPlaying: true, now: 4.0)
        check(actions == [], "timeout: no immediate action")
        check(s.pendingNavigationIndex == nil, "timeout: pending cleared")
        check(s.currentIndex == 2, "timeout: target line kept, not old line")
        check(s.favoriteJumpLineIndex == 2, "timeout: favorite still pending for rewind")
    }

    static func testRecordingLineIndex() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        check(s.recordingLineIndex() == 0, "recording: fallback before any tick")
        _ = s.tick(time: 333.20, isPlaying: true, now: 0)
        check(s.currentIndex == 1 && s.recordingLineIndex() == 1, "recording: follows currentIndex")
        _ = s.seek(to: 336.40, now: 1)
        check(s.currentIndex == 2 && s.recordingLineIndex() == 2, "recording: follows manual seek")
    }

    static func testFavoriteOffsetResolution() {
        let s = PlaybackSession()
        s.load(lines: loveMonster)
        s.setSubtitleOffset(0.5)
        // 收藏时 offset=0，当前 offset=0.5；仍应按收藏的 lineIndex 锁定目标句，并回到当前 offset 下的句首。
        _ = s.begin(.favorite(lineIndex: 1, start: 333.08), now: 0)
        check(s.currentIndex == 1 && s.favoriteJumpLineIndex == 1, "offset: lineIndex keeps target line")
        _ = s.tick(time: 333.08, isPlaying: true, now: 0.1)
        _ = s.tick(time: 333.40, isPlaying: true, now: 0.2)
        check(s.currentIndex == 1, "offset: target line after pending")
        let actions = s.tick(time: 336.60, isPlaying: true, now: 3.0)
        check(hasSeek(actions, time: 333.60, precise: true), "offset: rewind uses current offset (333.08+0.5+0.02)")
    }
}
