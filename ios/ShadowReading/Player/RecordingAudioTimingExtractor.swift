import AVFoundation
import CoreMedia
import Foundation

enum RecordingAudioTimingError: LocalizedError, Sendable {
    case cannotOpen(String)
    case unsupportedFormat
    case noAudio

    var errorDescription: String? {
        switch self {
        case .cannotOpen(let message):
            return "无法读取录音：\(message)"
        case .unsupportedFormat:
            return "录音音频格式暂不支持分析"
        case .noAudio:
            return "录音里没有可分析的声音"
        }
    }
}

/// 将录音解码为固定采样率的 PCM，再计算 20ms RMS 帧。
/// 使用 AVAssetReader 而不是直接跨线程读取 AAC AVAudioFile，避免 AVFAudio 的客户端格式问题。
struct RecordingAudioTimingExtractor: RecordingTimingExtracting {
    static let frameDuration: TimeInterval = 0.02
    private static let outputSampleRate: Double = 44_100
    private static let windowFrames = max(1, Int(outputSampleRate * frameDuration))

    func rmsFrames(from url: URL) async throws -> [Float] {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw RecordingAudioTimingError.cannotOpen(error.localizedDescription)
        }
        guard let track = tracks.first else {
            throw RecordingAudioTimingError.noAudio
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw RecordingAudioTimingError.cannotOpen(error.localizedDescription)
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.outputSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else {
            throw RecordingAudioTimingError.unsupportedFormat
        }
        reader.add(output)
        let started = reader.startReading()
        // Materialize the reader's initial state on current SDKs; without this,
        // the first sample-buffer request can intermittently fail.
        _ = reader.status
        _ = reader.error
        guard started else {
            throw RecordingAudioTimingError.cannotOpen(reader.error?.localizedDescription ?? "无法开始读取")
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        return try Self.readRMSFrames(reader: reader, output: output)
    }

    private static func readRMSFrames(
        reader: AVAssetReader,
        output: AVAssetReaderTrackOutput
    ) throws -> [Float] {
        var rmsValues: [Float] = []
        var squareSum = 0.0
        var windowSampleCount = 0

        while let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &length,
                dataPointerOut: &dataPointer
            )
            guard status == kCMBlockBufferNoErr, let dataPointer else {
                throw RecordingAudioTimingError.cannotOpen("音频数据块不可读取")
            }
            let sampleCount = length / MemoryLayout<Float>.size
            guard sampleCount > 0 else { continue }

            dataPointer.withMemoryRebound(to: Float.self, capacity: sampleCount) { samples in
                for index in 0..<sampleCount {
                    let sample = samples[index]
                    squareSum += Double(sample * sample)
                    windowSampleCount += 1
                    if windowSampleCount == windowFrames {
                        rmsValues.append(Float(sqrt(squareSum / Double(windowSampleCount))))
                        squareSum = 0
                        windowSampleCount = 0
                    }
                }
            }
        }

        if reader.status == .failed {
            throw RecordingAudioTimingError.cannotOpen(
                reader.error?.localizedDescription ?? "读取录音音频失败"
            )
        }
        if reader.status == .cancelled || Task.isCancelled {
            throw CancellationError()
        }
        if windowSampleCount > 0 {
            rmsValues.append(Float(sqrt(squareSum / Double(windowSampleCount))))
        }
        guard !rmsValues.isEmpty else {
            throw RecordingAudioTimingError.noAudio
        }
        return rmsValues
    }
}
