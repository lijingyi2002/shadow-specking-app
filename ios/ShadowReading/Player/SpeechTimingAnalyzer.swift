import Foundation

/// 用短时 RMS 帧估计真正说话的起止、明显停顿与粗略语速。
/// 不识别词边界、重音或语调；所有阈值集中在这里，后续可用真实录音校准。
enum SpeechTimingAnalyzer {
    static let defaultFrameDuration: TimeInterval = 0.02
    static let minimumSpeechLevel: Float = 0.004
    static let highThresholdFloor: Float = 0.0035
    static let lowThresholdFloor: Float = 0.0020
    static let hysteresisFrameCount = 3
    static let mergeGapThreshold: TimeInterval = 0.12
    static let minimumSpeechDuration: TimeInterval = 0.35
    static let minimumActiveFrameDuration: TimeInterval = 0.20
    static let noticeablePauseThreshold: TimeInterval = 0.35
    static let longPauseThreshold: TimeInterval = 0.50
    static let choppyLongestPauseThreshold: TimeInterval = 0.80
    static let choppyPauseRatioThreshold: Double = 0.28
    static let fastRatioThreshold: Double = 0.80
    static let slowRatioThreshold: Double = 1.25

    static func analyze(
        rmsFrames: [Float],
        frameDuration: TimeInterval = defaultFrameDuration,
        targetDuration: Double,
        playbackRate: Float
    ) -> SpeechTimingSummary {
        guard frameDuration.isFinite, frameDuration > 0, !rmsFrames.isEmpty else {
            return .unavailable
        }
        let frames = rmsFrames.map { value in
            value.isFinite ? max(0, value) : 0
        }
        let speechLevel = percentile(frames, 0.90)
        guard speechLevel >= minimumSpeechLevel else { return .unavailable }
        // 短录音里尾部静音占比可能不足 20%，p20 会落到语音电平并抬高阈值。
        // 将噪声基准限制在语音电平的低比例以下，避免整段被误判为无语音。
        let noiseFloor = min(percentile(frames, 0.20), speechLevel * 0.25)

        let highThreshold = max(highThresholdFloor, noiseFloor * 2.0, speechLevel * 0.18)
        let lowThreshold = max(lowThresholdFloor, noiseFloor * 1.4, speechLevel * 0.10)

        var runs: [(start: Int, end: Int)] = []
        var inSpeech = false
        var consecutiveHigh = 0
        var consecutiveLow = 0
        var candidateStart = 0

        for index in frames.indices {
            let value = frames[index]
            if !inSpeech {
                if value >= highThreshold {
                    if consecutiveHigh == 0 { candidateStart = index }
                    consecutiveHigh += 1
                    if consecutiveHigh >= hysteresisFrameCount {
                        inSpeech = true
                        consecutiveLow = 0
                        runs.append((start: candidateStart, end: index + 1))
                    }
                } else {
                    consecutiveHigh = 0
                }
            } else if value <= lowThreshold {
                consecutiveLow += 1
                if consecutiveLow >= hysteresisFrameCount {
                    let runEnd = max(runs[runs.count - 1].start + 1, index - hysteresisFrameCount + 1)
                    runs[runs.count - 1].end = runEnd
                    inSpeech = false
                    consecutiveHigh = 0
                    consecutiveLow = 0
                }
            } else {
                consecutiveLow = 0
                runs[runs.count - 1].end = index + 1
            }
        }

        guard !runs.isEmpty else { return .unavailable }
        let merged = mergeShortGaps(runs, frameDuration: frameDuration)
        let speechStart = Double(merged[0].start) * frameDuration
        let speechEnd = Double(merged[merged.count - 1].end) * frameDuration
        let speechDuration = max(0, speechEnd - speechStart)

        var activeFrameCount = 0
        for run in merged {
            for index in run.start..<run.end where frames[index] >= lowThreshold {
                activeFrameCount += 1
            }
        }
        let activeDuration = Double(activeFrameCount) * frameDuration
        guard speechDuration >= minimumSpeechDuration,
              activeDuration >= minimumActiveFrameDuration else {
            return .unavailable
        }

        var gaps: [TimeInterval] = []
        if merged.count > 1 {
            for index in 1..<merged.count {
                let gap = Double(max(0, merged[index].start - merged[index - 1].end)) * frameDuration
                if gap >= noticeablePauseThreshold {
                    gaps.append(gap)
                }
            }
        }
        let noticeablePauseCount = gaps.count
        let longPauseCount = gaps.filter { $0 >= longPauseThreshold }.count
        let totalPauseDuration = gaps.reduce(0, +)
        let longestPause = gaps.max() ?? 0

        let pausePattern: PausePattern
        if longPauseCount >= 2
            || longestPause >= choppyLongestPauseThreshold
            || (speechDuration >= 2.5 && totalPauseDuration / speechDuration >= choppyPauseRatioThreshold) {
            pausePattern = .choppy
        } else {
            pausePattern = .smooth
        }

        let pace = paceFor(
            speechDuration: speechDuration,
            targetDuration: targetDuration,
            playbackRate: playbackRate
        )

        return SpeechTimingSummary(
            speechStart: speechStart,
            speechEnd: speechEnd,
            speechDuration: speechDuration,
            noticeablePauseCount: noticeablePauseCount,
            longPauseCount: longPauseCount,
            longestPause: longestPause,
            pace: pace,
            pausePattern: pausePattern,
            isReliable: true
        )
    }

    private static func percentile(_ values: [Float], _ fraction: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let position = fraction * Double(sorted.count - 1)
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        if lower == upper { return sorted[lower] }
        let weight = Float(position - Double(lower))
        return sorted[lower] * (1 - weight) + sorted[upper] * weight
    }

    private static func mergeShortGaps(
        _ runs: [(start: Int, end: Int)],
        frameDuration: TimeInterval
    ) -> [(start: Int, end: Int)] {
        var merged: [(start: Int, end: Int)] = []
        for run in runs {
            if let previous = merged.last {
                let gap = Double(max(0, run.start - previous.end)) * frameDuration
                if gap < mergeGapThreshold {
                    merged[merged.count - 1].end = max(previous.end, run.end)
                    continue
                }
            }
            merged.append(run)
        }
        return merged
    }

    private static func paceFor(
        speechDuration: TimeInterval,
        targetDuration: Double,
        playbackRate: Float
    ) -> SpeechPace? {
        guard targetDuration.isFinite, targetDuration > 0 else { return nil }
        let rate = playbackRate.isFinite ? min(max(playbackRate, 0.6), 1.5) : 1.0
        let expected = targetDuration / Double(rate)
        guard expected > 0 else { return nil }
        let ratio = speechDuration / expected
        if ratio < fastRatioThreshold { return .fast }
        if ratio > slowRatioThreshold { return .slow }
        return .close
    }
}
