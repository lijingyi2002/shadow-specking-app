import Foundation

func feedbackReliableFrames(
    speechDuration: Double = 1.0,
    frameDuration: Double = 0.02,
    trailingSilence: Double = 1.5
) -> [Float] {
    let speechFrames = max(1, Int((speechDuration / frameDuration).rounded()))
    let silenceFrames = max(0, Int((trailingSilence / frameDuration).rounded()))
    return Array(repeating: 0.05, count: speechFrames)
        + Array(repeating: 0.001, count: silenceFrames)
}

@main
struct SpeakingFeedbackPolicyTests {
    static func main() async {
        startWatchdog()

        testTokenNormalizationAndExactMatch()
        testMissingSmallAndContentWords()
        testNegationIsContent()
        testExtraWordsAndFillers()
        testCompoundEquivalenceAndInterjections()
        testDuplicatesReplacementsAndLimits()
        testReliabilityGuards()
        testConfidenceGate()
        testTimingAnalyzerSilenceAndTailTrim()
        testTimingAnalyzerShortGapAndPausePatterns()
        testTimingAnalyzerLongSpeechWithAutoStopTail()
        testTimingAnalyzerPaceBoundaries()

        await RecordingFeedbackControllerTests.run()
        finish("SpeakingFeedback")
    }

    private static func testTokenNormalizationAndExactMatch() {
        let timing = reliableTiming(pace: .close, pause: .smooth)
        let exact = SpeakingFeedbackPolicy.analyze(
            targetSentence: "It’s a well-known game!",
            recognizedText: "it is a well known game",
            timing: timing
        )
        check(exact.reliability == .reliable, "大小写/弯引号/缩写/连字符归一后应可靠匹配")
        check(exact.missingContentWords.isEmpty, "完全匹配不应报漏内容词")
        check(exact.missingSmallWordCount == 0, "完全匹配不应报漏小词")
        check(exact.extraContentWords.isEmpty, "完全匹配不应报多词")

        let contraction = SpeakingFeedbackPolicy.analyze(
            targetSentence: "I can't do that.",
            recognizedText: "I cannot do that",
            timing: timing
        )
        check(contraction.reliability == .reliable, "can't 与 cannot 应归一")
        check(contraction.missingContentWords.isEmpty && contraction.missingSmallWordCount == 0, "can't/cannot 不应互相报漏词")

        let negativeContraction = SpeakingFeedbackPolicy.analyze(
            targetSentence: "We don't have time.",
            recognizedText: "we do not have time",
            timing: timing
        )
        check(negativeContraction.reliability == .reliable, "don't 与 do not 应归一")
        check(negativeContraction.missingContentWords.isEmpty && negativeContraction.missingSmallWordCount == 0, "don't/do not 不应产生差异")
    }

