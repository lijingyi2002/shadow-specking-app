import AVFoundation
import Combine
import Foundation
import SwiftUI

struct RecordingItem: Identifiable, Hashable {
    let url: URL
    let mediaID: String
    let lineIndex: Int
    let date: Date
    let size: Int64

    var id: URL { url }

    var title: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let line = lineIndex >= 0 ? "第 \(lineIndex + 1) 句" : "片段"
        return "\(line) · \(formatter.string(from: date))"
    }
}

/// 新录音自动回放成功启动后发送的一次性反馈请求。
struct AutomaticRecordingFeedbackRequest: Equatable, Sendable {
    let recordingURL: URL
    let lineIndex: Int
}

/// 跟读录音：录当前句到 App 沙盒，支持回放；与视频播放器解耦。
@MainActor
final class RecorderController: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0
    @Published var lastRecordingURL: URL?
    @Published var isPlayingRecording = false
    @Published var errorMessage: String?
    @Published var recordings: [RecordingItem] = []
    /// 每条事件只对应一次新录音的首次自动回放，避免 SwiftUI 合并多个 @Published 状态时漏掉触发。
    let automaticRecordingFeedback = PassthroughSubject<AutomaticRecordingFeedbackRequest, Never>()

    private var activeMediaID: String?
    private var currentRecordingLine = -1
    private var currentRecordingMedia = ""
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var startedAt: Date?
    private var maxDuration: TimeInterval = 120
    private var autoStopTask: DispatchWorkItem?
    private var speechDetected = false
    private var silenceSeconds: TimeInterval = 0
    private var autoPlayAfterFinish = false
    private let silenceThresholdDB: Float = -38
    private let silenceAutoStopSeconds: TimeInterval = 1.5

    override init() {
        super.init()
        refreshRecordings()
    }

    /// 切到某个视频：录音列表只显示这个视频的录音。
    func bind(mediaID: String) {
        let safe = Self.safeMediaID(mediaID)
        guard activeMediaID != safe else { return }
        autoPlayAfterFinish = false
        if isRecording { finishRecording() }
        stopPlayback()
        activeMediaID = safe
        lastRecordingURL = nil
        refreshRecordings()
    }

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
            let safe = Self.safeMediaID(mediaID)
            activeMediaID = safe
            currentRecordingLine = lineIndex
            currentRecordingMedia = safe
            try activateRecordingSession()
            let dir = try mediaDirectory(for: safe)
            let url = dir.appendingPathComponent("line-\(lineIndex).m4a")
            // 只覆盖“同视频、同一句”的旧录音；其他句子分别存 line-<index>.m4a。
            if FileManager.default.fileExists(atPath: url.path) {
                Diagnostics.log("record overwrite line=\(lineIndex) media=\(safe)")
                try? FileManager.default.removeItem(at: url)
            }
            // 兼容旧版扁平命名 <media>-L<line>.m4a：只清理同一句，不碰其他句。
            if let root = recordingsDirectory,
               let legacy = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                for file in legacy where file.pathExtension.lowercased() == "m4a" {
                    let parsed = Self.parseMediaAndLine(file)
                    if parsed.mediaID == safe, parsed.line == lineIndex {
                        Diagnostics.log("record overwrite legacy line=\(lineIndex) media=\(safe)")
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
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
            rec.isMeteringEnabled = true
            recorder = rec
            startedAt = Date()
            elapsed = 0
            speechDetected = false
            silenceSeconds = 0
            isRecording = true
            lastRecordingURL = url
            autoPlayAfterFinish = true
            self.maxDuration = min(max(maxDuration, 5), 120)
            Diagnostics.log("record start line=\(lineIndex) media=\(safe)")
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
        play(url: url)
    }

    func play(url: URL, automaticFeedback: Bool = false) {
        if isPlayingRecording { stopPlayback() }
        let line = Self.parseLineIndex(from: url) ?? Self.parseMediaAndLine(url).line
        Diagnostics.log("record play line=\(line) file=\(url.lastPathComponent)")
        do {
            try activatePlaybackSession()
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            p.play()
            player = p
            isPlayingRecording = true
            lastRecordingURL = url
            errorMessage = nil
            if automaticFeedback {
                let request = AutomaticRecordingFeedbackRequest(recordingURL: url, lineIndex: line)
                Diagnostics.log("record feedback request line=\(line) file=\(url.lastPathComponent)")
                automaticRecordingFeedback.send(request)
            }
        } catch {
            errorMessage = "回放失败：\(error.localizedDescription)"
        }
    }

    func delete(_ item: RecordingItem) {
        if lastRecordingURL == item.url { stopPlayback() }
        try? FileManager.default.removeItem(at: item.url)
        refreshRecordings()
    }

    /// 只加载当前视频绑定的录音；切到别的视频不会看到上一集的录音。
    /// 新存储：Recordings/<视频ID>/line-<句号>.m4a；旧版扁平文件会自动迁移。
    func refreshRecordings() {
        guard let root = recordingsDirectory, let activeMediaID else {
            recordings = []
            return
        }
        let dir = root.appendingPathComponent(activeMediaID, isDirectory: true)
        migrateLegacyRecordings(for: activeMediaID, into: dir)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        )) ?? []
        recordings = files
            .filter { $0.pathExtension.lowercased() == "m4a" }
            .compactMap { url -> RecordingItem? in
                guard let line = Self.parseLineIndex(from: url) else { return nil }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return RecordingItem(
                    url: url,
                    mediaID: activeMediaID,
                    lineIndex: line,
                    date: values?.contentModificationDate ?? .distantPast,
                    size: Int64(values?.fileSize ?? 0)
                )
            }
            .sorted { $0.lineIndex < $1.lineIndex }
    }

    /// 旧版文件在 Recordings 根目录：<视频ID>-L<句号>.m4a，迁移到按视频隔离的目录。
    private func migrateLegacyRecordings(for safe: String, into dir: URL) {
        guard let root = recordingsDirectory else { return }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        for file in files where file.pathExtension.lowercased() == "m4a" {
            let parsed = Self.parseMediaAndLine(file)
            guard parsed.mediaID == safe, parsed.line >= 0 else { continue }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let target = dir.appendingPathComponent("line-\(parsed.line).m4a")
                let targetDate = (try? target.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let sourceDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if FileManager.default.fileExists(atPath: target.path) {
                    if sourceDate > targetDate {
                        try? FileManager.default.removeItem(at: target)
                        try FileManager.default.moveItem(at: file, to: target)
                    } else {
                        try? FileManager.default.removeItem(at: file)
                    }
                } else {
                    try FileManager.default.moveItem(at: file, to: target)
                }
                Diagnostics.log("record migrate line=\(parsed.line) media=\(safe)")
            } catch {
                Diagnostics.log("record migrate failed line=\(parsed.line): \(error.localizedDescription)")
            }
        }
    }

    nonisolated static func safeMediaID(_ mediaID: String) -> String {
        let safe = mediaID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return String(safe.prefix(60))
    }

    nonisolated static func parseMediaAndLine(_ url: URL) -> (mediaID: String, line: Int) {
        let name = url.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: "-L")
        guard parts.count >= 2 else { return (name, -1) }
        let media = parts.dropLast().joined(separator: "-L")
        let rest = parts.last ?? ""
        let line = Int(rest.components(separatedBy: "-").first ?? "") ?? -1
        return (media, line)
    }

    /// 新命名：line-<句号>.m4a。
    nonisolated static func parseLineIndex(from url: URL) -> Int? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("line-") else { return nil }
        return Int(name.dropFirst("line-".count))
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        isPlayingRecording = false
    }

    func cleanup() {
        autoPlayAfterFinish = false
        if isRecording { finishRecording() }
        stopPlayback()
    }

    private func finishRecording() {
        if isRecording {
            Diagnostics.log("record finish line=\(currentRecordingLine) media=\(currentRecordingMedia)")
        }
        autoStopTask?.cancel()
        autoStopTask = nil
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        let shouldAutoPlay = autoPlayAfterFinish
        autoPlayAfterFinish = false
        startedAt = nil
        speechDetected = false
        silenceSeconds = 0
        activatePlaybackSession()
        refreshRecordings()
        if shouldAutoPlay, let url = lastRecordingURL {
            Diagnostics.log("record autoplay line=\(currentRecordingLine) file=\(url.lastPathComponent)")
            play(url: url, automaticFeedback: true)
        }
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

        // 检测到说话后，停顿 1.5 秒自动停止；没开口前不会自动停。
        recorder?.updateMeters()
        let power = recorder?.averagePower(forChannel: 0) ?? -160
        if power > silenceThresholdDB {
            speechDetected = true
            silenceSeconds = 0
        } else if speechDetected {
            silenceSeconds += 0.1
            if silenceSeconds >= silenceAutoStopSeconds {
                finishRecording()
            }
        }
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

    private var recordingsDirectory: URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return docs?.appendingPathComponent("Recordings", isDirectory: true)
    }

    private func mediaDirectory(for safe: String) throws -> URL {
        guard let root = recordingsDirectory else { throw NSError(domain: "Recorder", code: 1) }
        let dir = root.appendingPathComponent(safe, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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
    var targetLine: Int? = nil
    var currentRecordingURL: URL? = nil
    var isCheckingFeedback: Bool = false
    var onCancelFeedback: (() -> Void)? = nil
    let onStart: () -> Void

    init(
        recorder: RecorderController,
        targetLine: Int? = nil,
        currentRecordingURL: URL? = nil,
        isCheckingFeedback: Bool = false,
        onCancelFeedback: (() -> Void)? = nil,
        onStart: @escaping () -> Void
    ) {
        self.recorder = recorder
        self.targetLine = targetLine
        self.currentRecordingURL = currentRecordingURL
        self.isCheckingFeedback = isCheckingFeedback
        self.onCancelFeedback = onCancelFeedback
        self.onStart = onStart
    }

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
                Text(targetLine.map { "第 \($0 + 1) 句 · \(String(format: "%.1fs", recorder.elapsed))" } ?? String(format: "%.1fs", recorder.elapsed))
                    .font(.caption.monospacedDigit())
            }
            if let url = currentRecordingURL ?? recorder.lastRecordingURL, !recorder.isRecording {
                let isPlayingThis = recorder.isPlayingRecording && recorder.lastRecordingURL == url
                Button {
                    if isPlayingThis {
                        recorder.stopPlayback()
                    } else {
                        recorder.play(url: url)
                    }
                } label: {
                    Label(
                        isPlayingThis ? "停止回放" : (currentRecordingURL != nil ? "回放本句" : "回放上次"),
                        systemImage: isPlayingThis ? "stop.circle" : "play.circle"
                    )
                }
            }
            if isCheckingFeedback, !recorder.isRecording {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text("识别中…")
                    Button("取消") {
                        onCancelFeedback?()
                    }
                    .buttonStyle(.plain)
                    .underline()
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
        .background(.black.opacity(0.72), in: Capsule())
        .foregroundStyle(.white)
        .help("点按录音/停止；也可按住 Q 录音、松开停止；说话后停顿 1.5 秒自动停止；新录音首次回放时自动检查跟读")
    }
}
