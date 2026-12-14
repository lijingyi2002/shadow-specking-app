import AVFoundation
import Foundation
import SwiftUI

/// 跟读录音：录当前句到 App 沙盒，支持回放；与视频播放器解耦。
@MainActor
final class RecorderController: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0
    @Published var lastRecordingURL: URL?
    @Published var isPlayingRecording = false
    @Published var errorMessage: String?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var startedAt: Date?
    private var maxDuration: TimeInterval = 12
    private var autoStopTask: DispatchWorkItem?

    /// 请求麦克风权限并开始录音。返回是否成功开始。
    @discardableResult
    func start(mediaID: String, lineIndex: Int, maxDuration: TimeInterval) async -> Bool {
        guard !isRecording else { return false }
        stopPlayback()
        errorMessage = nil

        let granted = await requestMicrophonePermission()
        guard granted else {
            errorMessage = "需要麦克风权限：设置 → 隐私与安全性 → 麦克风"
            return false
        }

        do {
            try activateRecordingSession()
            let url = try makeRecordingURL(mediaID: mediaID, lineIndex: lineIndex)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.delegate = self
            guard rec.prepareToRecord(), rec.record() else {
                errorMessage = "录音启动失败"
                return false
            }
            recorder = rec
            startedAt = Date()
            elapsed = 0
            isRecording = true
            lastRecordingURL = url
            self.maxDuration = min(max(maxDuration, 3), 20)
            startTimer()
            return true
        } catch {
            errorMessage = "录音失败：\(error.localizedDescription)"
            return false
        }
    }

    func stop() {
        guard isRecording else { return }
        finishRecording()
    }

    func togglePlayback() {
        if isPlayingRecording {
            stopPlayback()
            return
        }
        guard let url = lastRecordingURL else { return }
        do {
            try activatePlaybackSession()
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            p.play()
            player = p
            isPlayingRecording = true
            errorMessage = nil
        } catch {
            errorMessage = "回放失败：\(error.localizedDescription)"
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        isPlayingRecording = false
    }

    func cleanup() {
        if isRecording { finishRecording() }
        stopPlayback()
    }

    private func finishRecording() {
        autoStopTask?.cancel()
        autoStopTask = nil
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        startedAt = nil
        activatePlaybackSession()
    }

    private func startTimer() {
        timer?.invalidate()
        autoStopTask?.cancel()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let task = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.finishRecording()
            }
        }
        autoStopTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + maxDuration, execute: task)
    }

    private func tick() {
        guard isRecording, let startedAt else { return }
        elapsed = Date().timeIntervalSince(startedAt)
    }

    private func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private func activateRecordingSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
    }

    private func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    private func makeRecordingURL(mediaID: String, lineIndex: Int) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = mediaID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let prefix = String(safe.prefix(60))
        let stamp = Int(Date().timeIntervalSince1970)
        return dir.appendingPathComponent("\(prefix)-L\(lineIndex)-\(stamp).m4a")
    }
}

extension RecorderController: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.isRecording else { return }
            self.finishRecording()
        }
    }
}

extension RecorderController: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.isPlayingRecording = false
            self?.player = nil
        }
    }
}

/// 播放页共用的录音条：暂停视频后录当前句，录完可回放。
struct RecordingBar: View {
    @ObservedObject var recorder: RecorderController
    let onStart: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    onStart()
                }
            } label: {
                Label(recorder.isRecording ? "停止" : "录音", systemImage: recorder.isRecording ? "stop.circle.fill" : "mic.fill")
                    .foregroundStyle(recorder.isRecording ? Color.red : Color.white)
            }
            if recorder.isRecording {
                Text(String(format: "%.1fs", recorder.elapsed))
                    .font(.caption.monospacedDigit())
            }
            if recorder.lastRecordingURL != nil, !recorder.isRecording {
                Button {
                    recorder.togglePlayback()
                } label: {
                    Label(recorder.isPlayingRecording ? "停止回放" : "回放录音", systemImage: recorder.isPlayingRecording ? "stop.circle" : "play.circle")
                }
            }
            if let error = recorder.errorMessage {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.68), in: Capsule())
        .foregroundStyle(.white)
    }
}
