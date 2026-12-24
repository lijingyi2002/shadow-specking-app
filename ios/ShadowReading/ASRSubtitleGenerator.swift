import AVFoundation
import Foundation
import Speech

enum ASRSubtitlePhase: Equatable {
    case preparingAssets
    case downloadingVideo
    case transcribing
    case saving
}

struct ASRSubtitleProgress: Equatable {
    let phase: ASRSubtitlePhase
    let fraction: Double?
    let message: String
}

struct ASRSubtitleGenerationResult {
    let lines: [SubtitleLine]
    let srt: String
    let sourceSaved: Bool
    let sourcePath: String?
}

enum ASRSubtitleGenerationError: LocalizedError {
    case unsupportedOS
    case speechUnavailable
    case languageUnavailable
    case assetInstallFailed(String)
    case invalidFileSize
    case downloadFailed(String)
    case audioUnavailable(String)
    case recognitionFailed(String)
    case noSpeechDetected
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "自动生成字幕需要 iPadOS 26 或更高版本"
        case .speechUnavailable:
            return "当前设备暂不支持 Apple 语音识别"
        case .languageUnavailable:
            return "当前系统没有英语语音识别资源"
        case .assetInstallFailed(let message):
            return "英语语音资源准备失败：\(message)"
        case .invalidFileSize:
            return "无法读取视频大小"
        case .downloadFailed(let message):
            return "从 NAS 读取视频失败：\(message)"
        case .audioUnavailable(let message):
            return "读取视频音频失败：\(message)"
        case .recognitionFailed(let message):
            return "语音识别失败：\(message)"
        case .noSpeechDetected:
            return "没有识别到可用的英语对白"
        case .cancelled:
            return "已取消生成字幕"
        }
    }
}

enum ASRSubtitleGenerator {
    static let downloadChunkSize: Int64 = 8 * 1024 * 1024

