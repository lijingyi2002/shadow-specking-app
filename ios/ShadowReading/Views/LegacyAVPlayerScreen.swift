import AVFoundation
import AVKit
import SwiftUI
import Translation

// 已废弃（2026-12-22 决策）：播放统一走 VLCKit `PlayerScreen`，AVPlayer 后续不再使用。
// 这里只保留 `SMR_PLAYBACK_ENGINE=avplayer` 历史对照，不再维护；Phase 4 会整文件删除。

@MainActor
final class LegacyAVPlayerViewModel: ObservableObject {
    let item: PlaybackItem
    let player: AVPlayer
    private let client: SMBClient?
    private var timeObserver: Any?

    @Published var lines: [SubtitleLine] = []
    @Published var vocabulary: [VocabEntry] = []
    @Published var currentIndex: Int = -1
    @Published var currentTime: Double = 0
    @Published var mode: PlaybackMode = .autoPause
    @Published var showEnglish = true
    @Published var showChinese = false
    @Published var subtitlesHidden = false
    @Published var awaitingReplay = false
    @Published var error: String?
    @Published var isPlaying = false
    @Published var isSeeking = false
    @Published var duration: Double = 0
    @Published var playbackRate: Float = 1.0
    @Published var subtitleOffset: Double = 0
    @Published var resumedFrom: Double?
    private let history = PlaybackHistoryStore.shared
    private var lastHistorySave: Double = 0
    private var resumeApplied = false
    private var pendingNavigationIndex: Int?
    private var pendingSeekTarget: Double?
    /// 收藏跳转的目标句：首次播完后回到句首暂停，避免连续两句收藏都停在同一个句尾/句首位置。
    private var favoriteJumpLineIndex: Int?
    @Published var translating = false
    @Published var translationMessage: String?
    @Published var translationError: String?

