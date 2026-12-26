import Foundation

private struct FakeFeedbackError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

private struct FakeTranscriptionResponse: Sendable {
    var text: String = ""
    var errorMessage: String? = nil
    var delayNanoseconds: UInt64 = 0
    var hangsUntilCancelled: Bool = false
}

private actor FakeRecordingTranscriber: RecordingTranscribing {
    nonisolated let isSupported: Bool
    private let responses: [String: FakeTranscriptionResponse]
    private var calls: [String] = []

    init(isSupported: Bool = true, responses: [String: FakeTranscriptionResponse]) {
        self.isSupported = isSupported
        self.responses = responses
    }

    func transcribe(url: URL) async throws -> RecordingTranscription {
        let key = url.lastPathComponent
        calls.append(key)
        let response = responses[key] ?? responses["*"] ?? FakeTranscriptionResponse()
        if response.hangsUntilCancelled {
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }
        if response.delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: response.delayNanoseconds)
        }
        if let errorMessage = response.errorMessage {
            throw FakeFeedbackError(message: errorMessage)
        }
        return RecordingTranscription(text: response.text)
    }

    func callList() -> [String] { calls }
}

private struct FakeTimingResponse: Sendable {
    var frames: [Float] = []
    var errorMessage: String? = nil
    var delayNanoseconds: UInt64 = 0
}

private actor FakeRecordingTimingExtractor: RecordingTimingExtracting {
    private let response: FakeTimingResponse

    init(response: FakeTimingResponse) {
        self.response = response
    }

    func rmsFrames(from url: URL) async throws -> [Float] {
        if response.delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: response.delayNanoseconds)
        }
        if let errorMessage = response.errorMessage {
            throw FakeFeedbackError(message: errorMessage)
        }
        return response.frames
    }
}

@MainActor
enum RecordingFeedbackControllerTests {
    static func run() async {
        await testSuccess()
        await testUnsupported()
        await testTranscriptionFailure()
        await testTimeout()
        await testCancel()
        await testLatestRequestWins()
        await testTimingFailureBecomesUnclear()
    }