    static var isSupported: Bool {
        if #available(iOS 26.0, *) {
            return SpeechTranscriber.isAvailable
        }
        return false
    }

    static func generate(
        client: SMBClient,
        videoPath: String,
        videoSize: Int64,
        progress: @escaping @Sendable (ASRSubtitleProgress) async -> Void
    ) async throws -> ASRSubtitleGenerationResult {
        guard #available(iOS 26.0, *) else {
            throw ASRSubtitleGenerationError.unsupportedOS
        }
        return try await generateModern(
            client: client,
            videoPath: videoPath,
            videoSize: videoSize,
            progress: progress
        )
    }

    @available(iOS 26.0, *)
    private static func generateModern(
        client: SMBClient,
        videoPath: String,
        videoSize: Int64,
        progress: @escaping @Sendable (ASRSubtitleProgress) async -> Void
    ) async throws -> ASRSubtitleGenerationResult {
        guard SpeechTranscriber.isAvailable else {
            throw ASRSubtitleGenerationError.speechUnavailable
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw ASRSubtitleGenerationError.languageUnavailable
        }

        await progress(ASRSubtitleProgress(
            phase: .preparingAssets,
            fraction: nil,
            message: "准备英语语音资源…"
        ))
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
            throw ASRSubtitleGenerationError.assetInstallFailed(error.localizedDescription)
        }

        let total: Int64
        do {
            total = videoSize > 0 ? videoSize : try await client.size(path: videoPath)
        } catch {
            throw ASRSubtitleGenerationError.downloadFailed(error.localizedDescription)
        }
        guard total > 0 else { throw ASRSubtitleGenerationError.invalidFileSize }

        let ext = (videoPath as NSString).pathExtension.lowercased()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("asr-\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")
        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil) else {
            throw ASRSubtitleGenerationError.downloadFailed("无法创建临时文件")
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var writeHandle: FileHandle?
        do {
            writeHandle = try FileHandle(forWritingTo: tempURL)
            var offset: Int64 = 0
            while offset < total {
                try Task.checkCancellation()
                let end = min(offset + downloadChunkSize - 1, total - 1)
                let part = try await client.read(path: videoPath, range: offset..<(end + 1))
                if part.isEmpty { break }
                try writeHandle?.write(contentsOf: part)
                offset += Int64(part.count)
                let fraction = total > 0 ? Double(offset) / Double(total) : nil
                let percent = Int((fraction ?? 0) * 100)
                await progress(ASRSubtitleProgress(
                    phase: .downloadingVideo,
                    fraction: fraction,
                    message: "读取视频 \(percent)%"
                ))
            }
            try writeHandle?.close()
            writeHandle = nil
            guard offset == total else {
                throw ASRSubtitleGenerationError.downloadFailed("视频读取不完整（\(offset)/\(total)）")
            }
        } catch is CancellationError {
            try? writeHandle?.close()
            throw ASRSubtitleGenerationError.cancelled
        } catch let error as ASRSubtitleGenerationError {
            try? writeHandle?.close()
            throw error
        } catch {
            try? writeHandle?.close()
            throw ASRSubtitleGenerationError.downloadFailed(error.localizedDescription)
        }

        await progress(ASRSubtitleProgress(
            phase: .transcribing,
            fraction: nil,
            message: "识别英文字幕…"
        ))
        let segments = try await transcribe(audioURL: tempURL, transcriber: transcriber)
        let built = ASRSubtitleBuilder.build(from: segments)
        guard !built.lines.isEmpty else {
            throw ASRSubtitleGenerationError.noSpeechDetected
        }
        // App 加载 ASR 结果时会走与其他字幕相同的最终合并；这里先合并再写 SRT，
        // 保证源目录 `.asr.srt` 与 App 当前台本的行数与文本一致。
        let finalLines = SubtitleSegmenter.merge(built.lines)
        let srt = ASRSubtitleBuilder.srt(from: finalLines)

        await progress(ASRSubtitleProgress(
            phase: .saving,
            fraction: nil,
            message: "保存字幕…"
        ))
        var sourceSaved = false
        var sourcePath: String?
        var sourceIsSafeToWrite = false
        do {
            let existing = try await client.findSubtitle(for: videoPath)
            sourceIsSafeToWrite = existing == nil
        } catch {
            Diagnostics.log("asr source check failed path=\(videoPath) error=\(error.localizedDescription)")
        }
        if sourceIsSafeToWrite {
            let candidate = ASRSubtitleBuilder.sidecarPath(for: videoPath)
            do {
                try await client.write(path: candidate, data: Data(srt.utf8))
                sourceSaved = true
                sourcePath = candidate
                Diagnostics.log("asr source saved path=\(candidate)")
            } catch {
                Diagnostics.log("asr source save failed path=\(candidate) error=\(error.localizedDescription)")
            }
        }

        return ASRSubtitleGenerationResult(
            lines: finalLines,
            srt: srt,
            sourceSaved: sourceSaved,
            sourcePath: sourcePath
        )
    }

    @available(iOS 26.0, *)
    private static func transcribe(
        audioURL: URL,
        transcriber: SpeechTranscriber
    ) async throws -> [ASRSegment] {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: audioURL)
        } catch {
            throw ASRSubtitleGenerationError.audioUnavailable(error.localizedDescription)
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let consumer = Task<[ASRSegment], Error> {
            var rows: [ASRSegment] = []
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = CMTimeGetSeconds(result.range.start)
                let duration = CMTimeGetSeconds(result.range.duration)
                let end = start + duration
                guard start.isFinite, duration.isFinite, duration > 0 else { continue }
                rows.append(ASRSegment(start: max(0, start), end: max(0, end), text: text))
            }
            return rows
        }
        let analyze = Task {
            _ = try await analyzer.analyzeSequence(from: audioFile)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        do {
            return try await withTaskCancellationHandler {
                try await analyze.value
                try Task.checkCancellation()
                return try await consumer.value
            } onCancel: {
                analyze.cancel()
                consumer.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch is CancellationError {
            analyze.cancel()
            consumer.cancel()
            await analyzer.cancelAndFinishNow()
            throw ASRSubtitleGenerationError.cancelled
        } catch let error as ASRSubtitleGenerationError {
            analyze.cancel()
            consumer.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        } catch {
            analyze.cancel()
            consumer.cancel()
            await analyzer.cancelAndFinishNow()
            if Task.isCancelled {
                throw ASRSubtitleGenerationError.cancelled
            }
            throw ASRSubtitleGenerationError.recognitionFailed(error.localizedDescription)
        }
    }
}
