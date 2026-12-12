import SwiftUI
import MobileVLCKit

@MainActor
final class VLCPlayerViewModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let item: PlaybackItem
    let player = VLCMediaPlayer()
    private let client: SMBClient?

    @Published var lines: [SubtitleLine] = []
    @Published var vocabulary: [VocabEntry] = []
    @Published var currentIndex = -1
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var rate: Float = 1.0
    @Published var resumedFrom: Double?
    @Published var error: String?
    @Published var extractionStatus: String?
    @Published var showEnglish = true
    @Published var showChinese = true
    @Published var subtitlesHidden = false
    @Published var awaitingReplay = false
    @Published var mode: PlaybackMode = .autoPause

    private let history = PlaybackHistoryStore.shared
    private var lastSave: Double = 0
    private var restored = false
    private var extracting = false

    init(item: PlaybackItem, client: SMBClient?) {
        self.item = item
        self.client = client
        super.init()
        let saved = UserDefaults.standard.double(forKey: "playback.rate")
        rate = saved > 0 ? Float(saved) : 1.0
        let media = VLCMedia(url: item.streamURL)
        media.addOption(":network-caching=1500")
        player.media = media
        player.delegate = self
        if let record = history.record(for: item.videoPath), record.position > 5 {
            resumedFrom = record.position
        }
        player.play()
        player.rate = rate
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.restorePositionIfNeeded()
        }
        if let cached = loadCachedSubtitleLines() {
            applyExtractedLines(cached)
        } else {
            Task { await extractEmbeddedSubtitles() }
        }
    }

    var currentLine: SubtitleLine? {
        guard currentIndex >= 0, currentIndex < lines.count else { return nil }
        return lines[currentIndex]
    }

    func stop() {
        saveHistory(force: true)
        player.stop()
        player.drawable = nil
    }

    func togglePlay() {
        if player.isPlaying {
            player.pause()
        } else {
            if awaitingReplay { replayCurrent() } else {
                player.play()
                player.rate = rate
            }
        }
    }

    func seek(to seconds: Double) {
        player.time = VLCTime(int: Int32(max(0, seconds) * 1000))
    }

    func replayCurrent() {
        guard let line = currentLine ?? lines.first else { return }
        awaitingReplay = false
        seek(to: line.start)
        player.play()
        player.rate = rate
    }

    func jump(by offset: Int) {
        guard !lines.isEmpty else { return }
        let base = currentIndex < 0 ? 0 : currentIndex
        let target = min(max(base + offset, 0), lines.count - 1)
        awaitingReplay = false
        seek(to: lines[target].start)
        player.play()
        player.rate = rate
    }

    func setRate(_ value: Float) {
        rate = value
        UserDefaults.standard.set(Double(value), forKey: "playback.rate")
        player.rate = value
    }

    func toggleMode() {
        mode = mode == .autoPause ? .continuous : .autoPause
        awaitingReplay = false
    }

    func toggleSubtitles() {
        if !lines.isEmpty {
            subtitlesHidden.toggle()
            return
        }
        if player.currentVideoSubTitleIndex >= 0 {
            player.currentVideoSubTitleIndex = -1
        } else {
            let indexes = (player.videoSubTitlesIndexes as? [NSNumber])?.map { $0.int32Value } ?? []
            player.currentVideoSubTitleIndex = indexes.first(where: { $0 >= 0 }) ?? 0
        }
    }

    func restart() {
        resumedFrom = nil
        seek(to: 0)
        player.play()
        player.rate = rate
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let milliseconds = player.time.value?.doubleValue ?? 0
        let newTime = milliseconds / 1000
        currentTime = newTime
        if let length = player.media?.length.value?.doubleValue, length > 0 {
            duration = length / 1000
        }
        updateCurrentLine(at: newTime)
        saveHistory()
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        isPlaying = player.isPlaying
        if player.state == .error {
            error = "VLC 播放失败（MKV/编码可能不受支持）"
        }
        if !restored, player.state == .playing {
            restorePositionIfNeeded()
        }
    }

    private func restorePositionIfNeeded() {
        guard !restored else { return }
        restored = true
        guard let position = resumedFrom, position > 1 else { return }
        player.time = VLCTime(int: Int32(position * 1000))
    }

    private func extractEmbeddedSubtitles() async {
        guard !extracting else { return }
        extracting = true
        extractionStatus = "提取内嵌字幕…"
        defer { extracting = false }
        do {
            let data: Data
            if let client {
                data = try await client.read(path: item.videoPath)
            } else if item.streamURL.isFileURL {
                data = try Data(contentsOf: item.streamURL)
            } else {
                extractionStatus = nil
                return
            }
            let cues: [MKVCue] = await Task.detached(priority: .userInitiated) {
                MKVSubtitleExtractor(data: data).extract()
            }.value
            guard !cues.isEmpty else {
                extractionStatus = "未找到可提取的文本字幕"
                return
            }
            let extracted = cues.enumerated().map { index, cue in
                SubtitleLine(
                    id: index,
                    start: cue.start,
                    end: cue.end ?? cue.start + 2,
                    en: cue.text,
                    cn: nil
                )
            }
            saveCachedSubtitleLines(extracted)
            applyExtractedLines(extracted)
            extractionStatus = nil
        } catch {
            extractionStatus = "字幕提取失败：\(error.localizedDescription)"
        }
    }

    private var subtitleCacheURL: URL? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs else { return nil }
        let safe = item.videoPath.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let name = "\(safe)-\(item.size).srt"
        return docs.appendingPathComponent("SubtitleCache").appendingPathComponent(name)
    }

    private func loadCachedSubtitleLines() -> [SubtitleLine]? {
        guard let url = subtitleCacheURL,
              let text = try? String(contentsOf: url, encoding: .utf8),
              !text.isEmpty else { return nil }
        let parsed = SharedSRT.parse(text)
        return parsed.isEmpty ? nil : parsed
    }

    private func saveCachedSubtitleLines(_ lines: [SubtitleLine]) {
        guard let url = subtitleCacheURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try makeSRT(lines).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            print("[SubtitleCache] save failed: \(error)")
        }
    }

    private func makeSRT(_ lines: [SubtitleLine]) -> String {
        var output = ""
        for (index, line) in lines.enumerated() {
            output += "\(index + 1)\n\(srtTime(line.start)) --> \(srtTime(line.end))\n\(line.en)\n\n"
        }
        return output
    }

    private func srtTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds * 1000))
        let ms = total % 1000
        let s = (total / 1000) % 60
        let m = (total / 60000) % 60
        let h = total / 3600000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    private func applyExtractedLines(_ extracted: [SubtitleLine]) {
        lines = extracted
        vocabulary = SharedVocabulary.extract(from: lines)
        VocabularyStore.shared.saveVideo(
            videoID: item.videoPath,
            title: item.title,
            path: item.videoPath,
            lines: lines,
            vocabulary: vocabulary
        )
        player.currentVideoSubTitleIndex = -1
        updateCurrentLine(at: currentTime)
    }

    private func updateCurrentLine(at time: Double) {
        guard !lines.isEmpty else { return }
        if time < (lines.first?.start ?? 0) {
            if currentIndex != -1 { currentIndex = -1 }
            return
        }
        var index = lines.count - 1
        for (offset, line) in lines.enumerated() where line.start <= time {
            index = offset
        }
        if index != currentIndex {
            currentIndex = index
            awaitingReplay = false
        }
        guard mode == .autoPause, player.isPlaying, !awaitingReplay else { return }
        let line = lines[index]
        if line.end > line.start, time >= line.end - 0.06 {
            player.pause()
            awaitingReplay = true
        }
    }

    private func saveHistory(force: Bool = false) {
        guard currentTime > 2, duration > 0 else { return }
        if !force, currentTime - lastSave < 5 { return }
        lastSave = currentTime
        history.save(
            mediaID: item.videoPath,
            title: item.title,
            path: item.videoPath,
            isLocal: item.streamURL.isFileURL,
            position: currentTime,
            duration: duration
        )
    }
}

