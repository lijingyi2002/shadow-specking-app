import Combine
import Foundation

struct RecordingTranscription: Equatable, Sendable {
    let text: String
    let averageConfidence: Double?

    init(text: String, averageConfidence: Double? = nil) {
        self.text = text
        self.averageConfidence = averageConfidence
    }
}

protocol RecordingTranscribing: Sendable {
    var isSupported: Bool { get }
    func transcribe(url: URL) async throws -> RecordingTranscription
}

protocol RecordingTimingExtracting: Sendable {
    func rmsFrames(from url: URL) async throws -> [Float]
}

enum RecordingFeedbackError: LocalizedError, Sendable {
    case timeout

    var errorDescription: String? {
        switch self {
        case .timeout:
            return "检查超时，请重试"
        }
    }
}

@MainActor
final class RecordingFeedbackController: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case result(SpeakingFeedbackResult)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    var isChecking: Bool {
        if case .checking = state { return true }
        return false
    }

    var hasResult: Bool {
        if case .result = state { return true }
        return false
    }

    private let transcriber: RecordingTranscribing
    private let timingExtractor: RecordingTimingExtracting
    private let timeoutNanoseconds: UInt64
    private var requestID = UUID()
    private var analysisTask: Task<Void, Never>?

    init(
        transcriber: RecordingTranscribing,
        timingExtractor: RecordingTimingExtracting,
        timeoutNanoseconds: UInt64 = 60_000_000_000
    ) {
        self.transcriber = transcriber
        self.timingExtractor = timingExtractor
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    deinit {
        analysisTask?.cancel()
    }

    func check(
        recordingURL: URL,
        targetSentence: String,
        targetDuration: Double,
        playbackRate: Float
    ) {
        analyzeTaskCancel()
        guard transcriber.isSupported else {
            state = .failed("录音检查需要 iPadOS 26 或更高版本")
            return
        }

        let request = UUID()
        requestID = request
        state = .checking

        let transcriber = self.transcriber
        let timingExtractor = self.timingExtractor
        let timeoutNanoseconds = self.timeoutNanoseconds
        analysisTask = Task { [weak self] in
            do {
                let result = try await Self.performAnalysis(
                    recordingURL: recordingURL,
                    targetSentence: targetSentence,
                    targetDuration: targetDuration,
                    playbackRate: playbackRate,
                    transcriber: transcriber,
                    timingExtractor: timingExtractor,
                    timeoutNanoseconds: timeoutNanoseconds
                )
                guard let self, !Task.isCancelled, self.requestID == request else { return }
                self.state = .result(result)
                self.analysisTask = nil
            } catch is CancellationError {
                guard let self, self.requestID == request else { return }
                self.state = .idle
                self.analysisTask = nil
            } catch {
                guard let self, !Task.isCancelled, self.requestID == request else { return }
                self.state = .failed(Self.message(for: error))
                self.analysisTask = nil
            }
        }
    }

    func cancel() {
        analyzeTaskCancel()
        state = .idle
    }

    func clear() {
        cancel()
    }

    private func analyzeTaskCancel() {
        requestID = UUID()
        analysisTask?.cancel()
        analysisTask = nil
    }

    private nonisolated static func performAnalysis(
        recordingURL: URL,
        targetSentence: String,
        targetDuration: Double,
        playbackRate: Float,
        transcriber: RecordingTranscribing,
        timingExtractor: RecordingTimingExtracting,
        timeoutNanoseconds: UInt64
    ) async throws -> SpeakingFeedbackResult {
        try await withThrowingTaskGroup(of: SpeakingFeedbackResult.self) { group in
            group.addTask {
                async let transcription = transcriber.transcribe(url: recordingURL)
                async let timing = makeTimingSummary(
                    extractor: timingExtractor,
                    url: recordingURL,
                    targetDuration: targetDuration,
                    playbackRate: playbackRate
                )
                let (transcriptionResult, timingResult) = try await (transcription, timing)
                return SpeakingFeedbackPolicy.analyze(
                    targetSentence: targetSentence,
                    recognizedText: transcriptionResult.text,
                    timing: timingResult,
                    recognitionConfidence: transcriptionResult.averageConfidence
                )
            }
            if timeoutNanoseconds > 0 {
                group.addTask {
                    try await Task.sleep(nanoseconds: timeoutNanoseconds)
                    throw RecordingFeedbackError.timeout
                }
            }

            guard let result = try await group.next() else {
                throw RecordingFeedbackError.timeout
            }
            group.cancelAll()
            return result
        }
    }

    private nonisolated static func makeTimingSummary(
        extractor: RecordingTimingExtracting,
        url: URL,
        targetDuration: Double,
        playbackRate: Float
    ) async throws -> SpeechTimingSummary {
        do {
            let frames = try await extractor.rmsFrames(from: url)
            return SpeechTimingAnalyzer.analyze(
                rmsFrames: frames,
                targetDuration: targetDuration,
                playbackRate: playbackRate
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 时间分析失败时让内容反馈保持“识别不清”，不要把能量分析异常当成用户错误。
            return .unavailable
        }
    }

    private nonisolated static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        return "检查失败：\(error.localizedDescription)"
    }
}