    private static func testMissingSmallAndContentWords() {
        let timing = reliableTiming(pace: .close, pause: .smooth)
        let smallOnly = SpeakingFeedbackPolicy.analyze(
            targetSentence: "The cat sat on the mat.",
            recognizedText: "cat sat mat",
            timing: timing
        )
        check(smallOnly.reliability == .reliable, "小词缺失仍应给出可靠结果")
        check(smallOnly.missingContentWords.isEmpty, "只漏功能词不应进入内容词错误")
        check(smallOnly.missingSmallWordCount == 3, "the/on/the 应聚合为 3 个小词缺失，实际 \(smallOnly.missingSmallWordCount)")

        let content = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats are delicious.",
            recognizedText: "Pineapple treats are",
            timing: timing
        )
        check(content.missingContentWords == ["delicious"], "应提示漏掉的内容词 delicious，实际 \(content.missingContentWords)")
        check(content.missingSmallWordCount == 0, "本句不应报漏小词")
    }

    private static func testNegationIsContent() {
        let result = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Do not follow him.",
            recognizedText: "Do follow him",
            timing: reliableTiming()
        )
        check(result.missingContentWords == ["not"], "漏掉 not 必须作为内容错误提示，实际 \(result.missingContentWords)")
        check(result.missingSmallWordCount == 0, "not 不应被归为小词")
    }

    private static func testExtraWordsAndFillers() {
        let timing = reliableTiming()
        let extra = SpeakingFeedbackPolicy.analyze(
            targetSentence: "The cat sat.",
            recognizedText: "The cat quickly sat loudly",
            timing: timing
        )
        check(extra.extraContentWords == ["quickly", "loudly"], "应提示多出的内容词，实际 \(extra.extraContentWords)")

        let ignored = SpeakingFeedbackPolicy.analyze(
            targetSentence: "The cat sat.",
            recognizedText: "the very cat sat please uh",
            timing: timing
        )
        check(ignored.extraContentWords.isEmpty, "very/please 小词与 uh 填充词不应作为多说的内容词")
        check(ignored.missingContentWords.isEmpty && ignored.missingSmallWordCount == 0, "忽略小词/填充词后内容应完整")
    }

    private static func testCompoundEquivalenceAndInterjections() {
        let timing = reliableTiming()
        let paired = SpeakingFeedbackPolicy.analyze(
            targetSentence: "I can give you a piggy back.",
            recognizedText: "I can give you a piggyback.",
            timing: timing
        )
        check(paired.reliability == .reliable, "piggy back 与 piggyback 应可靠匹配")
        check(paired.missingContentWords.isEmpty && paired.extraContentWords.isEmpty, "两词与合成词等价时不应误报漏词/多词")

        let reversed = SpeakingFeedbackPolicy.analyze(
            targetSentence: "I can give you a piggyback.",
            recognizedText: "I can give you a piggy back.",
            timing: timing
        )
        check(reversed.reliability == .reliable && reversed.missingContentWords.isEmpty && reversed.extraContentWords.isEmpty, "合成词与两词的反向匹配也应等价")

        let different = SpeakingFeedbackPolicy.analyze(
            targetSentence: "I can give you a piggy back.",
            recognizedText: "I can give you a piggy bank.",
            timing: timing
        )
        check(different.missingContentWords == ["back"], "错误的合成词仍应报出真实差异，实际 \(different.missingContentWords)")

        let interjection = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Aw, wow, carrots are delicious!",
            recognizedText: "Carrots are delicious!",
            timing: timing
        )
        check(interjection.missingContentWords.isEmpty, "aw/wow 不应作为内容漏词，实际 \(interjection.missingContentWords)")
        check(interjection.missingSmallWordCount == 2, "aw/wow 应计入小词提示，实际 \(interjection.missingSmallWordCount)")
    }

    private static func testDuplicatesReplacementsAndLimits() {
        let timing = reliableTiming()
        let duplicate = SpeakingFeedbackPolicy.analyze(
            targetSentence: "cat cat dog",
            recognizedText: "cat dog",
            timing: timing
        )
        check(duplicate.missingContentWords == ["cat"], "重复词应按出现次数只报漏一个 cat，实际 \(duplicate.missingContentWords)")

        let repeatedMissing = SpeakingFeedbackPolicy.analyze(
            targetSentence: "cat dog cat badger wolf",
            recognizedText: "dog wolf",
            timing: timing
        )
        check(repeatedMissing.missingContentWords == ["cat", "badger"], "缺失内容词应去重保序，实际 \(repeatedMissing.missingContentWords)")

        let replacement = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats.",
            recognizedText: "Apple treats.",
            timing: timing
        )
        check(replacement.missingContentWords == ["pineapple"], "替换词应报告漏 pineapple，实际 \(replacement.missingContentWords)")
        check(replacement.extraContentWords == ["apple"], "替换词应报告多 apple，实际 \(replacement.extraContentWords)")

        let manyMissing = SpeakingFeedbackPolicy.analyze(
            targetSentence: "alpha bravo charlie delta echo foxtrot golf hotel india",
            recognizedText: "alpha bravo charlie delta",
            timing: timing
        )
        check(manyMissing.missingContentWords == ["echo", "foxtrot", "golf", "hotel"], "漏词最多展示 4 个并保序，实际 \(manyMissing.missingContentWords)")

        let manyExtra = SpeakingFeedbackPolicy.analyze(
            targetSentence: "alpha bravo",
            recognizedText: "alpha bravo one two three four five",
            timing: timing
        )
        check(manyExtra.extraContentWords == ["one", "two", "three", "four"], "多词最多展示 4 个并保序，实际 \(manyExtra.extraContentWords)")
    }

    private static func testReliabilityGuards() {
        let reliable = reliableTiming()
        check(SpeakingFeedbackPolicy.analyze(targetSentence: "", recognizedText: "cat", timing: reliable).reliability == .unclear, "空目标应 unclear")
        check(SpeakingFeedbackPolicy.analyze(targetSentence: "cat", recognizedText: "", timing: reliable).reliability == .unclear, "空识别应 unclear")
        check(SpeakingFeedbackPolicy.analyze(targetSentence: "cat", recognizedText: "uh um er", timing: reliable).reliability == .unclear, "只有填充词应 unclear")

        let longTarget = "one two three four five six seven eight nine ten"
        let tooFew = SpeakingFeedbackPolicy.analyze(targetSentence: longTarget, recognizedText: "one two", timing: reliable)
        check(tooFew == .unclear, "有效识别词不足目标 35% 应 unclear")

        check(SpeakingFeedbackPolicy.analyze(targetSentence: "cat sat", recognizedText: "cat sat", timing: nil) == .unclear, "缺少时间分析应 unclear")
        let unreliableTiming = SpeechTimingSummary(
            speechStart: 0, speechEnd: 0, speechDuration: 0,
            noticeablePauseCount: 0, longPauseCount: 0, longestPause: 0,
            pace: nil, pausePattern: .unknown, isReliable: false
        )
        check(SpeakingFeedbackPolicy.analyze(targetSentence: "cat sat", recognizedText: "cat sat", timing: unreliableTiming) == .unclear, "不可靠时间分析应 unclear")

        let propagated = SpeakingFeedbackPolicy.analyze(
            targetSentence: "cat sat",
            recognizedText: "cat sat",
            timing: reliableTiming(pace: .slow, pause: .choppy)
        )
        check(propagated.pace == .slow && propagated.pausePattern == .choppy, "可靠结果应透传语速与停顿类型")
    }

    private static func testConfidenceGate() {
        let timing = reliableTiming(pace: .close, pause: .smooth)
        let low = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats",
            recognizedText: "Pineapple treats",
            timing: timing,
            recognitionConfidence: 0.54
        )
        check(low == .unclear, "平均置信度低于 0.55 必须判 unclear，不能输出误导性漏词")

        let boundary = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats",
            recognizedText: "Pineapple treats",
            timing: timing,
            recognitionConfidence: 0.55
        )
        check(boundary.reliability == .reliable, "平均置信度等于 0.55 应通过可靠性门槛")
        check(boundary.missingContentWords.isEmpty && boundary.extraContentWords.isEmpty, "边界置信度下匹配文本应保持完整")

        let unknownConfidence = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats",
            recognizedText: "Pineapple treats",
            timing: timing,
            recognitionConfidence: nil
        )
        check(unknownConfidence.reliability == .reliable, "置信度不可用时保持原有文本可靠性判断")

        let nanConfidence = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats",
            recognizedText: "Pineapple treats",
            timing: timing,
            recognitionConfidence: .nan
        )
        check(nanConfidence == .unclear, "NaN 置信度应判 unclear")

        let infiniteConfidence = SpeakingFeedbackPolicy.analyze(
            targetSentence: "Pineapple treats",
            recognizedText: "Pineapple treats",
            timing: timing,
            recognitionConfidence: .infinity
        )
        check(infiniteConfidence == .unclear, "非有限置信度应判 unclear")

        let transcription = RecordingTranscription(text: "Pineapple treats", averageConfidence: 0.8)
        check(transcription.text == "Pineapple treats", "RecordingTranscription 应保留识别文本")
        check(transcription.averageConfidence == 0.8, "RecordingTranscription 应保留平均置信度")
        let compatible = RecordingTranscription(text: "Hello")
        check(compatible.averageConfidence == nil, "RecordingTranscription 默认置信度应为 nil 以兼容旧调用")
    }

    private static func testTimingAnalyzerSilenceAndTailTrim() {
        let silent = SpeechTimingAnalyzer.analyze(
            rmsFrames: Array(repeating: 0.001, count: 100),
            targetDuration: 1,
            playbackRate: 1
        )
        check(!silent.isReliable && silent == .unavailable, "低噪全静音应判不可靠")

        let empty = SpeechTimingAnalyzer.analyze(rmsFrames: [], targetDuration: 1, playbackRate: 1)
        check(empty == .unavailable, "空 RMS 应不可靠")

        let trailing = SpeechTimingAnalyzer.analyze(
            rmsFrames: feedbackReliableFrames(speechDuration: 0.6, trailingSilence: 1.5),
            targetDuration: 0.6,
            playbackRate: 1
        )
        check(trailing.isReliable, "0.6s 语音+1.5s 尾部静音应可靠")
        check(abs(trailing.speechDuration - 0.6) < 0.05, "尾部静音应排除，speechDuration≈0.6，实际 \(trailing.speechDuration)")
        check(trailing.pausePattern == .smooth, "尾部静音不应算句内停顿")

        let tooShort = SpeechTimingAnalyzer.analyze(
            rmsFrames: feedbackReliableFrames(speechDuration: 0.2, trailingSilence: 1.5),
            targetDuration: 0.2,
            playbackRate: 1
        )
        check(!tooShort.isReliable, "有效语音不足 0.35s 应不可靠")
    }

    private static func testTimingAnalyzerShortGapAndPausePatterns() {
        let shortGapFrames = Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 5)
            + Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 75)
        let shortGap = SpeechTimingAnalyzer.analyze(rmsFrames: shortGapFrames, targetDuration: 1.3, playbackRate: 1)
        check(shortGap.isReliable, "0.1s 短间隙仍应可靠")
        check(shortGap.noticeablePauseCount == 0, "<0.12s 的间隙应合并，不算停顿，实际 \(shortGap.noticeablePauseCount)")
        check(shortGap.pausePattern == .smooth, "短间隙不应判 choppy")

        let oneNaturalPauseFrames = Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 20)
            + Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 75)
        let onePause = SpeechTimingAnalyzer.analyze(rmsFrames: oneNaturalPauseFrames, targetDuration: 1.6, playbackRate: 1)
        check(onePause.isReliable, "一次 0.4s 停顿录音应可靠")
        check(onePause.noticeablePauseCount == 1, "0.4s 应计 1 次明显停顿，实际 \(onePause.noticeablePauseCount)")
        check(onePause.longPauseCount == 0, "0.4s 不应计为长停顿")
        check(onePause.pausePattern == .smooth, "单次 0.4s 自然换气不应判明显停顿")

        let choppyFrames = Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 30)
            + Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 30)
            + Array(repeating: Float(0.05), count: 30)
            + Array(repeating: Float(0.001), count: 75)
        let choppy = SpeechTimingAnalyzer.analyze(rmsFrames: choppyFrames, targetDuration: 3.0, playbackRate: 1)
        check(choppy.isReliable, "两次长停顿录音仍应可靠")
        check(choppy.noticeablePauseCount == 2, "应有 2 次明显停顿，实际 \(choppy.noticeablePauseCount)")
        check(choppy.longPauseCount == 2, "应有 2 次长停顿，实际 \(choppy.longPauseCount)")
        check(choppy.pausePattern == .choppy, "两次长停顿应判中间明显停顿")
    }

    private static func testTimingAnalyzerLongSpeechWithAutoStopTail() {
        // 长句 + 自带 1.5s 等待停止静音：静音占比可能低于 20%，仍需正确去掉尾静音。
        let frames = feedbackReliableFrames(speechDuration: 8.0, trailingSilence: 1.5)
        let summary = SpeechTimingAnalyzer.analyze(rmsFrames: frames, targetDuration: 8.0, playbackRate: 1)
        check(summary.isReliable, "8s 长句加 1.5s 自动停止尾部静音必须可靠")
        check(abs(summary.speechDuration - 8.0) < 0.12, "长句 speechDuration 应≈8.0，实际 \(summary.speechDuration)")
        check(summary.pausePattern == .smooth, "长句无内部停顿应判 smooth")
    }

    private static func testTimingAnalyzerPaceBoundaries() {
        func pace(speech: Double, target: Double, rate: Float = 1.0) -> SpeechPace? {
            SpeechTimingAnalyzer.analyze(
                rmsFrames: feedbackReliableFrames(speechDuration: speech, trailingSilence: 1.5),
                targetDuration: target,
                playbackRate: rate
            ).pace
        }
        check(pace(speech: 1.58, target: 2.0) == .fast, "ratio 0.79 应偏快")
        check(pace(speech: 1.60, target: 2.0) == .close, "ratio 0.80 应为接近示范（边界）")
        check(pace(speech: 2.50, target: 2.0) == .close, "ratio 1.25 应为接近示范（边界）")
        check(pace(speech: 2.52, target: 2.0) == .slow, "ratio 1.26 应偏慢")
        check(pace(speech: 1.58, target: 3.0, rate: 1.5) == .fast, "1.5× 时目标时长应按 2.0s 换算")
        check(pace(speech: 1.60, target: 3.0, rate: 1.5) == .close, "1.5× 边界应接近示范")
    }

    private static func reliableTiming(
        pace: SpeechPace? = .close,
        pause: PausePattern = .smooth
    ) -> SpeechTimingSummary {
        SpeechTimingSummary(
            speechStart: 0,
            speechEnd: 1,
            speechDuration: 1,
            noticeablePauseCount: pause == .choppy ? 2 : 0,
            longPauseCount: pause == .choppy ? 2 : 0,
            longestPause: pause == .choppy ? 0.6 : 0,
            pace: pace,
            pausePattern: pause,
            isReliable: true
        )
    }
}
