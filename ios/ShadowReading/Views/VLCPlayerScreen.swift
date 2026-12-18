import SwiftUI
import MobileVLCKit
import Translation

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
    @Published var translating = false
    @Published var translationMessage: String?
    @Published var translationError: String?
    @Published var showEnglish = true
    @Published var showChinese = true
    @Published var subtitlesHidden = false
    @Published var subtitleOffset: Double = 0
    @Published var awaitingReplay = false
    @Published var mode: PlaybackMode = .autoPause

    private let history = PlaybackHistoryStore.shared
    private var lastSave: Double = 0
    private var restored = false
    private var extracting = false
    private var started = false
    private var pendingNavigationIndex: Int?
    private var pendingSeekTarget: Double?
    private var pendingDeadline: Date?
    /// 收藏跳转的目标句：首次播完后回到句首暂停，避免连续两句收藏都停在同一个句尾/句首位置。
    private var favoriteJumpLineIndex: Int?
    /// 收藏回句首后 VLC 的 player.time 在暂停状态下可能仍回传旧值；用该时间锁住 UI 显示，直到用户操作。
    private var pausedRewindTime: Double?
    /// 首次定位目标（收藏/历史）；等播放真正开始（首次时间回调）后再 Seek，
    /// 避免 SMB MP4 起播未就绪时 player.time 被吞导致卡在 0.0s。
    private var pendingInitialTarget: Double?
    private var pollTimer: Timer?
    private var stressTask: Task<Void, Never>?
    private let lineBoundaryTolerance: Double = 0.06
    private var navigationGraceUntil: Date?
    private var lastSubtitleTime: Double = 0

    init(item: PlaybackItem, client: SMBClient?) {
        self.item = item
        self.client = client
        super.init()
        let saved = UserDefaults.standard.double(forKey: "playback.rate")
        rate = saved > 0 ? Float(saved) : 1.0
    }

    /// 只执行一次：避免 SwiftUI 反复 init 时创建多个 VLC 播放器/提取任务。
    func start() {
        guard !started else { return }
        started = true
        let media = VLCMedia(url: item.streamURL)
        media.addOption(":network-caching=1500")
        player.media = media
        player.delegate = self
        if item.initialSeekTime == nil,
           ProcessInfo.processInfo.environment["SMR_IGNORE_HISTORY"] != "1",
           let record = history.record(for: item.videoPath), record.position > 5 {
            resumedFrom = record.position
        }
        subtitleOffset = UserDefaults.standard.double(forKey: "subtitle.offset.\(item.videoPath)")
        subtitleOffset = UserDefaults.standard.double(forKey: "subtitle.offset.\(item.videoPath)")
        // VLCKit 3.x（3.7.2/3.7.3/3.7.5 均复现）：本地文件全新起播且无历史/无初始 Seek 时，
        // 若在 fullScreenCover 转场完成前创建 vout，libvlc 的 OpenGLES vout 可能创建失败（hasVideoOut=false）
        // 且不会自动重试，画面一直黑到下次 Seek。这里让本地全新起播等转场结束再 play；不涉及 Seek/自动暂停逻辑。
        // SMB 有 1.5s 网络缓存、续播/收藏跳转有初始 Seek，均不需要该延迟。
        let delayLocalFreshStart = item.streamURL.isFileURL
            && item.initialSeekTime == nil
            && resumedFrom == nil
            && ProcessInfo.processInfo.environment["SMR_VLC_NO_START_DELAY"] != "1"
        if delayLocalFreshStart {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                Diagnostics.log("VLC delayed start (local fresh)")
                self.player.play()
                self.player.rate = self.rate
            }
        } else {
            player.play()
            player.rate = rate
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollTime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        Diagnostics.log("VLC start \(item.title) size=\(item.size)")
        startStressIfRequested()
        pendingInitialTarget = item.initialSeekTime ?? resumedFrom
        if let cached = loadCachedSubtitleLines() {
            applyExtractedLines(cached)
        } else {
            Task {
                if await loadSidecarSubtitleIfAvailable() { return }
                await extractEmbeddedSubtitles()
            }
        }
    }

    var currentLine: SubtitleLine? {
        guard currentIndex >= 0, currentIndex < lines.count else { return nil }
        return lines[currentIndex]
    }

    /// 录音目标句：严格以当前高亮句为准（Seek/点句/自动暂停都会同步 currentIndex）。
    /// 只有 currentIndex 无效时才按时间兜底，避免用滞后的 currentTime 把目标算回旧句。
    func recordingLineIndex() -> Int {
        guard !lines.isEmpty else { return 0 }
        if currentIndex >= 0, currentIndex < lines.count { return currentIndex }
        let t = currentTime - subtitleOffset
        return lines.lastIndex(where: { $0.start <= t + 0.06 }) ?? 0
    }

    func stop() {
        guard started else { return }
        pollTimer?.invalidate()
        pollTimer = nil
        stressTask?.cancel()
        stressTask = nil
        Diagnostics.log("VLC stop")
        saveHistory(force: true)
        player.stop()
        player.drawable = nil
    }

    func togglePlay() {
        pausedRewindTime = nil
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
        favoriteJumpLineIndex = nil
        pausedRewindTime = nil
        let t = seconds - subtitleOffset
        if let idx = lines.lastIndex(where: { $0.start <= t + 0.06 }) {
            currentIndex = idx
        }
        player.time = VLCTime(int: Int32(max(0, seconds) * 1000))
    }

    private func rawSeek(to seconds: Double) {
        player.time = VLCTime(int: Int32(max(0, seconds) * 1000))
    }

    /// VLC 在 pause() 后立刻设置 player.time 可能被暂停事件覆盖；等暂停稳定后再精确回句首。
    private func rewindAfterPause(to seconds: Double, index: Int) {
        let target = max(0, seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, self.awaitingReplay, self.lines.indices.contains(index) else { return }
            self.rawSeek(to: target)
            self.currentIndex = index
            // VLC 在暂停状态下 seek 后 player.time 可能仍回传旧值；先同步 UI 时间。
            self.currentTime = target
            self.pausedRewindTime = target
            self.lastSubtitleTime = target - self.subtitleOffset
            self.navigationGraceUntil = Date().addingTimeInterval(0.5)
            Diagnostics.log("favorite rewind applied time=\(String(format: "%.2f", target))")
        }
    }

    func replayCurrent() {
        guard let line = currentLine ?? lines.first else { return }
        favoriteJumpLineIndex = nil
        pausedRewindTime = nil
        Diagnostics.log("replay line=\(line.id)")
        awaitingReplay = false
        pendingNavigationIndex = currentIndex
        pendingSeekTarget = nil
        pendingDeadline = Date().addingTimeInterval(2.0)
        seek(to: line.start + subtitleOffset)
        player.play()
        player.rate = rate
    }

    func seekToLine(_ line: SubtitleLine) {
        favoriteJumpLineIndex = nil
        pausedRewindTime = nil
        guard let target = lines.firstIndex(where: { $0.id == line.id }) else { return }
        pendingNavigationIndex = target
        pendingSeekTarget = nil
        pendingDeadline = Date().addingTimeInterval(2.0)
        currentIndex = target
        awaitingReplay = false
        Diagnostics.log("seekToLine target=\(target) start=\(String(format: "%.2f", line.start))")
        seek(to: line.start + subtitleOffset)
        player.play()
        player.rate = rate
    }

    func jump(by offset: Int) {
        guard !lines.isEmpty else { return }
        favoriteJumpLineIndex = nil
        pausedRewindTime = nil
        Diagnostics.log("jump offset=\(offset)")
        let base = currentIndex < 0 ? 0 : currentIndex
        let target = min(max(base + offset, 0), lines.count - 1)
        pendingNavigationIndex = target
        pendingSeekTarget = nil
        pendingDeadline = Date().addingTimeInterval(2.0)
        currentIndex = target
        awaitingReplay = false
        Diagnostics.log("jump target=\(target)")
        seek(to: lines[target].start + subtitleOffset)
        player.play()
        player.rate = rate
    }

    func setRate(_ value: Float) {
        rate = value
        UserDefaults.standard.set(Double(value), forKey: "playback.rate")
        player.rate = value
    }

    func cycleRate() {
        let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        let current = rates.firstIndex(where: { abs($0 - rate) < 0.01 }) ?? 2
        setRate(rates[(current + 1) % rates.count])
    }

    func toggleMode() {
        mode = mode == .autoPause ? .continuous : .autoPause
        awaitingReplay = false
    }

    func toggleEnglish() {
        showEnglish.toggle()
        subtitlesHidden = false
    }

    func toggleChinese() {
        showChinese.toggle()
        subtitlesHidden = false
    }

    func toggleBoth() {
        if showEnglish || showChinese {
            showEnglish = false
            showChinese = false
        } else {
            showEnglish = true
            showChinese = true
        }
        subtitlesHidden = false
    }

    func adjustSubtitleOffset(_ delta: Double) {
        subtitleOffset = ((subtitleOffset + delta) * 10).rounded() / 10
        UserDefaults.standard.set(subtitleOffset, forKey: "subtitle.offset.\(item.videoPath)")
    }

    func resetSubtitleOffset() {
        subtitleOffset = 0
        UserDefaults.standard.removeObject(forKey: "subtitle.offset.\(item.videoPath)")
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
        pendingNavigationIndex = nil
        favoriteJumpLineIndex = nil
        pausedRewindTime = nil
        seek(to: 0)
        player.play()
        player.rate = rate
        Diagnostics.log("VLC open \(item.title) size=\(item.size)")
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in self?.handleTimeChanged() }
    }

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in self?.handleStateChanged() }
    }

    private func handleTimeChanged() {
        let milliseconds = player.time.value?.doubleValue ?? 0
        let newTime = milliseconds / 1000
        currentTime = newTime
        if let length = player.media?.length.value?.doubleValue, length > 0 {
            duration = length / 1000
        }
        updateCurrentLine(at: newTime)
        saveHistory()
    }

    private func handleStateChanged() {
        isPlaying = player.isPlaying
        if player.state == .error {
            error = "VLC 播放失败（MKV/编码可能不受支持）"
            Diagnostics.log("VLC error state")
        }
    }

    private func applyInitialSeek(target: Double) {
        guard !restored else { return }
        restored = true
        pendingInitialTarget = nil
        let subtitleTarget = target - subtitleOffset

        if item.initialSeekTime != nil {
            // 收藏句子跳转：用 pending 锁定目标句，避免收藏句正好是下一句起点时先触发上一句自动暂停。
            if let idx = lines.lastIndex(where: { $0.start <= subtitleTarget + 0.06 }) {
                pendingNavigationIndex = idx
                pendingSeekTarget = target
                pendingDeadline = Date().addingTimeInterval(3.0)
                currentIndex = idx
                favoriteJumpLineIndex = idx
                Diagnostics.log("initial pending idx=\(idx) target=\(String(format: "%.2f", target))")
            }
        } else if resumedFrom != nil {
            if let idx = lines.lastIndex(where: { $0.start <= subtitleTarget + 0.06 }) {
                pendingNavigationIndex = idx
                pendingSeekTarget = target
                pendingDeadline = Date().addingTimeInterval(3.0)
                currentIndex = idx
                Diagnostics.log("history pending idx=\(idx) target=\(String(format: "%.2f", target))")
            }
        }
        Diagnostics.log("initial seek applied target=\(String(format: "%.2f", target))")
        rawSeek(to: target)
    }

    private func extractEmbeddedSubtitles() async {
        guard !extracting else { return }
        let ext = (item.videoPath as NSString).pathExtension.lowercased()
        guard ["mkv", "webm"].contains(ext) else {
            Diagnostics.log("extract skip non-matroska ext=\(ext) item=\(item.title)")
            return
        }
        extracting = true
        Diagnostics.log("extract start \(item.title)")
        extractionStatus = "提取内嵌字幕…"
        defer { extracting = false }
        do {
            let data: Data
            var temporaryFile: URL?
            defer {
                if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
            }
            if let client {
                let total = item.size > 0 ? item.size : (try? await client.size(path: item.videoPath)) ?? 0
                let temp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("mkv-extract-\(UUID().uuidString).mkv")
                FileManager.default.createFile(atPath: temp.path, contents: nil)
                let handle = try FileHandle(forWritingTo: temp)
                temporaryFile = temp
                var offset: Int64 = 0
                let chunkSize: Int64 = 8 * 1024 * 1024
                while offset < total {
                    let end = min(offset + chunkSize - 1, total - 1)
                    let part = try await client.read(path: item.videoPath, range: offset..<(end + 1))
                    if part.isEmpty { break }
                    try handle.write(contentsOf: part)
                    offset += Int64(part.count)
                    extractionStatus = total > 0 ? "提取内嵌字幕 \(offset * 100 / total)%" : "提取内嵌字幕…"
                }
                try handle.close()
                // 用文件映射解析，避免把 300MB 整段常驻内存；降低被系统杀掉的概率。
                data = try Data(contentsOf: temp, options: .mappedIfSafe)
            } else if item.streamURL.isFileURL {
                data = try Data(contentsOf: item.streamURL, options: .mappedIfSafe)
            } else {
                extractionStatus = nil
                return
            }
            Diagnostics.log("extract data ready bytes=\(data.count)")
            let cues: [MKVCue] = await Task.detached(priority: .userInitiated) {
                MKVSubtitleExtractor(data: data).extract()
            }.value
            Diagnostics.log("extract cues=\(cues.count)")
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
            let srtText = makeSRT(extracted)
            saveSubtitleCache(srtText)
            await saveSubtitleBesideSource(srtText)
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
        let parsed = SubtitleSegmenter.merge(SharedSRT.parse(text))
        return parsed.isEmpty ? nil : parsed
    }

    private func saveSubtitleCache(_ srt: String) {
        guard let url = subtitleCacheURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try srt.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            print("[SubtitleCache] save failed: \(error)")
        }
    }

    /// 优先把提取出的 SRT 写回源文件目录；失败再退回本地缓存。
    /// 优先读源目录里已有的字幕（包括上次提取后写回的 .embedded.srt）。
    private func loadSidecarSubtitleIfAvailable() async -> Bool {
        guard let path = item.subtitlePath else { return false }
        do {
            let data: Data
            if let client {
                data = try await client.read(path: path)
            } else if item.streamURL.isFileURL {
                data = try Data(contentsOf: URL(fileURLWithPath: path))
            } else {
                return false
            }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return false }
            let parsed = SubtitleSegmenter.merge(SharedSRT.parse(text))
            guard !parsed.isEmpty else { return false }
            applyExtractedLines(parsed)
            extractionStatus = "已使用源目录字幕"
            return true
        } catch {
            return false
        }
    }

    private func saveSubtitleBesideSource(_ srt: String) async {
        let base = (item.videoPath as NSString).deletingPathExtension
        let target = base + ".embedded.srt"
        do {
            if let client {
                try await client.write(path: target, data: Data(srt.utf8))
                extractionStatus = "字幕已保存到 NAS 源目录"
            } else if item.streamURL.isFileURL {
                try Data(srt.utf8).write(to: URL(fileURLWithPath: target), options: .atomic)
                extractionStatus = "字幕已保存到本地源目录"
            }
        } catch {
            extractionStatus = "源目录无写入权限，已保存到本地缓存"
        }
    }

    private func applyCachedTranslations() {
        for index in lines.indices {
            guard lines[index].cn?.isEmpty != false, !lines[index].en.isEmpty else { continue }
            if let cached = TranslationCache.shared.get(videoPath: item.videoPath, provider: "apple", target: "zh-Hans", source: lines[index].en) {
                lines[index].cn = cached
                continue
            }
            if let cached = TranslationCache.shared.get(videoPath: item.videoPath, provider: "ai", target: "zh-Hans", source: lines[index].en) {
                lines[index].cn = cached
            }
        }
    }

    func translateWithApple(_ session: TranslationSession) async {
        guard !translating, !lines.isEmpty else { return }
        translating = true
        translationError = nil
        translationMessage = "准备本地翻译…"
        defer { translating = false }
        do {
            try await session.prepareTranslation()
            let pending = lines.indices.filter { lines[$0].cn?.isEmpty != false && !lines[$0].en.isEmpty }
            guard !pending.isEmpty else { translationMessage = "字幕已有中文"; return }
            var done = 0
            for batch in pending.chunked(into: 20) {
                let requests = batch.map { TranslationSession.Request(sourceText: lines[$0].en, clientIdentifier: String($0)) }
                let responses = try await session.translations(from: requests)
                for response in responses {
                    guard let id = response.clientIdentifier.flatMap(Int.init), id >= 0, id < lines.count else { continue }
                    lines[id].cn = response.targetText
                    TranslationCache.shared.set(videoPath: item.videoPath, provider: "apple", target: "zh-Hans", source: lines[id].en, translation: response.targetText)
                }
                done += batch.count
                translationMessage = "本地翻译 \(done)/\(pending.count)"
            }
            translationMessage = "本地翻译完成"
            refreshVocabulary()
        } catch {
            translationMessage = nil
            translationError = "本地翻译失败：\(error.localizedDescription)"
        }
    }

    func translateWithAI(_ settings: SettingsStore) async {
        guard !translating, !lines.isEmpty else { return }
        let config = AITranslationConfig(baseURL: settings.aiBaseURL, model: settings.aiModel, apiKey: settings.aiAPIKey)
        guard config.isUsable else {
            translationError = "请先在设置里填写 AI Base URL、模型和 API Key"
            return
        }
        translating = true
        translationError = nil
        translationMessage = "AI 翻译中…"
        defer { translating = false }
        do {
            let pending = lines.indices.filter { lines[$0].cn?.isEmpty != false && !lines[$0].en.isEmpty }
            guard !pending.isEmpty else { translationMessage = "字幕已有中文"; return }
            let translated = try await OpenAITranslator().translate(lines: pending.map { lines[$0].en }, config: config)
            for (offset, index) in pending.enumerated() where offset < translated.count {
                lines[index].cn = translated[offset]
                TranslationCache.shared.set(videoPath: item.videoPath, provider: "ai", target: "zh-Hans", source: lines[index].en, translation: translated[offset])
            }
            translationMessage = "AI 翻译完成"
            refreshVocabulary()
        } catch {
            translationMessage = nil
            translationError = error.localizedDescription
        }
    }

    private func refreshVocabulary() {
        vocabulary = SharedVocabulary.extract(from: lines)
        VocabularyStore.shared.saveVideo(videoID: item.videoPath, title: item.title, path: item.videoPath, lines: lines, vocabulary: vocabulary)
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
        lines = SubtitleSegmenter.merge(extracted)
        applyCachedTranslations()
        refreshVocabulary()
        player.currentVideoSubTitleIndex = -1
        updateCurrentLine(at: currentTime)
    }

    // MARK: - 诊断压力测试（只记录，不改变跳转实现）

    private func startStressIfRequested() {
        guard ProcessInfo.processInfo.environment["SMR_NAV_STRESS"] == "1",
              stressTask == nil else { return }
        stressTask = Task { @MainActor [weak self] in
            await self?.runNavigationStress()
        }
    }

    private func stressLog(_ text: String) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs else { return }
        let url = docs.appendingPathComponent("navigation-stress.log")
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func runNavigationStress() async {
        while lines.isEmpty {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
        }
        // 等播放器真正开始走时间，避免 time=0 时的首跳被误判为失败。
        for _ in 0..<30 {
            if player.isPlaying, rawTime() > 2.0 { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        let count = max(1, Int(ProcessInfo.processInfo.environment["SMR_NAV_STRESS_COUNT"] ?? "12") ?? 12)
        let mode = ProcessInfo.processInfo.environment["SMR_NAV_STRESS_MODE"] ?? "mixed"
        if mode == "autopause" {
            await runAutoPauseStress(count: count)
            return
        }
        let plan: [(String, Int)]
        switch mode {
        case "next":
            plan = [("next", 1)]
        case "prev":
            plan = [("prev", -1)]
        case "multi":
            plan = [("next3", 3), ("next", 1), ("prev3", -3), ("prev", -1)]
        default:
            plan = [
                ("next", 1), ("next", 1), ("next", 1), ("prev", -1),
                ("next3", 3), ("next", 1), ("prev", -1), ("next", 1),
                ("next", 1), ("prev", -1), ("next3", 3), ("next", 1),
            ]
        }
        if mode == "next", currentIndex > 10, let first = lines.dropFirst().first {
            // 从续播位置（可能接近片尾）回到开头，避免全被 clamp 到片尾。
            seekToLine(first)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        if mode == "prev" {
            // 先往前推 10 句，避免在开头无法继续上一句。
            for _ in 0..<10 {
                jump(by: 1)
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
        stressLog("BEGIN mode=\(mode) count=\(count) lines=\(lines.count)")
        for index in 0..<count {
            if Task.isCancelled { break }
            let (name, delta) = plan[index % plan.count]
            let base = currentIndex < 0 ? 0 : currentIndex
            let target = min(max(base + delta, 0), lines.count - 1)
            let beforeTime = rawTime()
            stressLog("ACTION i=\(index) name=\(name) beforeIndex=\(currentIndex) target=\(target) beforeTime=\(fmt(beforeTime)) pending=\(pendingDescription()) playing=\(player.isPlaying) state=\(player.state.rawValue)")
            jump(by: delta)
            var lastDelay = 0.0
            for delay in [0.0, 0.25, 0.5, 1.0, 2.0, 3.0] {
                let wait = delay - lastDelay
                if wait > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
                lastDelay = delay
                stressLog("SAMPLE i=\(index) delay=\(fmt(delay)) time=\(fmt(rawTime())) index=\(currentIndex) pending=\(pendingDescription()) awaiting=\(awaitingReplay) playing=\(player.isPlaying)")
            }
            let finalIndex = currentIndex
            let finalTime = rawTime()
            let targetStart = lines[target].start + subtitleOffset
            if finalIndex != target || finalTime < targetStart - 2.0 {
                stressLog("MISMATCH i=\(index) target=\(target) finalIndex=\(finalIndex) targetStart=\(fmt(targetStart)) finalTime=\(fmt(finalTime))")
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        stressLog("END")
    }

    /// 专门验证：跳到短句后，是否在该句句尾自动暂停（而不是跑到下一句才停）。
    private func runAutoPauseStress(count: Int) async {
        let candidates = lines.enumerated().filter { _, line in
            let d = line.end - line.start
            return d > 0.15 && d <= 1.3
        }.sorted { ($0.element.end - $0.element.start) < ($1.element.end - $1.element.start) }
        let selected = Array(candidates.prefix(count))
        stressLog("BEGIN mode=autopause count=\(selected.count) lines=\(lines.count)")
        for (i, pair) in selected.enumerated() {
            let (index, line) = pair
            let dur = line.end - line.start
            stressLog("AUTOPAUSE i=\(i) target=\(index) start=\(fmt(line.start)) end=\(fmt(line.end)) dur=\(fmt(dur))")
            seekToLine(line)
            let deadline = Date().addingTimeInterval(dur + 5.0)
            var ok = false
            var lastSample = Date.distantPast
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Date().timeIntervalSince(lastSample) >= 0.2 {
                    lastSample = Date()
                    let grace = navigationGraceUntil.map { String(format: "%.2f", $0.timeIntervalSinceNow) } ?? "-"
                    stressLog("AP_SAMPLE i=\(i) target=\(index) time=\(fmt(rawTime())) index=\(currentIndex) pending=\(pendingDescription()) awaiting=\(awaitingReplay) playing=\(player.isPlaying) grace=\(grace) last=\(fmt(lastSubtitleTime))")
                }
                if awaitingReplay, currentIndex == index { ok = true; break }
                if Task.isCancelled { break }
            }
            stressLog("AUTOPAUSE_RESULT i=\(i) target=\(index) ok=\(ok) index=\(currentIndex) time=\(fmt(rawTime())) awaiting=\(awaitingReplay)")
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        stressLog("END")
    }

    private func rawTime() -> Double {
        (player.time.value?.doubleValue ?? 0) / 1000
    }

    private func fmt(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    private func pendingDescription() -> String {
        if let pending = pendingNavigationIndex {
            return "\(pending)"
        }
        return "-"
    }

    private func pollTime() {
        guard started else { return }
        let milliseconds = player.time.value?.doubleValue ?? 0
        let time = milliseconds / 1000
        guard time.isFinite, time >= 0 else { return }
        if let locked = pausedRewindTime {
            if awaitingReplay, !player.isPlaying {
                if abs(currentTime - locked) > 0.001 { currentTime = locked }
                return
            }
            pausedRewindTime = nil
        }
        if !restored, let target = pendingInitialTarget, time > 0.08 {
            // 有外挂字幕时等 lines 加载完再 Seek（收藏回句首/历史 pending 需要句表）；
            // 最多等到 2s，避免无字幕或加载慢时卡住。
            let expectsSidecar = item.subtitlePath != nil || item.localSubtitleURL != nil
            let waitingForLines = expectsSidecar && lines.isEmpty && time < 2.0
            if !waitingForLines {
                applyInitialSeek(target: target)
            }
        }
        if abs(time - currentTime) >= 0.02 {
            currentTime = time
            if let length = player.media?.length.value?.doubleValue, length > 0 {
                duration = length / 1000
            }
            updateCurrentLine(at: time)
            saveHistory()
        }
    }

    private func lineIndex(at time: Double) -> Int {
        guard !lines.isEmpty else { return -1 }
        let adjusted = time + lineBoundaryTolerance
        if adjusted < (lines.first?.start ?? 0) { return -1 }
        var index = 0
        for (offset, line) in lines.enumerated() where line.start <= adjusted {
            index = offset
        }
        return index
    }

    private func updateCurrentLine(at time: Double) {
        guard !lines.isEmpty else { return }
        let subtitleTime = time - subtitleOffset
        if let pending = pendingNavigationIndex,
           pending >= 0, pending < lines.count {
            let targetStart = pendingSeekTarget ?? (lines[pending].start + subtitleOffset)
            let reached: Bool
            if pendingSeekTarget != nil {
                // 收藏初始跳转：必须真正到达目标（允许 0.05s 误差），避免提前清 pending 后把当前句算回上一句。
                reached = time >= targetStart - 0.05 && time <= targetStart + 1.5
            } else {
                reached = abs(time - targetStart) <= 1.5
            }
            let timedOut = pendingDeadline.map { Date() >= $0 } ?? false
            if reached || timedOut {
                // 超时也不回退到旧句；保持目标句，交给后续播放/重试修正。
                currentIndex = pending
                pendingNavigationIndex = nil
                pendingSeekTarget = nil
                pendingDeadline = nil
                navigationGraceUntil = Date().addingTimeInterval(0.7)
                lastSubtitleTime = subtitleTime
                Diagnostics.log("pending cleared target=\(pending) reached=\(reached) timedOut=\(timedOut) time=\(String(format: "%.2f", time))")
                return
            } else {
                return
            }
        }
        // Seek 后 VLC 的时间可能抖回 10~100ms；给当前句一个稳定窗口。
        // 窗口内锁定目标句：不回退、也不越过目标句；如果目标句句尾已到，
        // 就在目标句暂停（4K Seek 慢时尤其容易在短句尾部才清 pending）。
        if let grace = navigationGraceUntil {
            if Date() < grace {
                let locked = currentIndex
                lastSubtitleTime = subtitleTime
                if mode == .autoPause,
                   player.isPlaying,
                   !awaitingReplay,
                   locked >= 0, locked < lines.count {
                    let end = lines[locked].end + subtitleOffset
                    let start = lines[locked].start + subtitleOffset
                    if subtitleTime >= end - 0.06 {
                        let rewindToStart = favoriteJumpLineIndex == locked
                        player.pause()
                        awaitingReplay = true
                        if rewindToStart {
                            favoriteJumpLineIndex = nil
                            rewindAfterPause(to: start + 0.02, index: locked)
                            Diagnostics.log("autopause favorite line=\(locked) rewind=\(String(format: "%.2f", start + 0.02)) grace")
                        } else {
                            if time > end + 0.05 {
                                rawSeek(to: max(0, end))
                            }
                            Diagnostics.log("autopause line=\(locked) end=\(String(format: "%.2f", end)) grace")
                        }
                        return
                    }
                }
                return
            }
            navigationGraceUntil = nil
        }
        let previousIndex = currentIndex
        let previousObserved = lastSubtitleTime
        lastSubtitleTime = subtitleTime
        if mode == .autoPause,
           player.isPlaying,
           !awaitingReplay,
           previousIndex >= 0, previousIndex < lines.count {
            let end = lines[previousIndex].end + subtitleOffset
            let start = lines[previousIndex].start + subtitleOffset
            // 只在“向前跨过句尾”时暂停；时间抖回/倒退不触发。
            if previousObserved < end + 0.02, subtitleTime >= end - 0.06 {
                let rewindToStart = favoriteJumpLineIndex == previousIndex
                player.pause()
                awaitingReplay = true
                if rewindToStart {
                    favoriteJumpLineIndex = nil
                    rewindAfterPause(to: start + 0.02, index: previousIndex)
                    Diagnostics.log("autopause favorite line=\(previousIndex) rewind=\(String(format: "%.2f", start + 0.02))")
                } else {
                    if time > end + 0.05 {
                        rawSeek(to: max(0, end))
                    }
                    Diagnostics.log("autopause line=\(previousIndex) end=\(String(format: "%.2f", end))")
                }
                currentIndex = previousIndex
                return
            }
        }
        if subtitleTime + lineBoundaryTolerance < (lines.first?.start ?? 0) {
            if currentIndex != -1 { currentIndex = -1 }
            return
        }
        let index = lineIndex(at: subtitleTime)
        if index != currentIndex {
            currentIndex = index
            awaitingReplay = false
        }
        guard mode == .autoPause, player.isPlaying, !awaitingReplay else { return }
        let line = lines[index]
        if line.end > line.start, subtitleTime >= line.end - 0.06 {
            let rewindToStart = favoriteJumpLineIndex == index
            player.pause()
            awaitingReplay = true
            if rewindToStart {
                favoriteJumpLineIndex = nil
                rewindAfterPause(to: line.start + subtitleOffset + 0.02, index: index)
                Diagnostics.log("autopause favorite line=\(index) rewind=\(String(format: "%.2f", line.start + subtitleOffset + 0.02)) end")
            }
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
    @StateObject private var shortcutSettings = ShortcutSettings.shared
    @State private var appleTranslationConfig: TranslationSession.Configuration?
    @State private var showVocabulary = false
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
                    Divider().overlay(Palette.border)
                    TranscriptPane(
                        lines: model.lines,
                        currentIndex: model.currentIndex,
                        showEnglish: model.showEnglish,
                        showChinese: model.showChinese,
                        onSeek: { line in
                            recorder.stopPlayback()
                            model.seekToLine(line)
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
                    .autoPause: { model.toggleMode() },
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
                }
            )
            .frame(width: 0, height: 0)
        )
        .translationTask(appleTranslationConfig) { session in
            await model.translateWithApple(session)
        }
        .sheet(isPresented: $showVocabulary) {
            VocabularySheet(entries: model.vocabulary, videoPath: model.item.videoPath)
        }
        .task {
            model.start()
            if ProcessInfo.processInfo.environment["SMR_AUTOTRANSLATE"] == "1" {
                appleTranslationConfig = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "en"),
                    target: Locale.Language(identifier: "zh-Hans")
                )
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
            Menu {
                Button("Apple 本地翻译") {
                    startAppleTranslation()
                }
                Button("AI 翻译") { Task { await model.translateWithAI(settings) } }
                if let message = model.translationMessage {
                    Text(message)
                }
            } label: {
                HStack(spacing: 4) {
                    if model.translating { ProgressView().controlSize(.mini) } else { Image(systemName: "character.bubble") }
                    Text("翻译").font(.caption)
                }
            }
            .disabled(model.translating)

            Menu {
                Button("字幕提前 0.2s") { model.adjustSubtitleOffset(-0.2) }
                Button("字幕延后 0.2s") { model.adjustSubtitleOffset(0.2) }
                Button("恢复同步") { model.resetSubtitleOffset() }
                Text("当前偏移 \(String(format: "%+.1fs", model.subtitleOffset))")
            } label: {
                Text(String(format: "同步%+.1fs", model.subtitleOffset)).font(.caption.monospacedDigit())
            }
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
            VLCPlayerView(player: model.player) {
                model.start()
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { model.togglePlay() }

            if !model.lines.isEmpty && !model.subtitlesHidden {
                subtitleOverlay
                    .padding(.horizontal, 24)
                    .padding(.bottom, 96)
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


    private func toggleChinese() {
        model.toggleChinese()
        if model.showChinese, model.lines.contains(where: { ($0.cn?.isEmpty ?? true) && !$0.en.isEmpty }) {
            startAppleTranslation()
        }
    }

    private func startAppleTranslation() {
        appleTranslationConfig = TranslationSession.Configuration(
            source: Locale.Language(identifier: "en"),
            target: Locale.Language(identifier: "zh-Hans")
        )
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