struct VLCPlayerScreen: View {
    @StateObject private var model: VLCPlayerViewModel
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var showVocabulary = false
    @State private var showTranscript = true

    init(item: PlaybackItem, settings: SettingsStore, client: SMBClient?) {
        _model = StateObject(wrappedValue: VLCPlayerViewModel(item: item, client: client))
        self.settings = settings
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                videoPane
                if showTranscript, !model.lines.isEmpty {
                    Divider().overlay(Color.white.opacity(0.08))
                    transcriptPane.frame(width: 380)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .sheet(isPresented: $showVocabulary) {
            VocabularySheet(entries: model.vocabulary, videoPath: model.item.videoPath)
        }
        .onDisappear { model.stop() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Label("返回", systemImage: "chevron.left").labelStyle(.iconOnly).font(.title3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.item.title).font(.headline).lineLimit(1)
                HStack(spacing: 8) {
                    if model.lines.isEmpty {
                        Text("VLC · MKV/HEVC")
                    } else {
                        Text(model.currentLine.map { "第 \($0.id + 1) 句 / 共 \(model.lines.count) 句" } ?? "VLC · 等待第一句")
                    }
                    Text("·")
                    Text(String(format: "%.1fs", model.currentTime))
                    if let status = model.extractionStatus {
                        Text("· \(status)").foregroundStyle(.teal)
                    }
                    if let error = model.error {
                        Text("· \(error)").foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.replayCurrent() } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .help("重播当前句")
            Button { model.toggleSubtitles() } label: {
                Image(systemName: model.subtitlesHidden ? "eye.slash" : "eye")
            }
            .help("一键关字幕")
            Button { showVocabulary = true } label: {
                Label("词汇 \(model.vocabulary.count)", systemImage: "text.book.closed").font(.caption)
            }
            .disabled(model.vocabulary.isEmpty)
            Menu {
                ForEach(PlaybackMode.allCases, id: \.self) { item in
                    Button {
                        if item == .autoPause { model.mode = .autoPause } else { model.mode = .continuous }
                    } label: {
                        if model.mode == item || (item == .continuous && model.mode == .loopSentence) {
                            Label(item.title, systemImage: "checkmark")
                        } else {
                            Label(item.title, systemImage: item.icon)
                        }
                    }
                }
            } label: {
                Label(model.mode.title, systemImage: model.mode.icon).font(.caption)
            }
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { value in
                    Button {
                        model.setRate(Float(value))
                    } label: {
                        if abs(model.rate - Float(value)) < 0.01 {
                            Label(rateLabel(Double(value)), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(Double(value)))
                        }
                    }
                }
            } label: {
                Text(rateLabel(Double(model.rate))).font(.caption.monospacedDigit())
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var videoPane: some View {
        ZStack(alignment: .bottom) {
            Color.black
            VLCPlayerView(player: model.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { model.togglePlay() }

            if !model.lines.isEmpty && !model.subtitlesHidden {
                subtitleOverlay
                    .padding(.horizontal, 24)
                    .padding(.bottom, 96)
            }

            if let resumed = model.resumedFrom {
                HStack(spacing: 10) {
                    Label("已从 \(formatTime(resumed)) 继续", systemImage: "clock.arrow.circlepath")
                    Button("从头播放") { model.restart() }
                }
                .font(.caption)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.65), in: Capsule())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 12)
            }

            if model.awaitingReplay {
                Button { model.replayCurrent() } label: {
                    Label("已暂停 · 点这里重播本句", systemImage: "arrow.counterclockwise.circle.fill")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.orange, in: Capsule())
                        .foregroundStyle(.black)
                }
                .padding(.bottom, 24)
            }

            controls
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let line = model.currentLine {
            VStack(spacing: 8) {
                if model.showEnglish {
                    Text(line.en)
                        .font(.system(size: 30, weight: .medium, design: .serif))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.9), radius: 8, y: 2)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                }
                if model.showChinese, let cn = line.cn, !cn.isEmpty {
                    Text(cn)
                        .font(.system(size: 18))
                        .foregroundStyle(.orange.opacity(0.95))
                        .multilineTextAlignment(.center)
                        .shadow(color: .black.opacity(0.9), radius: 6)
                }
            }
        }
    }