    init(item: PlaybackItem, client: SMBClient?) {
        self.item = item
        self.client = client
        self.player = AVPlayer(url: item.streamURL)
        self.playbackRate = {
            let saved = UserDefaults.standard.double(forKey: "playback.rate")
            return saved > 0 ? Float(saved) : 1.0
        }()
        self.subtitleOffset = UserDefaults.standard.double(forKey: "subtitle.offset.\(item.videoPath)")
        player.automaticallyWaitsToMinimizeStalling = true
        player.actionAtItemEnd = .pause
        configureAudioSession()
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                self?.tick(seconds: time.seconds)
            }
        }
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
    }

    var currentLine: SubtitleLine? {
        guard currentIndex >= 0, currentIndex < lines.count else { return nil }
        return lines[currentIndex]
    }

    /// 录音目标句：严格以当前高亮句为准（拖动/点句/下一句/自动暂停都会同步 currentIndex）。
    /// 只有 currentIndex 无效时才按时间兜底，避免用滞后的 currentTime 把目标算回旧句。
    func recordingLineIndex() -> Int {
        guard !lines.isEmpty else { return 0 }
        if currentIndex >= 0, currentIndex < lines.count { return currentIndex }
        let t = currentTime - subtitleOffset
        return lines.lastIndex(where: { $0.start <= t + 0.06 }) ?? 0
    }

    func load() async {
        do {
            let data: Data
            if let localSubtitleURL = item.localSubtitleURL {
                data = try Data(contentsOf: localSubtitleURL)
            } else if let subtitlePath = item.subtitlePath, let client {
                data = try await client.read(path: subtitlePath)
            } else {
                error = "没有找到同名字幕（.srt）"
                return
            }
            guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
                error = "字幕不是可识别的文本编码"
                return
            }
            lines = SubtitleSegmenter.merge(SharedSRT.parse(text))
            error = lines.isEmpty ? "字幕解析结果为空" : nil
            applyCachedTranslations()
            vocabulary = SharedVocabulary.extract(from: lines)
            persistVocabulary()
        } catch {
            self.error = "字幕加载失败：\(error.localizedDescription)"
        }
    }

    func play() {
        awaitingReplay = false
        player.playImmediately(atRate: playbackRate)
    }

    func togglePlay() {
        if awaitingReplay {
            replayCurrent()
            return
        }
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            player.playImmediately(atRate: playbackRate)
        }
    }

    func seek(toTime time: Double) {
        awaitingReplay = false
        pendingNavigationIndex = nil
        pendingSeekTarget = nil
        let t = time - subtitleOffset
        if let idx = lines.lastIndex(where: { $0.start <= t + 0.06 }) {
            currentIndex = idx
        } else {
            currentIndex = -1
        }
        isSeeking = true
        player.seek(
            to: CMTime(seconds: max(0, time), preferredTimescale: 600),
            toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
        ) { [weak self] _ in
            Task { @MainActor in self?.isSeeking = false }
        }
    }

    func stop() {
        saveHistory(force: true)
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setMode(_ next: PlaybackMode) {
        mode = next
        awaitingReplay = false
    }

    func toggleAutoPause() {
        setMode(mode == .autoPause ? .continuous : .autoPause)
    }

    func toggleEnglish() {
        let next = SubtitleVisibilityPolicy.togglingEnglish(
            SubtitleVisibilityState(english: showEnglish, chinese: showChinese)
        )
        showEnglish = next.english
        showChinese = next.chinese
        subtitlesHidden = false
    }

    func toggleChinese() {
        let next = SubtitleVisibilityPolicy.togglingChinese(
            SubtitleVisibilityState(english: showEnglish, chinese: showChinese)
        )
        showEnglish = next.english
        showChinese = next.chinese
        subtitlesHidden = false
    }

    func toggleBoth() {
        let next = SubtitleVisibilityPolicy.togglingBoth(
            SubtitleVisibilityState(english: showEnglish, chinese: showChinese)
        )
        showEnglish = next.english
        showChinese = next.chinese
        subtitlesHidden = false
    }

    func seek(to line: SubtitleLine) {
        awaitingReplay = false
        favoriteJumpLineIndex = nil
        if let target = lines.firstIndex(where: { $0.id == line.id }) {
            currentIndex = target
            pendingNavigationIndex = target
            pendingSeekTarget = nil
        }
        isSeeking = true
        let target = CMTime(seconds: max(0, line.start + subtitleOffset + 0.01), preferredTimescale: 600)
        player.seek(
            to: target,
            toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isSeeking = false
                if let self { self.player.playImmediately(atRate: self.playbackRate) }
            }
        }
    }

    func replayCurrent() {
        guard let line = currentLine ?? lines.first else { return }
        seek(to: line)
    }

    func jump(by offset: Int) {
        guard !lines.isEmpty else { return }
        let base = currentIndex < 0 ? 0 : currentIndex
        let target = min(max(base + offset, 0), lines.count - 1)
        seek(to: lines[target])
    }

    /// 把之前缓存/双语字幕里的中文先补上。
    private func applyCachedTranslations() {
        for index in lines.indices {
            guard lines[index].cn?.isEmpty != false, !lines[index].en.isEmpty else { continue }
            if let cached = TranslationCache.shared.get(
                videoPath: item.videoPath,
                provider: "apple",
                target: "zh-Hans",
                source: lines[index].en
            ) {
                lines[index].cn = cached
                continue
            }
            if let cached = TranslationCache.shared.get(
                videoPath: item.videoPath,
                provider: "ai",
                target: "zh-Hans",
                source: lines[index].en
            ) {
                lines[index].cn = cached
            }
        }
    }

    /// Apple 本地翻译（iOS 18 Translation framework；首次需下载语言包）。
    func translateWithApple(_ session: TranslationSession) async {
        guard !translating else { return }
        translating = true
        translationError = nil
        translationMessage = "准备本地翻译…"
        defer { translating = false }
        do {
            try await session.prepareTranslation()
            let pending = lines.indices.filter {
                lines[$0].cn?.isEmpty != false && !lines[$0].en.isEmpty
            }
            guard !pending.isEmpty else {
                translationMessage = "字幕已有中文"
                return
            }
            var done = 0
            for batch in pending.chunked(into: 20) {
                let requests = batch.map { index in
                    TranslationSession.Request(sourceText: lines[index].en, clientIdentifier: String(index))
                }
                let responses = try await session.translations(from: requests)
                for response in responses {
                    guard let id = response.clientIdentifier.flatMap(Int.init),
                          id >= 0, id < lines.count else { continue }
                    lines[id].cn = response.targetText
                    TranslationCache.shared.set(
                        videoPath: item.videoPath,
                        provider: "apple",
                        target: "zh-Hans",
                        source: lines[id].en,
                        translation: response.targetText
                    )
                }
                done += batch.count
                translationMessage = "本地翻译 \(done)/\(pending.count)"
            }
            translationMessage = "本地翻译完成"
            vocabulary = SharedVocabulary.extract(from: lines)
            persistVocabulary()
        } catch {
            translationMessage = nil
            translationError = "本地翻译失败：\(error.localizedDescription)"
        }
    }

    /// 可选 AI 翻译（OpenAI 兼容接口）。
    func translateWithAI(_ settings: SettingsStore) async {
        guard !translating else { return }
        let config = AITranslationConfig(
            baseURL: settings.aiBaseURL,
            model: settings.aiModel,
            apiKey: settings.aiAPIKey
        )
        guard config.isUsable else {
            translationError = "请先在设置里填写 AI Base URL、模型和 API Key"
            return
        }
        translating = true
        translationError = nil
        translationMessage = "AI 翻译中…"
        defer { translating = false }
        do {
            let pending = lines.indices.filter {
                lines[$0].cn?.isEmpty != false && !lines[$0].en.isEmpty
            }
            guard !pending.isEmpty else {
                translationMessage = "字幕已有中文"
                return
            }
            let texts = pending.map { lines[$0].en }
            let translated = try await OpenAITranslator().translate(lines: texts, config: config)
            for (offset, index) in pending.enumerated() where offset < translated.count {
                let text = translated[offset]
                lines[index].cn = text
                TranslationCache.shared.set(
                    videoPath: item.videoPath,
                    provider: "ai",
                    target: "zh-Hans",
                    source: lines[index].en,
                    translation: text
                )
            }
            translationMessage = "AI 翻译完成"
            vocabulary = SharedVocabulary.extract(from: lines)
            persistVocabulary()
        } catch {
            translationMessage = nil
            translationError = error.localizedDescription
        }
    }

    private func persistVocabulary() {
        guard !vocabulary.isEmpty else { return }
        VocabularyStore.shared.saveVideo(
            videoID: item.videoPath,
            title: item.title,
            path: item.videoPath,
            lines: lines,
            vocabulary: vocabulary
        )
    }

    func prepareResume() async {
        guard !resumeApplied else { return }
        resumeApplied = true
        let target: Double?
        if let initial = item.initialSeekTime {
            // 收藏句子跳转：直接跳到该句开头，不显示“已从…继续”，也不走历史续播。
            target = max(0, initial)
            Diagnostics.log("prepareResume favorite target=\(String(format: "%.2f", initial))")
        } else if let record = history.record(for: item.videoPath),
                  record.position > 5,
                  record.duration <= 0 || record.position < record.duration - 5 {
            resumedFrom = record.position
            target = record.position
            Diagnostics.log("prepareResume history target=\(String(format: "%.2f", record.position))")
        } else {
            target = nil
        }
        guard let target else { return }
        let subtitleTarget = target - subtitleOffset
        if let idx = lines.lastIndex(where: { $0.start <= subtitleTarget + 0.06 }) {
            pendingNavigationIndex = idx
            pendingSeekTarget = target
            currentIndex = idx
            if item.initialSeekTime != nil { favoriteJumpLineIndex = idx }
            Diagnostics.log("prepareResume pending idx=\(idx) start=\(String(format: "%.2f", lines[idx].start)) end=\(String(format: "%.2f", lines[idx].end))")
        }
        // 起播前等 AVPlayerItem 可用，否则 seek 会被吞掉。
        if let asset = player.currentItem?.asset {
            _ = try? await asset.load(.duration)
        }
        isSeeking = true
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            player.seek(
                to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600),
                toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)
            ) { _ in
                continuation.resume()
            }
        }
        isSeeking = false
        player.playImmediately(atRate: playbackRate)
    }

    func restart() {
        resumedFrom = nil
        seek(toTime: 0)
        player.playImmediately(atRate: playbackRate)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        UserDefaults.standard.set(Double(rate), forKey: "playback.rate")
        if player.timeControlStatus == .playing {
            player.rate = rate
        }
    }

    func cycleRate() {
        let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        let current = rates.firstIndex(where: { abs($0 - playbackRate) < 0.01 }) ?? 2
        setRate(rates[(current + 1) % rates.count])
    }

    func adjustSubtitleOffset(_ delta: Double) {
        let next = min(max(subtitleOffset + delta, -5), 5)
        subtitleOffset = (next * 10).rounded() / 10
        UserDefaults.standard.set(subtitleOffset, forKey: "subtitle.offset.\(item.videoPath)")
    }

    func resetSubtitleOffset() {
        subtitleOffset = 0
        UserDefaults.standard.removeObject(forKey: "subtitle.offset.\(item.videoPath)")
    }

    func saveHistory(force: Bool = false) {
        guard currentTime > 2, duration > 0 else { return }
        if !force, currentTime - lastHistorySave < 5 { return }
        lastHistorySave = currentTime
        history.save(
            mediaID: item.videoPath,
            title: item.title,
            path: item.videoPath,
            isLocal: item.streamURL.isFileURL,
            position: currentTime,
            duration: duration
        )
    }

    /// 收藏跳转首次播完后，精确回到目标句句首（+20ms 避免落在句首前导致高亮回退到上一句）。
    private func rewindToFavoriteStart(_ index: Int) {
        guard index >= 0, index < lines.count else { return }
        let start = max(0, lines[index].start + subtitleOffset + 0.02)
        currentIndex = index
        isSeeking = true
        player.seek(
            to: CMTime(seconds: start, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isSeeking = false
            }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func tick(seconds: Double) {
        guard seconds.isFinite else { return }
        currentTime = seconds
        isPlaying = player.timeControlStatus == .playing
        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
            duration = itemDuration
        }
        // Seek 过程中不要用中间时间触发自动暂停/改句；等 Seek 完成再判断。
        if isSeeking { return }
        if player.timeControlStatus == .playing {
            saveHistory()
        }
        if lines.isEmpty { return }
        if let pending = pendingNavigationIndex, pending >= 0, pending < lines.count {
            let target = pendingSeekTarget ?? (lines[pending].start + subtitleOffset)
            // 必须越过目标 30ms 才算就绪：AVPlayer 会落在目标前 0.01~0.3s，
            // 且到达目标后可能回抖 0.01s；提前清除会把该帧算回上一句并触发上一句自动暂停
            // （连续两句收藏会停在同一位置）。
            if seconds >= target + 0.03, seconds <= target + 0.75 {
                Diagnostics.log("pending cleared target=\(pending) seconds=\(String(format: "%.2f", seconds)) current=\(currentIndex)")
                pendingNavigationIndex = nil
                pendingSeekTarget = nil
                currentIndex = pending
                return
            } else if seconds > target + 0.75 {
                // Seek 越过了目标较多：放弃 pending，按实际时间更新，避免自动暂停永久失效。
                Diagnostics.log("pending overshoot target=\(pending) seconds=\(String(format: "%.2f", seconds))")
                pendingNavigationIndex = nil
                pendingSeekTarget = nil
                let subtitleTime = seconds - subtitleOffset
                if let idx = lines.lastIndex(where: { $0.start <= subtitleTime + 0.06 }) {
                    currentIndex = idx
                }
                return
            } else {
                return
            }
        }
        let subtitleTime = seconds - subtitleOffset
        // 先检查「上一句」是否已经越过句尾；否则 VLC/AVPlayer 时间一跳，
        // 当前句会先变成下一句，自动暂停就会漏掉上一句。
        let previousIndex = currentIndex
        if mode == .autoPause,
           player.timeControlStatus == .playing,
           !awaitingReplay,
           previousIndex >= 0, previousIndex < lines.count,
           subtitleTime >= lines[previousIndex].end - 0.06 {
            let end = lines[previousIndex].end + subtitleOffset
            let start = lines[previousIndex].start + subtitleOffset
            let rewindToStart = favoriteJumpLineIndex == previousIndex
            player.pause()
            currentIndex = previousIndex
            awaitingReplay = true
            if rewindToStart {
                favoriteJumpLineIndex = nil
                rewindToFavoriteStart(previousIndex)
                Diagnostics.log("MP4 autopause favorite line=\(previousIndex) rewind=\(String(format: "%.2f", start + 0.02)) seconds=\(String(format: "%.2f", seconds))")
            } else {
                if seconds > end + 0.05 {
                    player.seek(
                        to: CMTime(seconds: max(0, end), preferredTimescale: 600),
                        toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
                        toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
                    )
                }
                Diagnostics.log("MP4 autopause line=\(previousIndex) end=\(String(format: "%.2f", end)) seconds=\(String(format: "%.2f", seconds))")
            }
            return
        }
        if subtitleTime < (lines.first?.start ?? 0) {
            if currentIndex != -1 { currentIndex = -1 }
            return
        }
        var index = lines.count - 1
        for (offset, line) in lines.enumerated() where line.start <= subtitleTime {
            index = offset
        }
        if index != currentIndex {
            currentIndex = index
            awaitingReplay = false
        }
        let line = lines[index]
        guard line.end > line.start, subtitleTime >= line.end - 0.06 else { return }
        guard player.timeControlStatus == .playing else { return }
        switch mode {
        case .continuous:
            break
        case .loopSentence:
            player.seek(
                to: CMTime(seconds: max(0, line.start + subtitleOffset + 0.01), preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        case .autoPause:
            guard !awaitingReplay else { return }
            let rewindToStart = favoriteJumpLineIndex == index
            player.pause()
            awaitingReplay = true
            if rewindToStart {
                let start = lines[index].start + subtitleOffset
                favoriteJumpLineIndex = nil
                rewindToFavoriteStart(index)
                Diagnostics.log("MP4 autopause favorite tail line=\(index) rewind=\(String(format: "%.2f", start + 0.02))")
            } else {
                Diagnostics.log("MP4 autopause tail line=\(index)")
            }
        }
    }
}

/// 旧 AVPlayer 播放页（迁移期回退：SMR_PLAYBACK_ENGINE=avplayer）；Phase 4 评估删除。
struct LegacyAVPlayerScreen: View {
    @StateObject private var model: LegacyAVPlayerViewModel
    @ObservedObject private var settings: SettingsStore
    @ObservedObject private var shortcutSettings = ShortcutSettings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var appleTranslationConfig: TranslationSession.Configuration?

    @AppStorage("hardsubMask.enabled") private var maskEnabled = false
    @AppStorage("hardsubMask.x") private var maskX = 0.04
    @AppStorage("hardsubMask.y") private var maskY = 0.80
    @AppStorage("hardsubMask.w") private var maskWidth = 0.92
    @AppStorage("hardsubMask.h") private var maskHeight = 0.13
    @AppStorage("hardsubMask.opacity") private var maskOpacity = 1.0
    @AppStorage("subtitles.hideTranscriptToo") private var hideTranscriptToo = false
    @State private var showMaskSettings = false
    @State private var showTranscript = true
    @StateObject private var recorder = RecorderController()
    @ObservedObject private var favorites = FavoriteSentenceStore.shared
    @State private var recordKeyHeld = false
    @State private var recordingTargetLine: Int?

    private var recordingsByLine: [Int: RecordingItem] {
        Dictionary(
            recorder.recordings.map { ($0.lineIndex, $0) },
            uniquingKeysWith: { first, second in first.date >= second.date ? first : second }
        )
    }
    @State private var showVocabulary = false

    init(item: PlaybackItem, client: SMBClient?, settings: SettingsStore) {
        _model = StateObject(wrappedValue: LegacyAVPlayerViewModel(item: item, client: client))
        _settings = ObservedObject(wrappedValue: settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                videoPane
                if showTranscript {
                    Divider().overlay(Palette.border)
                    TranscriptPane(
                        lines: model.lines,
                        currentIndex: model.currentIndex,
                        showEnglish: model.showEnglish,
                        showChinese: model.showChinese,
                        onSeek: { line in
                            recorder.stopPlayback()
                            model.seek(to: line)
                        },
                        onPrevious: { model.jump(by: -1) },
                        onNext: { model.jump(by: 1) },
                        onClose: { showTranscript = false },
                        recordings: recordingsByLine,
                        playingRecordingURL: recorder.lastRecordingURL,
                        isPlayingRecording: recorder.isPlayingRecording,
                        onPlayRecording: { rec in
                            if recorder.isPlayingRecording && recorder.lastRecordingURL == rec.url {
                                recorder.stopPlayback()
                            } else {
                                recorder.play(url: rec.url)
                            }
                        },
                        onDeleteRecording: { recorder.delete($0) },
                        isFavorite: { line in
                            favorites.isFavorite(videoPath: model.item.videoPath, start: line.start + model.subtitleOffset)
                        },
                        onToggleFavorite: { index, line in
                            toggleFavorite(line: line, index: index)
                        }
                    )
                    .frame(width: 380)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .background(
            KeyboardShortcuts(
                bindings: shortcutSettings.bindings,
                handlers: [
                    .playPause: { if model.awaitingReplay { model.replayCurrent() } else { model.togglePlay() } },
                    .previousSentence: { model.jump(by: -1) },
                    .nextSentence: { model.jump(by: 1) },
                    .repeatSentence: { model.replayCurrent() },
                    .autoPause: { model.toggleAutoPause() },
                    .toggleEnglish: { model.toggleEnglish() },
                    .toggleChinese: { toggleChinese() },
                    .toggleBoth: { model.toggleBoth() },
                    .nextPlaybackRate: { model.cycleRate() },
                    .subtitleDelayMinus: { model.adjustSubtitleOffset(-0.2) },
                    .subtitleDelayPlus: { model.adjustSubtitleOffset(0.2) },
                ],
                onRecordDown: {
                    recordKeyHeld = true
                    startRecording(holdKey: true)
                },
                onRecordUp: {
                    recordKeyHeld = false
                    recorder.stop()
                },
                isActive: !showVocabulary && !showMaskSettings
            )
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: $showMaskSettings) {
            maskSettingsSheet
        }
        .sheet(isPresented: $showVocabulary) {
            VocabularySheet(entries: model.vocabulary, videoPath: model.item.videoPath)
        }
        .translationTask(appleTranslationConfig) { session in
            await model.translateWithApple(session)
        }
        .task {
            Diagnostics.log("engine AVPlayer item=\(model.item.title) path=\(model.item.videoPath)")
            await model.load()
            await model.prepareResume()
            model.play()
            if ProcessInfo.processInfo.environment["SMR_AUTOTRANSLATE"] == "1" {
                startAppleTranslation()
            }
        }
        .onAppear {
            recorder.bind(mediaID: model.item.videoPath)
        }
        .onDisappear {
            model.stop()
            recorder.cleanup()
        }
    }

    private func toggleFavorite(line: SubtitleLine, index: Int) {
        let rawStart = line.start + model.subtitleOffset
        let rawEnd = line.end + model.subtitleOffset
        let isLocal = model.item.streamURL.isFileURL
        let parsed = NASLibrary.parseEpisode(
            name: (model.item.videoPath as NSString).lastPathComponent,
            path: model.item.videoPath,
            showTitle: ""
        )
        let show = isLocal ? "本地视频" : NASLibrary.resolveShowTitle(path: model.item.videoPath, fallback: parsed.showTitle)
        let favorite = FavoriteSentence(
            id: FavoriteSentence.key(videoPath: model.item.videoPath, start: rawStart),
            videoPath: model.item.videoPath,
            mediaTitle: model.item.title,
            showTitle: show,
            code: parsed.code,
            lineIndex: index,
            start: rawStart,
            end: rawEnd,
            en: line.en,
            cn: line.cn,
            isLocal: isLocal,
            createdAt: Date().timeIntervalSince1970
        )
        favorites.toggle(favorite)
        Diagnostics.log("favorite toggle line=\(index) on=\(favorites.isFavorite(videoPath: model.item.videoPath, start: rawStart))")
    }

    private func startRecording(holdKey: Bool = false) {
        guard !recorder.isRecording else { return }
        model.player.pause()
        let mediaID = model.item.videoPath
        let index = model.recordingLineIndex()
        recordingTargetLine = index
        Diagnostics.log("record tap index=\(index) current=\(model.currentIndex) time=\(String(format: "%.2f", model.currentTime))")
        // 手动停止为主；说话后停顿 1.5s 自动停；120s 只是安全上限。
        Task {
            let started = await recorder.start(mediaID: mediaID, lineIndex: index, maxDuration: 120)
            if holdKey, started, !recordKeyHeld {
                recorder.stop()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Label("返回", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.item.title)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(currentLineText)
                    Text("·")
                    Text(String(format: "%.1fs", model.currentTime))
                    if model.awaitingReplay {
                        Text("· 已暂停，空格重播")
                            .foregroundStyle(.orange)
                    }
                    if let message = model.translationMessage {
                        Text("· \(message)").foregroundStyle(.teal)
                    } else if let error = model.translationError {
                        Text("· \(error)").foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            Button {
                model.replayCurrent()
            } label: {
                Label("重播", systemImage: "arrow.counterclockwise")
                    .labelStyle(.iconOnly)
            }
            .help("重播当前句（空格）")

            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { rate in
                    Button {
                        model.setRate(Float(rate))
                    } label: {
                        if abs(model.playbackRate - Float(rate)) < 0.01 {
                            Label(rateLabel(rate), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(rate))
                        }
                    }
                }
                Divider()
                Text("快捷键 p 循环倍速")
            } label: {
                Text(rateLabel(Double(model.playbackRate)))
                    .font(.caption.monospacedDigit())
            }

            Menu {
                Button("字幕提前 0.2s") { model.adjustSubtitleOffset(-0.2) }
                Button("字幕延后 0.2s") { model.adjustSubtitleOffset(0.2) }
                Button("恢复同步") { model.resetSubtitleOffset() }
                Divider()
                Text("当前偏移 \(String(format: "%+.1fs", model.subtitleOffset))")
            } label: {
                Text(String(format: "同步%+.1fs", model.subtitleOffset))
                    .font(.caption.monospacedDigit())
            }

            Menu {
                ForEach(PlaybackMode.allCases, id: \.self) { item in
                    Button {
                        model.setMode(item)
                    } label: {
                        if model.mode == item {
                            Label(item.title, systemImage: "checkmark")
                        } else {
                            Label(item.title, systemImage: item.icon)
                        }
                    }
                }
            } label: {
                Label(model.mode.title, systemImage: model.mode.icon)
                    .font(.caption)
            }
            .menuOrder(.fixed)

            Button {
                model.subtitlesHidden.toggle()
            } label: {
                Label("一键关字幕", systemImage: model.subtitlesHidden ? "eye.slash" : "eye")
                    .labelStyle(.iconOnly)
            }
            .help(model.subtitlesHidden ? "显示字幕" : "一键关闭字幕")

            Button {
                showVocabulary = true
            } label: {
                Label("词汇 \(model.vocabulary.count)", systemImage: "text.book.closed")
                    .font(.caption)
            }
            .disabled(model.vocabulary.isEmpty)

            Menu {
                Button("Apple 本地翻译") {
                    startAppleTranslation()
                }
                Button("AI 翻译（设置里配置）") {
                    Task { await model.translateWithAI(settings) }
                }
                if let message = model.translationMessage {
                    Text(message)
                }
            } label: {
                HStack(spacing: 4) {
                    if model.translating {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "character.bubble")
                    }
                    Text("翻译").font(.caption)
                }
            }
            .disabled(model.translating)

            if !showTranscript {
                Button {
                    showTranscript = true
                } label: {
                    Label("台本", systemImage: "sidebar.right")
                        .font(.caption)
                }
            }

            Menu {
                Toggle("显示遮挡条", isOn: $maskEnabled)
                Button("透明度 \(Int(maskOpacity * 100))%…") {
                    showMaskSettings = true
                }
                Button("重置挡条位置") {
                    resetMask()
                }
            } label: {
                Label("挡条", systemImage: "rectangle.dashed")
                    .font(.caption)
            }

            Button {
                toggleChinese()
            } label: {
                Text(model.showChinese ? "中" : "EN")
                    .font(.caption.bold())
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Palette.bg)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.border).frame(height: 1)
        }
    }

    private var currentLineText: String {
        if let line = model.currentLine {
            return "第 \(line.id + 1) 句 / 共 \(model.lines.count) 句"
        }
        return model.lines.isEmpty ? "字幕加载中…" : "等待第一句 · \(model.lines.count) 句"
    }

    private var videoPane: some View {
        ZStack(alignment: .bottom) {
            Color.black
            PlayerLayerView(player: model.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { model.togglePlay() }

            if maskEnabled {
                HardsubMaskView(
                    x: $maskX,
                    y: $maskY,
                    width: $maskWidth,
                    height: $maskHeight,
                    opacity: maskOpacity
                )
                .overlay(alignment: .topLeading) {
                    Text("挡条：拖动 / 右下角缩放")
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(8)
                }
            }

            if !model.subtitlesHidden {
                subtitleOverlay
                    .padding(.horizontal, 24)
                    .padding(.bottom, 96)
            }

            controlsOverlay

            if model.isSeeking {
                ProgressView()
                    .controlSize(.large)
                    .tint(.orange)
                    .padding(18)
                    .background(.black.opacity(0.55), in: Circle())
            }

            RecordingBar(
                recorder: recorder,
                targetLine: recordingTargetLine,
                currentRecordingURL: model.currentIndex >= 0 ? recordingsByLine[model.currentIndex]?.url : nil
            ) {
                startRecording()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(12)

            if let resumed = model.resumedFrom, !model.isSeeking {
                HStack(spacing: 10) {
                    Label("已从 \(formatTime(resumed)) 继续", systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                    Button("从头播放") { model.restart() }
                        .font(.caption.bold())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.65), in: Capsule())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 12)
            }

            if model.awaitingReplay {
                Button {
                    model.replayCurrent()
                } label: {
                    Label("已暂停 · 空格/点这里重播本句", systemImage: "arrow.counterclockwise.circle.fill")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.orange, in: Capsule())
                        .foregroundStyle(.black)
                }
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let line = model.currentLine {
            VStack(spacing: 8) {
                if model.showEnglish, !line.en.isEmpty {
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

    private var controlsOverlay: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.55), in: Circle())
                }
                Text(formatTime(model.currentTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 46)
                Slider(
                    value: Binding(
                        get: { min(model.currentTime, max(model.duration, 1)) },
                        set: { model.seek(toTime: $0) }
                    ),
                    in: 0...max(model.duration, 1)
                )
                .tint(.orange)
                Text(formatTime(model.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 46)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            )
        }
        .allowsHitTesting(true)
    }


    private var maskSettingsSheet: some View {
        NavigationStack {
            Form {
                Section("挡条透明度") {
                    Slider(value: $maskOpacity, in: 0.4...1.0, step: 0.05) {
                        Text("透明度")
                    } minimumValueLabel: {
                        Image(systemName: "circle.lefthalf.filled")
                    } maximumValueLabel: {
                        Image(systemName: "circle.fill")
                    }
                    Toggle("显示遮挡条", isOn: $maskEnabled)
                }
                Section {
                    Button("重置位置和大小") { resetMask() }
                } footer: {
                    Text("挡条会盖住画面里的硬字幕；拖动可移动，右下角手柄可缩放。")
                }
            }
            .navigationTitle("硬字幕挡条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showMaskSettings = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func toggleChinese() {
        model.toggleChinese()
        if model.showChinese, hasMissingChineseTranslation() {
            startAppleTranslation()
        }
    }

    private func hasMissingChineseTranslation() -> Bool {
        model.lines.contains { ($0.cn?.isEmpty ?? true) && !$0.en.isEmpty }
    }

    private func startAppleTranslation() {
        guard !model.translating else { return }
        appleTranslationConfig = TranslationSession.Configuration(
            source: Locale.Language(identifier: "en"),
            target: Locale.Language(identifier: "zh-Hans")
        )
    }

    private func resetMask() {
        maskX = 0.04
        maskY = 0.80
        maskWidth = 0.92
        maskHeight = 0.13
        maskOpacity = 1.0
    }

    private func rateLabel(_ rate: Double) -> String {
        if abs(rate - 1.0) < 0.01 { return "1×" }
        return String(format: "%.2g×", rate)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
