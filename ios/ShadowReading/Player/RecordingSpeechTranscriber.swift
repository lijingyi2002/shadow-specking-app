import AVFoundation
import Foundation
import Speech

enum RecordingSpeechTranscriptionError: LocalizedError, Sendable {
    case unsupportedOS
    case speechUnavailable
    case languageUnavailable
    case assetInstallFailed(String)
    case audioUnavailable(String)
    case recognitionFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "录音检查需要 iPadOS 26 或更高版本"
        case .speechUnavailable:
            return "当前设备暂不支持 Apple 本地语音识别"
        case .languageUnavailable:
            return "当前系统没有英语语音识别资源"
        case .assetInstallFailed(let message):
            return "英语语音资源准备失败：\(message)"
        case .audioUnavailable(let message):
            return "无法读取这段录音：\(message)"
        case .recognitionFailed(let message):
            return "本地语音识别失败：\(message)"
        case .cancelled:
            return "已取消录音检查"
        }
    }
}

struct RecordingSpeechTranscriber: RecordingTranscribing {
    static var isSupported: Bool {
        if #available(iOS 26.0, *) {
            return SpeechTranscriber.isAvailable
        }
        return false
    }

    var isSupported: Bool { Self.isSupported }

    func transcribe(url: URL) async throws -> RecordingTranscription {
        guard #available(iOS 26.0, *) else {
            throw RecordingSpeechTranscriptionError.unsupportedOS
        }
        return try await transcribeModern(url: url)
    }

    @available(iOS 26.0, *)
    private func transcribeModern(url: URL) async throws -> RecordingTranscription {
        guard SpeechTranscriber.isAvailable else {
            throw RecordingSpeechTranscriptionError.speechUnavailable
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw RecordingSpeechTranscriptionError.languageUnavailable
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]
        )
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw RecordingSpeechTranscriptionError.assetInstallFailed(error.localizedDescription)
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try await MainActor.run {
                try AVAudioFile(
                    forReading: url,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
            }
        } catch {
            throw RecordingSpeechTranscriptionError.audioUnavailable(error.localizedDescription)
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let consumer = Task<(text: String, confidence: Double?), Error> {
            var pieces: [String] = []
            var weightedConfidence = 0.0
            var confidenceWeight = 0.0
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let text = String(result.text.characters)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { pieces.append(text) }
                for run in result.text.runs {
                    let segment = String(result.text[run.range].characters)
                    guard let confidence = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] else {
                        continue
                    }
                    let weight = max(1.0, Double(segment.filter(\.isLetter).count))
                    weightedConfidence += Double(confidence) * weight
                    confidenceWeight += weight
                }
            }
            return (
                pieces.joined(separator: " "),
                confidenceWeight > 0 ? weightedConfidence / confidenceWeight : nil
            )
        }
        let analyze = Task {
            _ = try await analyzer.analyzeSequence(from: audioFile)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        do {
            return try await withTaskCancellationHandler {
                try await analyze.value
                try Task.checkCancellation()
                let transcription = try await consumer.value
                return RecordingTranscription(
                    text: transcription.text,
                    averageConfidence: transcription.confidence
                )
            } onCancel: {
                analyze.cancel()
                consumer.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch is CancellationError {
            analyze.cancel()
            consumer.cancel()
            await analyzer.cancelAndFinishNow()
            throw RecordingSpeechTranscriptionError.cancelled
        } catch let error as RecordingSpeechTranscriptionError {
            analyze.cancel()
            consumer.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        } catch {
            analyze.cancel()
            consumer.cancel()
            await analyzer.cancelAndFinishNow()
            if Task.isCancelled {
                throw RecordingSpeechTranscriptionError.cancelled
            }
            throw RecordingSpeechTranscriptionError.recognitionFailed(error.localizedDescription)
        }
    }
}

@MainActor
extension RecordingFeedbackController {
    convenience init() {
        self.init(
            transcriber: RecordingSpeechTranscriber(),
            timingExtractor: RecordingAudioTimingExtractor()
        )
    }
}
