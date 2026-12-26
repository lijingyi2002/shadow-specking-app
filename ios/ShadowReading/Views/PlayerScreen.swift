import SwiftUI
import VLCKit
import Translation

@MainActor
final class VLCPlayerViewModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let item: PlaybackItem
    let player: VLCMediaPlayer
    /// 引擎无关的学习会话：自动暂停、pending/grace、跳句、收藏回句首、续播都只由它决定。
    private let session = PlaybackSession()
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
    @Published var asrGenerating = false
    @Published var canGenerateASR = false
    @Published var noSubtitleDetected = false
    @Published var isASRSubtitle = false
    @Published var translating = false
    @Published var translationMessage: String?
    @Published var translationError: String?
    @Published var showEnglish = true
    @Published var showChinese = false
    @Published var subtitlesHidden = false
    @Published var learningSubtitleStage: LearningSubtitleStage = .full
    @Published var learningKeywordHint = ""
    @Published var subtitleOffset: Double = 0 {
        didSet { session.setSubtitleOffset(subtitleOffset) }
    }
    @Published var awaitingReplay = false
    @Published var mode: PlaybackMode = .autoPause {
        didSet { session.setMode(mode) }
    }

    private let history = PlaybackHistoryStore.shared
    private var lastSave: Double = 0
    private var restored = false
    private var extracting = false
    private var started = false
    /// 收藏回句首后 VLC 的 player.time 在暂停状态下可能仍回传旧值；用该时间锁住 UI 显示，直到用户操作。
    private var pausedRewindTime: Double?
    /// 自动暂停后锁住时间：VLCKit 4 在暂停态仍会回报前进的时间（时间插值），
    /// 若继续按它更新，台本/时间会自己往前走；Session 的 awaitingReplay 期间冻结。
    private var pausedAtTime: Double?
    private var loggedNativeSubtitleSuppression = false
    /// 首次定位目标（收藏/历史）；等播放真正开始（首次时间回调）后再 Seek，
    /// 避免 SMB MP4 起播未就绪时 player.time 被吞导致卡在 0.0s。
    private var pendingInitialTarget: Double?
    private var lastLoggedState: VLCMediaPlayerState?
    private var pollTimer: Timer?
    private var stressTask: Task<Void, Never>?
    private var asrTask: Task<Void, Never>?
    private var learningHintTask: Task<Void, Never>?
    private var learningHintSentence: String?
    private let lineBoundaryTolerance: Double = 0.06

    private var pendingNavigationIndex: Int? { session.pendingNavigationIndex }
    private var favoriteJumpLineIndex: Int? { session.favoriteJumpLineIndex }

    private func nowRef() -> TimeInterval {
        Date().timeIntervalSinceReferenceDate
    }

    private func nativeTimeSeconds() -> Double? {
        let ms = SMRVLCNativeTimeMs(player)
        guard ms >= 0 else { return nil }
        return Double(ms) / 1000
    }

    /// 把 Session 的状态同步给 SwiftUI（lines 由模型持有，避免覆盖翻译后的中文）。
    private func syncFromSession() {
        let previousIndex = currentIndex
        currentIndex = session.currentIndex
        isPlaying = session.isPlaying
        awaitingReplay = session.awaitingReplay
        if !session.awaitingReplay { pausedAtTime = nil }
        if pausedRewindTime == nil {
            currentTime = session.currentTime
        }
        if previousIndex != currentIndex {
            updateLearningKeywordHintIfNeeded()
            prewarmLearningHints()
        }
    }

    /// 执行 Session 产出的动作；VLC 的暂停态 Seek 特殊处理留在适配层。
    private func apply(_ actions: [PlaybackAction]) {
        var deferredSeek: Double?
        var pausedNow = false
        for action in actions {
            switch action {
            case .pause:
                player.pause()
                pausedNow = true
                if session.awaitingReplay { pausedAtTime = session.currentTime }
            case .play:
                // VLCKit 4：已在播放时再次 play()/设置 rate 可能把 Seek 后的位置重置回 0；
                // 只有从暂停/停止恢复时才需要 play() + rate。
                if !player.isPlaying {
                    player.play()
                    player.rate = rate
                }
            case .seek(let time, _):
                if pausedNow, session.awaitingReplay {
                    // VLCKit 4：pause() 尚未生效时立刻 seek 会延迟暂停，导致播进下一句；
                    // 等暂停稳定后再把句尾位置补回去。
                    deferredSeek = time
                } else {
                    rawSeek(to: time)
                }
            case .rewind(let time):
                // 收藏回句首：VLC pause 后立刻设置时间会被覆盖，延迟到暂停稳定后精确 Seek。
                rewindAfterPause(to: time)
            case .setAwaitingReplay:
                break
            case .log(let message):
                Diagnostics.log(message)
            }
        }
        if let target = deferredSeek {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self, self.awaitingReplay else { return }
                self.rawSeek(to: target)
            }
        }
        syncFromSession()
    }

    init(item: PlaybackItem, client: SMBClient?) {
        Diagnostics.log("VLCViewModel.init begin \(item.title)")
        self.item = item
        self.client = client
        self.player = VLCMediaPlayer()
        player.libraryInstance.loggers = [VLCFailureLogger.shared]
        Diagnostics.log("VLCViewModel.init player ready")
        super.init()
        let saved = UserDefaults.standard.double(forKey: "playback.rate")
        rate = PlaybackRateOptions.normalized(saved > 0 ? Float(saved) : 1.0)
        Diagnostics.log("VLCViewModel.init done")
    }

    /// 只执行一次：避免 SwiftUI 反复 init 时创建多个 VLC 播放器/提取任务。
    func start() {
        guard !started else { return }
        started = true
        Diagnostics.log("VLC start begin \(item.title)")
        guard let media = VLCMedia(url: item.streamURL) else {
            error = "无法创建媒体"
            Diagnostics.log("VLC media create failed \(item.videoPath)")
            return
        }
        Diagnostics.log("VLC media created")
        media.addOption(":network-caching=1500")
        Diagnostics.log("VLC media configured")
        player.media = media
        player.delegate = self
        Diagnostics.log("VLC media attached")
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
        Diagnostics.log("VLC start \(item.title) size=\(item.size) kit=\(player.libraryInstance.version)")
        startStressIfRequested()
        pendingInitialTarget = item.initialSeekTime ?? resumedFrom
        if item.subtitlePath != nil {
            // 源目录字幕优先，缓存只能作为源字幕不可用时的回退。
            Task {
                if await loadSidecarSubtitleIfAvailable() { return }
                if let cached = loadCachedSubtitleLines() {
                    applyExtractedLines(cached)
                    return
                }
                await extractEmbeddedSubtitles()
                prepareASRStateIfNeeded()
            }
        } else if let cached = loadCachedSubtitleLines() {
            applyExtractedLines(cached)
        } else {
            Task {
                await extractEmbeddedSubtitles()
                prepareASRStateIfNeeded()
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
        asrTask?.cancel()
        asrTask = nil
        asrGenerating = false
        learningHintTask?.cancel()
        learningHintTask = nil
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
        pausedRewindTime = nil
        resumedFrom = nil
        let actions = session.seek(to: seconds, now: nowRef())
        apply(actions)
        syncFromSession()
    }

    private func rawSeek(to seconds: Double) {
        player.time = VLCTime(int: Int32(max(0, seconds) * 1000))
    }

    /// VLC 在 pause() 后立刻设置 player.time 可能被暂停事件覆盖；等暂停稳定后再精确回句首。
    private func rewindAfterPause(to seconds: Double) {
        let target = max(0, seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, self.session.awaitingReplay else { return }
            self.rawSeek(to: target)
            // VLC 在暂停状态下 seek 后 player.time 可能仍回传旧值；先同步 UI 时间并锁住。
            self.currentTime = target
            self.pausedRewindTime = target
            Diagnostics.log("favorite rewind applied time=\(String(format: "%.2f", target))")
        }
    }

    func replayCurrent() {
        guard !lines.isEmpty else { return }
        pausedRewindTime = nil
        Diagnostics.log("replay line=\(currentIndex)")
        let actions = session.replayCurrent(now: nowRef())
        apply(actions)
    }

    func seekToLine(_ line: SubtitleLine) {
        pausedRewindTime = nil
        resumedFrom = nil
        guard let target = lines.firstIndex(where: { $0.id == line.id }) else { return }
        Diagnostics.log("seekToLine target=\(target) start=\(String(format: "%.2f", line.start))")
        let actions = session.seekToLine(target, now: nowRef())
        apply(actions)
    }

    func jump(by offset: Int) {
        guard !lines.isEmpty else { return }
        pausedRewindTime = nil
        resumedFrom = nil
        Diagnostics.log("jump offset=\(offset)")
        let actions = session.jump(by: offset, now: nowRef())
        apply(actions)
    }

    func setRate(_ value: Float) {
        let normalized = PlaybackRateOptions.normalized(value)
        rate = normalized
        UserDefaults.standard.set(Double(normalized), forKey: "playback.rate")
        player.rate = normalized
    }

    func cycleRate() {
        setRate(PlaybackRateOptions.next(after: rate))
    }

    func toggleMode() {
        mode = mode == .autoPause ? .continuous : .autoPause
        session.setAwaitingReplay(false)
        syncFromSession()
    }

    func toggleEnglish() {
        let next = SubtitleVisibilityPolicy.togglingEnglish(
            SubtitleVisibilityState(english: showEnglish, chinese: showChinese)
        )
        showEnglish = next.english
        showChinese = next.chinese
        subtitlesHidden = false
        resetLearningSubtitleMode()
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
        resetLearningSubtitleMode()
    }

    /// 一键循环学习模式：完整 → 关键词 → 隐藏 → 完整。
    func cycleLearningSubtitle() {
        guard !lines.isEmpty else { return }
        let next = LearningSubtitlePolicy.next(after: learningSubtitleStage)
        switch next {
        case .full:
            resetLearningSubtitleMode()
        case .keywords:
            showEnglish = true
            subtitlesHidden = false
            learningSubtitleStage = .keywords
            learningHintSentence = nil
            learningKeywordHint = ""
            updateLearningKeywordHintIfNeeded()
            prewarmLearningHints()
        case .hidden:
            learningSubtitleStage = .hidden
            learningHintTask?.cancel()
            learningHintTask = nil
        }
    }

    private func resetLearningSubtitleMode() {
        learningHintTask?.cancel()
        learningHintTask = nil
        learningSubtitleStage = .full
        learningKeywordHint = ""
        learningHintSentence = nil
    }

    private func updateLearningKeywordHintIfNeeded() {
        guard learningSubtitleStage == .keywords,
              let sentence = currentLine?.en,
              !sentence.isEmpty else {
            if learningSubtitleStage != .keywords {
                learningHintTask?.cancel()
                learningHintTask = nil
            } else {
                learningHintSentence = nil
                learningKeywordHint = ""
            }
            return
        }
        if learningHintSentence == sentence, !learningKeywordHint.isEmpty {
            return
        }

        learningHintTask?.cancel()
        learningHintSentence = sentence
        let fallback = LearningSubtitleKeywordService.fallbackHint(for: sentence)
        learningKeywordHint = fallback
        learningHintTask = Task { @MainActor [weak self] in
            let enriched = await LearningSubtitleKeywordService.shared.hintAsync(for: sentence)
            guard let self,
                  !Task.isCancelled,
                  self.learningSubtitleStage == .keywords,
                  self.learningHintSentence == sentence else { return }
            if !enriched.isEmpty {
                self.learningKeywordHint = enriched
            }
        }
    }

    private func prewarmLearningHints() {
        guard learningSubtitleStage == .keywords, !lines.isEmpty else { return }
        let indices: [Int] = currentIndex >= 0
            ? [currentIndex + 1].filter { lines.indices.contains($0) }
            : [0]
        let sentences = indices.map { lines[$0].en }.filter { !$0.isEmpty }
        LearningSubtitleKeywordService.shared.prewarm(sentences)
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
        // VLCKit 4：原生字幕改用 textTracks 选择 API。
        if player.textTracks.contains(where: { $0.isSelected }) {
            player.deselectAllTextTracks()
        } else if let track = player.textTracks.first {
            track.isSelected = true
        }
    }

    func restart() {
        resumedFrom = nil
        pausedRewindTime = nil
        let actions = session.seek(to: 0, now: nowRef())
        apply(actions)
        player.play()
        player.rate = rate
        syncFromSession()
        Diagnostics.log("VLC open \(item.title) size=\(item.size)")
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in self?.handleTimeChanged() }
    }

    nonisolated func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        Task { @MainActor [weak self] in self?.handleStateChanged() }
    }

    private func handleTimeChanged() {
        pollTime()
    }

    private func handleStateChanged() {
        isPlaying = player.isPlaying
        if lastLoggedState != player.state {
            lastLoggedState = player.state
            Diagnostics.log("VLC state=\(player.state.rawValue) playing=\(player.isPlaying) time=\(fmt(currentTime))")
        }
        if player.state == .error {
            error = "VLC 播放失败（MKV/编码可能不受支持）"
            Diagnostics.log("VLC error state")
        }
    }

    private func applyInitialSeek(target: Double) {
        guard !restored else { return }
        restored = true
        pendingInitialTarget = nil
        let origin: PlaybackSeekOrigin = item.initialSeekTime != nil
            ? .favorite(lineIndex: -1, start: target)
            : .history(position: target)
        let actions = session.begin(origin, now: nowRef())
        apply(actions)
        Diagnostics.log("initial seek applied target=\(String(format: "%.2f", target)) pending=\(session.pendingNavigationIndex.map(String.init) ?? "-") favorite=\(session.favoriteJumpLineIndex.map(String.init) ?? "-")")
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

    private func prepareASRStateIfNeeded() {
        guard lines.isEmpty else {
            canGenerateASR = false
            noSubtitleDetected = false
            return
        }
        guard item.subtitlePath == nil else {
            canGenerateASR = false
            noSubtitleDetected = false
            if extractionStatus == nil {
                extractionStatus = "源目录字幕读取失败"
            }
            return
        }
        let ext = (item.videoPath as NSString).pathExtension.lowercased()
        guard client != nil, ["mp4", "m4v", "mov"].contains(ext) else {
            canGenerateASR = false
            return
        }
        noSubtitleDetected = true
        if ASRSubtitleGenerator.isSupported {
            canGenerateASR = true
            extractionStatus = "无字幕，可手动生成英文字幕"
        } else {
            canGenerateASR = false
            extractionStatus = "此视频无字幕；自动生成需要 iPadOS 26 或更高版本"
        }
    }

    func startASR() {
        guard canGenerateASR, !asrGenerating, let client else { return }
        if player.isPlaying { player.pause() }
        canGenerateASR = false
        asrGenerating = true
        noSubtitleDetected = true
        extractionStatus = "准备生成英文字幕…"
        Diagnostics.log("asr start path=\(item.videoPath) size=\(item.size)")

        asrTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await ASRSubtitleGenerator.generate(
                    client: client,
                    videoPath: item.videoPath,
                    videoSize: item.size
                ) { [weak self] progress in
                    let message = progress.message
                    await MainActor.run { [weak self] in
                        self?.extractionStatus = message
                    }
                }
                applyExtractedLines(result.lines)
                isASRSubtitle = true
                asrGenerating = false
                canGenerateASR = false
                noSubtitleDetected = false
                asrTask = nil
                if result.sourceSaved, let sourcePath = result.sourcePath {
                    extractionStatus = "已生成 ASR 字幕并保存到 NAS：\((sourcePath as NSString).lastPathComponent)"
                } else {
                    extractionStatus = "已生成，仅本次会话可用（未能写回 NAS）"
                }
                Diagnostics.log(
                    "asr done lines=\(result.lines.count) sourceSaved=\(result.sourceSaved)"
                )
            } catch let error as ASRSubtitleGenerationError {
                asrGenerating = false
                asrTask = nil
                if case .cancelled = error {
                    canGenerateASR = true
                    extractionStatus = "已取消生成字幕"
                } else if case .unsupportedOS = error {
                    canGenerateASR = false
                    extractionStatus = error.localizedDescription
                } else {
                    canGenerateASR = true
                    extractionStatus = error.localizedDescription
                }
                Diagnostics.log("asr failed path=\(item.videoPath) error=\(error.localizedDescription)")
            } catch is CancellationError {
                asrGenerating = false
                asrTask = nil
                canGenerateASR = true
                extractionStatus = "已取消生成字幕"
                Diagnostics.log("asr cancelled path=\(item.videoPath)")
            } catch {
                asrGenerating = false
                asrTask = nil
                canGenerateASR = true
                extractionStatus = "生成字幕失败：\(error.localizedDescription)"
                Diagnostics.log("asr failed path=\(item.videoPath) error=\(error.localizedDescription)")
            }
        }
    }

    func cancelASR() {
        guard asrGenerating else { return }
        extractionStatus = "正在取消生成字幕…"
        asrTask?.cancel()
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
        guard !parsed.isEmpty else { return nil }
        isASRSubtitle = false
        return parsed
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
            let asr = ASRSubtitleBuilder.isASRSubtitlePath(path)
            applyExtractedLines(parsed)
            isASRSubtitle = asr
            extractionStatus = asr ? "已使用 ASR 自动字幕" : "已使用源目录字幕"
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
        FavoriteSentenceStore.shared.reconcile(
            videoPath: item.videoPath,
            lines: lines,
            subtitleOffset: subtitleOffset
        )
        session.load(lines: lines)
        applyCachedTranslations()
        refreshVocabulary()
        player.deselectAllTextTracks()
        let actions = session.tick(time: rawTime(), isPlaying: player.isPlaying, now: nowRef())
        apply(actions)
        syncFromSession()
        updateLearningKeywordHintIfNeeded()
        prewarmLearningHints()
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
                    let grace = session.navigationGraceRemaining.map { String(format: "%.2f", $0) } ?? "-"
                    stressLog("AP_SAMPLE i=\(i) target=\(index) time=\(fmt(rawTime())) index=\(currentIndex) pending=\(pendingDescription()) awaiting=\(awaitingReplay) playing=\(player.isPlaying) grace=\(grace) last=\(fmt(session.lastSubtitleTimeValue ?? 0))")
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
        if let pending = session.pendingNavigationIndex {
            return "\(pending)"
        }
        return "-"
    }

    /// VLCKit 4 会在内嵌字幕轨加载后自动选中它；我们用台本浮层时不能让 native 轨道同时渲染。
    /// 不能只在 applyExtractedLines 调用一次（那时轨道可能还没出现），轮询时发现已选中就取消。
    private func suppressNativeSubtitlesIfNeeded() {
        guard !lines.isEmpty else { return }
        guard player.textTracks.contains(where: { $0.isSelected }) else { return }
        player.deselectAllTextTracks()
        if !loggedNativeSubtitleSuppression {
            loggedNativeSubtitleSuppression = true
            Diagnostics.log("native subtitles deselected (VLCKit4)")
        }
    }

    private func pollTime() {
        guard started else { return }
        suppressNativeSubtitlesIfNeeded()
        // VLCKit 4 的 player.time 是通知/插值缓存，可能落后于实际播放；
        // 自动暂停必须基于原生 libvlc 时钟判断句尾。
        let time: Double
        if let native = nativeTimeSeconds() {
            time = native
        } else {
            let milliseconds = player.time.value?.doubleValue ?? 0
            time = milliseconds / 1000
        }
        guard time.isFinite, time >= 0 else { return }
        if let length = player.media?.length.value?.doubleValue, length > 0 {
            duration = length / 1000
        }
        if awaitingReplay {
            if let locked = pausedRewindTime {
                if abs(currentTime - locked) > 0.001 { currentTime = locked }
                return
            }
            if let locked = pausedAtTime {
                if abs(currentTime - locked) > 0.001 { currentTime = locked }
                return
            }
        } else {
            pausedRewindTime = nil
        }
        // VLCKit 4：时间为 0 / 首帧尚未开始时设置 player.time 可能被随后重置；
        // 等播放时间真正启动 1s 后再应用历史/收藏初始 Seek。
        if !restored, let target = pendingInitialTarget, time > 1.0 {
            // 有外挂字幕时等 lines 加载完再 Seek（收藏回句首/历史 pending 需要句表）；
            // 最多等到 2s，避免无字幕或加载慢时卡住。
            let expectsSidecar = item.subtitlePath != nil || item.localSubtitleURL != nil
            let waitingForLines = expectsSidecar && lines.isEmpty && time < 2.0
            if !waitingForLines {
                applyInitialSeek(target: target)
            }
        }
        let actions = session.tick(time: time, isPlaying: player.isPlaying, now: nowRef())
        apply(actions)
        syncFromSession()
        saveHistory()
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

struct PlayerScreen: View {
    @StateObject private var model: VLCPlayerViewModel
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var shortcutSettings = ShortcutSettings.shared
    @State private var appleTranslationConfig: TranslationSession.Configuration?
    @State private var lookupWord: SubtitleWordLookup?
    @State private var sentenceLearningTarget: AISentenceLearningTarget?
    @State private var showMaskSettings = false
    @AppStorage("hardsubMask.enabled") private var maskEnabled = false
    @AppStorage("hardsubMask.x") private var maskX = 0.04
    @AppStorage("hardsubMask.y") private var maskY = 0.80
    @AppStorage("hardsubMask.w") private var maskWidth = 0.92
    @AppStorage("hardsubMask.h") private var maskHeight = 0.13
    @AppStorage("hardsubMask.opacity") private var maskOpacity = 1.0
    @State private var showTranscript = true
    @AppStorage("player.transcriptWidth") private var transcriptWidth = Double(TranscriptLayoutPolicy.defaultWidth)
    @State private var transcriptPreviewWidth: CGFloat?
    @StateObject private var recorder = RecorderController()
    @StateObject private var recordingFeedback = RecordingFeedbackController()
    @ObservedObject private var favorites = FavoriteSentenceStore.shared
    @State private var recordKeyHeld = false
    @State private var recordingTargetLine: Int?

    private var recordingsByLine: [Int: RecordingItem] {
        Dictionary(
            recorder.recordings.map { ($0.lineIndex, $0) },
            uniquingKeysWith: { first, second in first.date >= second.date ? first : second }
        )
    }

    private var currentRecordingURL: URL? {
        guard model.currentIndex >= 0 else { return nil }
        return recordingsByLine[model.currentIndex]?.url
    }

    private var transcriptPaneWidth: CGFloat {
        TranscriptLayoutPolicy.clamp(CGFloat(transcriptWidth))
    }

    private var transcriptHandleWidth: CGFloat {
        transcriptPreviewWidth ?? transcriptPaneWidth
    }

    init(item: PlaybackItem, settings: SettingsStore, client: SMBClient?) {
        Diagnostics.log("PlayerScreen.init begin \(item.title) path=\(item.videoPath)")
        _model = StateObject(wrappedValue: VLCPlayerViewModel(item: item, client: client))
        self.settings = settings
        Diagnostics.log("PlayerScreen.init done \(item.title)")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        videoPane
                        if showTranscript, !model.lines.isEmpty {
                            Color.clear
                                .frame(width: TranscriptResizeHandle.layoutWidth)
                                .background(Palette.bg)
                            transcriptPane
                                .frame(width: transcriptPaneWidth)
                        }
                    }

                    if showTranscript, !model.lines.isEmpty {
                        TranscriptResizeHandle(
                            committedWidth: $transcriptWidth,
                            previewWidth: $transcriptPreviewWidth
                        )
                        .frame(
                            width: TranscriptResizeHandle.touchWidth,
                            height: geometry.size.height
                        )
                        .position(
                            x: geometry.size.width
                                - transcriptHandleWidth
                                - TranscriptResizeHandle.layoutWidth / 2,
                            y: geometry.size.height / 2
                        )
                    }
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .onReceive(NotificationCenter.default.publisher(for: .smrResumedFromBackground)) { _ in
            if ProcessInfo.processInfo.environment["SMR_REPLAY_ON_RESUME"] == "1", model.awaitingReplay {
                Diagnostics.log("auto replay after resume")
                model.replayCurrent()
            }
        }
        .onChange(of: model.isASRSubtitle) { _, isASR in
            guard isASR, !model.lines.isEmpty else { return }
            // ASR 字幕用于覆盖视频画面里的烧录硬字幕，显示 App 字幕时也要挡住原字幕，避免双层重叠。
            if !maskEnabled { maskEnabled = true }
        }
        .onChange(of: model.subtitlesHidden) { _, hidden in
            guard model.isASRSubtitle, !model.lines.isEmpty else { return }
            // 关闭 App 字幕时确保原硬字幕被遮挡；重新打开时保留挡条，用户可从菜单手动关闭。
            if hidden, !maskEnabled {
                maskEnabled = true
            }
        }
        .onChange(of: model.learningSubtitleStage) { _, stage in
            guard stage == .hidden, model.isASRSubtitle, !model.lines.isEmpty else { return }
            // 学习模式进入“隐藏”时同样盖住画面中烧录的硬字幕。
            if !maskEnabled {
                maskEnabled = true
            }
        }
        .onChange(of: model.currentIndex) { _, _ in
            recordingFeedback.clear()
        }
        .onChange(of: recorder.isRecording) { _, recording in
            if recording { recordingFeedback.clear() }
        }
        .onReceive(recorder.automaticRecordingFeedback) { request in
            Diagnostics.log("record feedback receive line=\(request.lineIndex) file=\(request.recordingURL.lastPathComponent)")
            startRecordingFeedback(
                recordingURL: request.recordingURL,
                lineIndex: request.lineIndex
            )
        }
        .onAppear {
            if let raw = ProcessInfo.processInfo.environment["SMR_DEBUG_CLOSE_PLAYER_AFTER"],
               let seconds = Double(raw), seconds > 0 {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    Diagnostics.log("DEBUG auto close player")
                    dismiss()
                }
            }
        }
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
                    .cycleLearningSubtitle: { model.cycleLearningSubtitle() },
                ],
                onRecordDown: {
                    recordKeyHeld = true
                    startRecording(holdKey: true)
                },
                onRecordUp: {
                    recordKeyHeld = false
                    recorder.stop()
                },
                isActive: !showMaskSettings && lookupWord == nil && sentenceLearningTarget == nil
            )
            .frame(width: 0, height: 0)
        )
        .translationTask(appleTranslationConfig) { session in
            await model.translateWithApple(session)
        }
        .sheet(isPresented: $showMaskSettings) {
            maskSettingsSheet
        }
        .sheet(item: $lookupWord) { lookup in
            WordMeaningSheet(
                word: lookup.word,
                sentence: lookup.sentence,
                sentenceCN: lookup.sentenceCN,
                videoPath: lookup.videoPath
            )
        }
        .sheet(item: $sentenceLearningTarget) { target in
            AISentenceLearningSheet(target: target, settings: settings)
        }
        .task {
            if ProcessInfo.processInfo.environment["SMR_DEBUG_MASK"] == "1" {
                maskEnabled = true
            }
            if ProcessInfo.processInfo.environment["SMR_RESET_MASK"] == "1" {
                UserDefaults.standard.removeObject(forKey: "hardsubMask.enabled")
                maskEnabled = false
            }
            model.start()
            if ProcessInfo.processInfo.environment["SMR_DEBUG_MODE"] == "continuous" {
                model.mode = .continuous
            }
            if let raw = ProcessInfo.processInfo.environment["SMR_DEBUG_JUMP_LINE"], let idx = Int(raw) {
                // 调试：等初始定位/自动暂停后往回跳到指定句，验证跳句不被旧时间清 pending。
                Task { @MainActor [weak model] in
                    try? await Task.sleep(nanoseconds: 9_000_000_000)
                    guard let model, model.lines.indices.contains(idx) else { return }
                    Diagnostics.log("debug jump line=\(idx) from=\(model.currentIndex) time=\(String(format: "%.2f", model.currentTime))")
                    model.seekToLine(model.lines[idx])
                }
            }
            if ProcessInfo.processInfo.environment["SMR_AUTOTRANSLATE"] == "1" {
                appleTranslationConfig = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "en"),
                    target: Locale.Language(identifier: "zh-Hans")
                )
            }
            if let debugWord = ProcessInfo.processInfo.environment["SMR_DEBUG_LOOKUP_WORD"], !debugWord.isEmpty {
                Task { @MainActor in
                    for _ in 0..<50 {
                        if let line = model.lines.first(where: { $0.en.localizedCaseInsensitiveContains(debugWord) }) {
                            Diagnostics.log("debug lookup word=\(debugWord) line=\(line.id)")
                            lookupWord = SubtitleWordLookup(
                                word: debugWord.lowercased(),
                                sentence: line.en,
                                sentenceCN: line.cn,
                                videoPath: model.item.videoPath
                            )
                            return
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }
            if ProcessInfo.processInfo.environment["SMR_DEBUG_AI_LEARN"] == "1" {
                Task { @MainActor in
                    for _ in 0..<100 {
                        if let line = model.currentLine, !line.en.isEmpty {
                            Diagnostics.log("debug ai learn line=\(line.id)")
                            sentenceLearningTarget = AISentenceLearningTarget(
                                sentence: line.en,
                                sentenceCN: line.cn,
                                videoPath: model.item.videoPath,
                                lineIndex: line.id
                            )
                            return
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }
        }
        .onAppear {
            recorder.bind(mediaID: model.item.videoPath)
        }
        .onDisappear {
            model.stop()
            recordingFeedback.clear()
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
        recordingFeedback.clear()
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

    private func checkCurrentRecording() {
        guard let url = currentRecordingURL,
              let line = model.currentLine else { return }
        startRecordingFeedback(recordingURL: url, lineIndex: line.id)
    }

    private func startRecordingFeedback(recordingURL: URL, lineIndex: Int) {
        guard let line = model.lines.first(where: { $0.id == lineIndex }),
              !line.en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Diagnostics.log("record feedback skipped line=\(lineIndex) reason=missing-line")
            return
        }
        let duration = max(0, line.end - line.start)
        Diagnostics.log(
            "record feedback check line=\(lineIndex) duration=\(String(format: "%.2f", duration)) rate=\(String(format: "%.2f", model.rate))"
        )
        recordingFeedback.check(
            recordingURL: recordingURL,
            targetSentence: line.en,
            targetDuration: duration,
            playbackRate: model.rate
        )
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
                        Text(model.asrGenerating ? "正在生成字幕…" : (model.noSubtitleDetected ? "无字幕" : "字幕加载中…"))
                    } else {
                        Text(model.currentLine.map { "第 \($0.id + 1) 句 / 共 \(model.lines.count) 句" } ?? "等待第一句 · \(model.lines.count) 句")
                    }
                    Text("·")
                    Text("VLC 4.0")
                    Text("·")
                    Text(String(format: "%.1fs", model.currentTime))
                    if model.awaitingReplay {
                        Text("· 已暂停，空格重播").foregroundStyle(.orange)
                    }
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
            PlayerHeaderToolbar(
                snapshot: PlayerHeaderToolbarSnapshot(
                    subtitlesHidden: model.subtitlesHidden,
                    linesEmpty: model.lines.isEmpty,
                    learningStageRawValue: model.learningSubtitleStage.rawValue,
                    asrGenerating: model.asrGenerating,
                    canGenerateASR: model.canGenerateASR,
                    translating: model.translating,
                    translationMessage: model.translationMessage,
                    hasCurrentLine: model.currentLine != nil,
                    subtitleOffset: model.subtitleOffset,
                    maskEnabled: maskEnabled,
                    maskOpacity: maskOpacity,
                    modeRawValue: model.mode.rawValue,
                    rate: model.rate
                ),
                onReplayCurrent: { model.replayCurrent() },
                onToggleSubtitles: { model.toggleSubtitles() },
                onCycleLearningSubtitle: { model.cycleLearningSubtitle() },
                onCancelASR: { model.cancelASR() },
                onStartASR: { model.startASR() },
                onAppleTranslation: { startAppleTranslation() },
                onAITranslation: { Task { await model.translateWithAI(settings) } },
                onOpenSentenceLearning: {
                    if let line = model.currentLine {
                        sentenceLearningTarget = AISentenceLearningTarget(
                            sentence: line.en,
                            sentenceCN: line.cn,
                            videoPath: model.item.videoPath,
                            lineIndex: line.id
                        )
                    }
                },
                onAdjustSubtitleOffset: { model.adjustSubtitleOffset($0) },
                onResetSubtitleOffset: { model.resetSubtitleOffset() },
                onToggleMask: { maskEnabled = $0 },
                onOpenMaskSettings: { showMaskSettings = true },
                onResetMask: { resetMask() },
                onSetMode: { model.mode = $0 },
                onSetRate: { model.setRate($0) }
            )
            .equatable()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Palette.bg)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.border).frame(height: 1)
        }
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

            if !model.lines.isEmpty && !model.subtitlesHidden && hasVisibleSubtitleContent {
                subtitleOverlay
                    .padding(.horizontal, 24)
                    .padding(.bottom, 96)
            }

            VStack(alignment: .trailing, spacing: 8) {
                RecordingBar(
                    recorder: recorder,
                    targetLine: recordingTargetLine,
                    currentRecordingURL: currentRecordingURL,
                    isCheckingFeedback: recordingFeedback.isChecking,
                    onCancelFeedback: { recordingFeedback.cancel() }
                ) {
                    startRecording()
                }
                if recordingFeedback.state != .idle && recordingFeedback.state != .checking {
                    RecordingFeedbackCard(
                        state: recordingFeedback.state,
                        onRetry: RecordingSpeechTranscriber.isSupported ? { checkCurrentRecording() } : nil
                    )
                }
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

    private var transcriptPane: some View {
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
            onDeleteRecording: {
                recordingFeedback.clear()
                recorder.delete($0)
            },
            isFavorite: { line in
                favorites.isFavorite(videoPath: model.item.videoPath, start: line.start + model.subtitleOffset)
            },
            onToggleFavorite: { index, line in
                toggleFavorite(line: line, index: index)
            }
        )
    }

    @ViewBuilder
    private var subtitleOverlay: some View {
        if let line = model.currentLine {
            VStack(spacing: 8) {
                if model.showEnglish, !line.en.isEmpty {
                    switch model.learningSubtitleStage {
                    case .full:
                        Text(SubtitleWordTap.attributedText(line.en))
                            .font(.system(size: 30, weight: .medium, design: .serif))
                            .multilineTextAlignment(.center)
                            .tint(.white)
                            .shadow(color: .black.opacity(0.9), radius: 8, y: 2)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                            .environment(\.openURL, OpenURLAction { url in
                                guard let word = SubtitleWordTap.word(from: url) else { return .discarded }
                                lookupWord = SubtitleWordLookup(
                                    word: word,
                                    sentence: line.en,
                                    sentenceCN: line.cn,
                                    videoPath: model.item.videoPath
                                )
                                return .handled
                            })
                    case .keywords:
                        Text(model.learningKeywordHint.isEmpty
                             ? LearningSubtitleKeywordService.fallbackHint(for: line.en)
                             : model.learningKeywordHint)
                            .font(.system(size: 30, weight: .medium, design: .serif))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .shadow(color: .black.opacity(0.9), radius: 8, y: 2)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                    case .hidden:
                        EmptyView()
                    }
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

    private var hasVisibleSubtitleContent: Bool {
        guard let line = model.currentLine else { return false }
        let englishVisible = model.showEnglish
            && model.learningSubtitleStage != .hidden
            && !line.en.isEmpty
        let chineseVisible = model.showChinese && !(line.cn?.isEmpty ?? true)
        return englishVisible || chineseVisible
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

    private func resetMask() {
        maskX = 0.04
        maskY = 0.80
        maskWidth = 0.92
        maskHeight = 0.13
        maskOpacity = 1.0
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
}

private struct PlayerHeaderToolbarSnapshot: Equatable {
    let subtitlesHidden: Bool
    let linesEmpty: Bool
    let learningStageRawValue: String
    let asrGenerating: Bool
    let canGenerateASR: Bool
    let translating: Bool
    let translationMessage: String?
    let hasCurrentLine: Bool
    let subtitleOffset: Double
    let maskEnabled: Bool
    let maskOpacity: Double
    let modeRawValue: String
    let rate: Float
}

/// 顶部工具区只按低频交互状态刷新，避免 VLC 每 0.1 秒的 currentTime 更新打断 Menu 呈现。
@MainActor
private struct PlayerHeaderToolbar: View, Equatable {
    let snapshot: PlayerHeaderToolbarSnapshot
    let onReplayCurrent: () -> Void
    let onToggleSubtitles: () -> Void
    let onCycleLearningSubtitle: () -> Void
    let onCancelASR: () -> Void
    let onStartASR: () -> Void
    let onAppleTranslation: () -> Void
    let onAITranslation: () -> Void
    let onOpenSentenceLearning: () -> Void
    let onAdjustSubtitleOffset: (Double) -> Void
    let onResetSubtitleOffset: () -> Void
    let onToggleMask: (Bool) -> Void
    let onOpenMaskSettings: () -> Void
    let onResetMask: () -> Void
    let onSetMode: (PlaybackMode) -> Void
    let onSetRate: (Float) -> Void

    static func == (lhs: PlayerHeaderToolbar, rhs: PlayerHeaderToolbar) -> Bool {
        lhs.snapshot == rhs.snapshot
    }

    private var learningStage: LearningSubtitleStage {
        LearningSubtitleStage(rawValue: snapshot.learningStageRawValue) ?? .full
    }

    private var mode: PlaybackMode {
        PlaybackMode(rawValue: snapshot.modeRawValue) ?? .autoPause
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            toolbarContent
                .fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) {
                toolbarContent
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(height: 40)
    }

    @ViewBuilder
    private var toolbarContent: some View {
        HStack(spacing: 4) {
            Button(action: onReplayCurrent) {
                Image(systemName: "arrow.counterclockwise")
                    .playerHeaderButtonSurface(minWidth: 34)
            }
            .help("重播当前句")

            Button(action: onToggleSubtitles) {
                Image(systemName: snapshot.subtitlesHidden ? "eye.slash" : "eye")
                    .playerHeaderButtonSurface(minWidth: 34)
            }
            .help("一键关字幕")

            Button(action: onCycleLearningSubtitle) {
                Label(learningStage.buttonTitle, systemImage: learningStage.iconName)
                    .font(.caption2.weight(.medium))
                    .playerHeaderButtonSurface(minWidth: 42)
            }
            .disabled(snapshot.linesEmpty)
            .help("学习：关键词 → 隐藏 → 完整")

            if snapshot.asrGenerating {
                Button(action: onCancelASR) {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("取消生成").font(.caption)
                    }
                    .playerHeaderButtonSurface()
                }
                .help("取消生成英文字幕")
            } else if snapshot.canGenerateASR {
                Button(action: onStartASR) {
                    Label("生成字幕", systemImage: "captions.bubble")
                        .font(.caption)
                        .playerHeaderButtonSurface()
                }
                .help("使用 Apple 端侧 ASR 生成英文字幕")
            }

            Menu {
                Button("Apple 本地翻译", action: onAppleTranslation)
                Button("AI 翻译", action: onAITranslation)
                if let message = snapshot.translationMessage {
                    Text(message)
                }
            } label: {
                HStack(spacing: 4) {
                    if snapshot.translating {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "character.bubble")
                    }
                    Text("翻译").font(.caption)
                }
                .playerHeaderButtonSurface()
            }
            .disabled(snapshot.translating)

            Button(action: onOpenSentenceLearning) {
                Label("AI 精读", systemImage: "sparkles")
                    .font(.caption)
                    .playerHeaderButtonSurface()
            }
            .disabled(!snapshot.hasCurrentLine)

            Menu {
                Button("字幕提前 0.2s") { onAdjustSubtitleOffset(-0.2) }
                Button("字幕延后 0.2s") { onAdjustSubtitleOffset(0.2) }
                Button("恢复同步", action: onResetSubtitleOffset)
                Text(String(format: "当前偏移 %+.1fs", snapshot.subtitleOffset))
            } label: {
                Text(String(format: "同步%+.1fs", snapshot.subtitleOffset))
                    .font(.caption.monospacedDigit())
                    .playerHeaderButtonSurface()
            }

            Menu {
                Toggle(
                    "显示遮挡条",
                    isOn: Binding(
                        get: { snapshot.maskEnabled },
                        set: { onToggleMask($0) }
                    )
                )
                Button("透明度 \(Int(snapshot.maskOpacity * 100))%…", action: onOpenMaskSettings)
                Button("重置挡条位置", action: onResetMask)
            } label: {
                Label("挡条", systemImage: "rectangle.dashed")
                    .font(.caption)
                    .playerHeaderButtonSurface()
            }

            Menu {
                ForEach(PlaybackMode.allCases, id: \.self) { item in
                    Button {
                        onSetMode(item)
                    } label: {
                        if mode == item {
                            Label(item.title, systemImage: "checkmark")
                        } else {
                            Label(item.title, systemImage: item.icon)
                        }
                    }
                }
            } label: {
                Label(mode.title, systemImage: mode.icon)
                    .font(.caption)
                    .playerHeaderButtonSurface()
            }

            Menu {
                ForEach(PlaybackRateOptions.rates, id: \.self) { value in
                    Button {
                        onSetRate(value)
                    } label: {
                        if abs(snapshot.rate - value) < 0.01 {
                            Label(rateLabel(Double(value)), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(Double(value)))
                        }
                    }
                }
            } label: {
                Text(rateLabel(Double(snapshot.rate)))
                    .font(.caption.monospacedDigit())
                    .playerHeaderButtonSurface(minWidth: 44)
            }
        }
    }

    private func rateLabel(_ rate: Double) -> String {
        if abs(rate - 1.0) < 0.01 { return "1×" }
        return String(format: "%.2g×", rate)
    }
}

private struct TranscriptResizeHandle: View {
    static let layoutWidth: CGFloat = 8
    static let touchWidth: CGFloat = 28

    @Binding var committedWidth: Double
    @Binding var previewWidth: CGFloat?
    @State private var dragStartWidth: CGFloat?

    private var resolvedWidth: CGFloat {
        previewWidth ?? TranscriptLayoutPolicy.clamp(CGFloat(committedWidth))
    }

    private var isDragging: Bool {
        previewWidth != nil
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(isDragging ? Palette.coral.opacity(0.55) : Palette.border.opacity(0.75))
                .frame(width: 1)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(isDragging ? Palette.coral : Palette.muted)
                .frame(width: 16, height: 30)
                .background(
                    isDragging ? Palette.coralSoft : Palette.card,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(isDragging ? Palette.coral : Palette.border, lineWidth: 1)
                )
                .shadow(color: Palette.shadow.opacity(isDragging ? 0.14 : 0.05), radius: 2, y: 1)
        }
        .frame(width: Self.touchWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil { dragStartWidth = resolvedWidth }
                    let start = dragStartWidth ?? resolvedWidth
                    let proposed = start - value.translation.width
                    previewWidth = TranscriptLayoutPolicy.clamp(proposed)
                }
                .onEnded { _ in
                    if let previewWidth {
                        committedWidth = Double(previewWidth)
                    }
                    previewWidth = nil
                    dragStartWidth = nil
                }
        )
        .onTapGesture(count: 2) {
            previewWidth = nil
            committedWidth = Double(TranscriptLayoutPolicy.defaultWidth)
        }
        .help("左右拖动调整台本宽度；双击恢复 \(Int(TranscriptLayoutPolicy.defaultWidth))pt")
        .accessibilityLabel("调整台本宽度")
        .accessibilityValue("\(Int(resolvedWidth))pt")
    }
}

private extension View {
    func playerHeaderButtonSurface(minWidth: CGFloat = 0) -> some View {
        padding(.horizontal, 6)
            .frame(minWidth: minWidth, minHeight: 32)
            .background(Palette.bg, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Palette.border, lineWidth: 1)
            )
            .padding(.vertical, 3)
            .contentShape(Rectangle())
    }
}