    private static func testSuccess() async {
        let transcriber = FakeRecordingTranscriber(responses: [
            "line-1.m4a": .init(text: "Pineapple treats"),
        ])
        let timing = FakeRecordingTimingExtractor(response: .init(
            frames: feedbackReliableFrames(speechDuration: 1.0)
        ))
        let controller = RecordingFeedbackController(
            transcriber: transcriber,
            timingExtractor: timing,
            timeoutNanoseconds: 2_000_000_000
        )

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/line-1.m4a"),
            targetSentence: "Pineapple treats.",
            targetDuration: 1.0,
            playbackRate: 1.0
        )
        check(controller.state == .checking, "check 后应立即进入 checking")
        guard let result = await waitForResult(controller) else {
            check(false, "成功路径应产生 result")
            return
        }
        check(result.reliability == .reliable, "成功路径应为 reliable")
        check(result.missingContentWords.isEmpty && result.extraContentWords.isEmpty, "完全匹配不应报错词")
        check(result.pace == .close, "1.0s/1.0s 应判接近示范")
        check(result.pausePattern == .smooth, "无内部停顿应较连贯")
    }

    private static func testUnsupported() async {
        let transcriber = FakeRecordingTranscriber(isSupported: false, responses: [:])
        let timing = FakeRecordingTimingExtractor(response: .init(frames: feedbackReliableFrames()))
        let controller = RecordingFeedbackController(transcriber: transcriber, timingExtractor: timing)

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/line-1.m4a"),
            targetSentence: "Hello.",
            targetDuration: 1,
            playbackRate: 1
        )
        check(controller.state == .failed("录音检查需要 iPadOS 26 或更高版本"), "不支持系统应立即给出明确文案")
        check(await transcriber.callList().isEmpty, "不支持系统不应调用转写器")
    }

    private static func testTranscriptionFailure() async {
        let transcriber = FakeRecordingTranscriber(responses: [
            "line-1.m4a": .init(errorMessage: "模拟识别失败"),
        ])
        let timing = FakeRecordingTimingExtractor(response: .init(frames: feedbackReliableFrames()))
        let controller = RecordingFeedbackController(
            transcriber: transcriber,
            timingExtractor: timing,
            timeoutNanoseconds: 2_000_000_000
        )

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/line-1.m4a"),
            targetSentence: "Hello world.",
            targetDuration: 1,
            playbackRate: 1
        )
        let failed = await waitForState(controller) { if case .failed = $0 { return true }; return false }
        check(failed, "转写失败应进入 failed 状态")
        check(controller.state == .failed("模拟识别失败"), "应保留 transcribe 错误的本地化文案，实际 \(controller.state)")
    }

    private static func testTimeout() async {
        let transcriber = FakeRecordingTranscriber(responses: [
            "line-1.m4a": .init(text: "hello world", delayNanoseconds: 1_000_000_000),
        ])
        let timing = FakeRecordingTimingExtractor(response: .init(frames: feedbackReliableFrames()))
        let controller = RecordingFeedbackController(
            transcriber: transcriber,
            timingExtractor: timing,
            timeoutNanoseconds: 40_000_000
        )

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/line-1.m4a"),
            targetSentence: "Hello world.",
            targetDuration: 1,
            playbackRate: 1
        )
        let failed = await waitForState(controller) { if case .failed = $0 { return true }; return false }
        check(failed, "超时应进入 failed 状态")
        check(controller.state == .failed("检查超时，请重试"), "超时文案应明确，实际 \(controller.state)")
    }

    private static func testCancel() async {
        let transcriber = FakeRecordingTranscriber(responses: [
            "line-1.m4a": .init(text: "hello world", hangsUntilCancelled: true),
        ])
        let timing = FakeRecordingTimingExtractor(response: .init(frames: feedbackReliableFrames()))
        let controller = RecordingFeedbackController(transcriber: transcriber, timingExtractor: timing)

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/line-1.m4a"),
            targetSentence: "Hello world.",
            targetDuration: 1,
            playbackRate: 1
        )
        check(controller.state == .checking, "开始检查应处于 checking")
        controller.cancel()
        check(controller.state == .idle, "cancel 应立即清回 idle")
        try? await Task.sleep(nanoseconds: 80_000_000)
        check(controller.state == .idle, "取消后的旧任务不得覆盖 idle")
    }

    private static func testLatestRequestWins() async {
        let transcriber = FakeRecordingTranscriber(responses: [
            "first.m4a": .init(text: "hello", delayNanoseconds: 160_000_000),
            "second.m4a": .init(text: "hello world", delayNanoseconds: 10_000_000),
        ])
        let timing = FakeRecordingTimingExtractor(response: .init(frames: feedbackReliableFrames()))
        let controller = RecordingFeedbackController(
            transcriber: transcriber,
            timingExtractor: timing,
            timeoutNanoseconds: 2_000_000_000
        )

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/first.m4a"),
            targetSentence: "hello world",
            targetDuration: 1,
            playbackRate: 1
        )
        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/second.m4a"),
            targetSentence: "hello world",
            targetDuration: 1,
            playbackRate: 1
        )
        guard let result = await waitForResult(controller) else {
            check(false, "第二次请求应产生 result")
            return
        }
        check(result.missingContentWords.isEmpty, "第二次完整识别应无漏词")
        try? await Task.sleep(nanoseconds: 220_000_000)
        guard case .result(let finalResult) = controller.state else {
            check(false, "旧请求晚到不得覆盖新结果")
            return
        }
        check(finalResult.missingContentWords.isEmpty, "晚到的第一请求不得变成漏 world，实际 \(finalResult.missingContentWords)")
    }

    private static func testTimingFailureBecomesUnclear() async {
        let transcriber = FakeRecordingTranscriber(responses: [
            "line-1.m4a": .init(text: "Pineapple treats"),
        ])
        let timing = FakeRecordingTimingExtractor(response: .init(errorMessage: "音频分析失败"))
        let controller = RecordingFeedbackController(
            transcriber: transcriber,
            timingExtractor: timing,
            timeoutNanoseconds: 2_000_000_000
        )

        controller.check(
            recordingURL: URL(fileURLWithPath: "/tmp/line-1.m4a"),
            targetSentence: "Pineapple treats.",
            targetDuration: 1,
            playbackRate: 1
        )
        guard let result = await waitForResult(controller) else {
            check(false, "时间分析失败应仍返回 unclear result")
            return
        }
        check(result.reliability == .unclear, "时间分析失败不应误报可靠结果")
        check(result.missingContentWords.isEmpty && result.extraContentWords.isEmpty, "unclear 不应列表词")
        check(result.pace == nil && result.pausePattern == .unknown, "unclear 不应给语速或停顿判断")
    }

    private static func waitForResult(_ controller: RecordingFeedbackController) async -> SpeakingFeedbackResult? {
        for _ in 0..<250 {
            if case .result(let result) = controller.state { return result }
            if case .failed = controller.state { return nil }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    private static func waitForState(
        _ controller: RecordingFeedbackController,
        condition: @escaping (RecordingFeedbackController.State) -> Bool
    ) async -> Bool {
        for _ in 0..<250 {
            if condition(controller.state) { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition(controller.state)
    }
}