    private var controls: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.55), in: Circle())
                }
                Text(formatTime(model.currentTime)).font(.caption.monospacedDigit()).frame(width: 46)
                Slider(
                    value: Binding(
                        get: { min(model.currentTime, max(model.duration, 1)) },
                        set: { model.seek(to: $0) }
                    ),
                    in: 0...max(model.duration, 1)
                )
                .tint(.orange)
                Text(formatTime(model.duration)).font(.caption.monospacedDigit()).frame(width: 46)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
    }

    private var transcriptPane: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("逐句台本").font(.subheadline.bold())
                    Text("点句子跳转 · \(model.lines.count) 句")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.jump(by: -1) } label: { Image(systemName: "chevron.up") }
                Button { model.jump(by: 1) } label: { Image(systemName: "chevron.down") }
                Button { showTranscript = false } label: { Image(systemName: "xmark") }
            }
            .padding(14)
            Divider().overlay(Color.white.opacity(0.08))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(model.lines.enumerated()), id: \.element.id) { index, line in
                            Button {
                                model.seek(to: line.start)
                                if !model.isPlaying { model.player.play() }
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(formatTime(line.start))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 40, alignment: .leading)
                                    Text(line.en)
                                        .font(.system(size: 14, design: .serif))
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(index == model.currentIndex ? Color.orange.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == model.currentIndex ? .white : .secondary)
                            .id(line.id)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.currentIndex) { _, index in
                    guard index >= 0, index < model.lines.count else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(model.lines[index].id, anchor: .center)
                    }
                }
            }
        }
        .background(Color(white: 0.08))
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func rateLabel(_ rate: Double) -> String {
        if abs(rate - 1.0) < 0.01 { return "1×" }
        return String(format: "%.2g×", rate)
    }
}
