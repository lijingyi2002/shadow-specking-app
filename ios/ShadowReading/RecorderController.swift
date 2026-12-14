import AVFoundation
import Foundation
import SwiftUI

struct RecordingItem: Identifiable, Hashable {
    let url: URL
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

/// 跟读录音：录当前句到 App 沙盒，支持回放；与视频播放器解耦。
@MainActor
final class RecorderController: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var elapsed: TimeInterval = 0
    @Published var lastRecordingURL: URL?
    @Published var isPlayingRecording = false
    @Published var errorMessage: String?
    @Published var recordings: [RecordingItem] = []

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var startedAt: Date?
    private var maxDuration: TimeInterval = 120
    private var autoStopTask: DispatchWorkItem?
    private var speechDetected = false
    private var silenceSeconds: TimeInterval = 0
    private let silenceThresholdDB: Float = -38
    private let silenceAutoStopSeconds: TimeInterval = 1.5

    override init() {
        super.init()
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
            rec.isMeteringEnabled = true
            recorder = rec
            startedAt = Date()
            elapsed = 0
            speechDetected = false
            silenceSeconds = 0
            isRecording = true
            lastRecordingURL = url
            self.maxDuration = min(max(maxDuration, 5), 120)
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

    func play(url: URL) {
        if isPlayingRecording { stopPlayback() }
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
        } catch {
            errorMessage = "回放失败：\(error.localizedDescription)"
        }
    }

    func delete(_ item: RecordingItem) {
        if lastRecordingURL == item.url { stopPlayback() }
        try? FileManager.default.removeItem(at: item.url)
        refreshRecordings()
    }

    func refreshRecordings() {
        guard let dir = recordingsDirectory else { return }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: .skipsHiddenFiles
        )) ?? []
        recordings = files
            .filter { $0.pathExtension.lowercased() == "m4a" }
            .map { url in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let name = url.deletingPathExtension().lastPathComponent
                let line = name.components(separatedBy: "-L").last.flatMap { Int($0.components(separatedBy: "-").first ?? "") } ?? -1
                return RecordingItem(
                    url: url,
                    lineIndex: line,
                    date: values?.contentModificationDate ?? .distantPast,
                    size: Int64(values?.fileSize ?? 0)
                )
            }
            .sorted { $0.date > $1.date }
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
        speechDetected = false
        silenceSeconds = 0
        activatePlaybackSession()
        refreshRecordings()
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

    private func makeRecordingURL(mediaID: String, lineIndex: Int) throws -> URL {
        guard let dir = recordingsDirectory else { throw NSError(domain: "Recorder", code: 1) }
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
    @State private var showRecordings = false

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
            if !recorder.recordings.isEmpty {
                Button {
                    showRecordings = true
                } label: {
                    Label("录音列表 \(recorder.recordings.count)", systemImage: "list.bullet")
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
        .help("点按录音/停止；也可按住 Q 录音、松开停止；说话后停顿 1.5 秒自动停止")
        .sheet(isPresented: $showRecordings) {
            RecordingListView(recorder: recorder)
        }
    }
}

struct RecordingListView: View {
    @ObservedObject var recorder: RecorderController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(recorder.recordings) { item in
                    HStack(spacing: 12) {
                        Button {
                            recorder.play(url: item.url)
                        } label: {
                            Image(systemName: recorder.isPlayingRecording && recorder.lastRecordingURL == item.url ? "stop.circle.fill" : "play.circle.fill")
                                .font(.title2)
                        }
                        .buttonStyle(.plain)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.subheadline)
                            Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            recorder.delete(item)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { recorder.delete(recorder.recordings[index]) }
                }
            }
            .navigationTitle("录音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay {
                if recorder.recordings.isEmpty {
                    ContentUnavailableView("还没有录音", systemImage: "mic.slash", description: Text("在播放页点「录音」开始跟读。"))
                }
            }
            .task { recorder.refreshRecordings() }
        }
    }
}
