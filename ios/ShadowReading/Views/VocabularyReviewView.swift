import SwiftUI
import AVFoundation
import Translation

/// 朗读口音：美音 / 英音（系统 TTS，AVSpeechSynthesisVoice）。
enum SpeechAccent: String, CaseIterable, Identifiable {
    case us = "en-US"
    case uk = "en-GB"

    var id: String { rawValue }
    var title: String { self == .us ? "美音" : "英音" }
}

@MainActor
final class VocabularySpeaker: ObservableObject {
    /// 全局共享：AVSpeechSynthesizer 的首次发音要付出引擎初始化 + 音色加载的冷启动延迟，
    /// 每个词卡都新建一个实例会让「第一次点喇叭」每次都卡一下。
    static let shared = VocabularySpeaker()

    private let synthesizer = AVSpeechSynthesizer()
    private var lastPrewarm: Date?
    private static var voiceCache: [SpeechAccent: AVSpeechSynthesisVoice] = [:]

    /// 两种口音统一用同一种性别，避免美音女声 + 英音男声听起来像两个人。
    static let preferredGender: AVSpeechSynthesisVoiceGender = .female

    static func voice(for accent: SpeechAccent) -> AVSpeechSynthesisVoice? {
        if let cached = voiceCache[accent] { return cached }
        let sameLanguage = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == accent.rawValue }
        let sameGender = sameLanguage.filter { $0.gender == preferredGender }
        let resolved = bestQuality(sameGender)
            ?? bestQuality(sameLanguage)
            ?? AVSpeechSynthesisVoice(language: accent.rawValue)
        if let resolved { voiceCache[accent] = resolved }
        return resolved
    }

    private static func bestQuality(_ voices: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        voices.max { $0.quality.rawValue < $1.quality.rawValue }
    }

    /// 诊断用：当前两种口音实际选中的音色。
    static func describeVoices() -> String {
        SpeechAccent.allCases.map { accent in
            let voice = voice(for: accent)
            let gender: String
            switch voice?.gender {
            case .female: gender = "f"
            case .male: gender = "m"
            default: gender = "?"
            }
            return "\(accent.rawValue)=\(voice?.name ?? "-")(\(gender))"
        }.joined(separator: " ")
    }

    /// 预热：用静音朗读把两种音色的语音引擎提前加载好（引擎闲置一会儿会重新变冷）。
    /// 正在朗读时跳过，避免打断用户正在听的发音。
    func prewarm() {
        guard !synthesizer.isSpeaking, !synthesizer.isPaused else { return }
        if let lastPrewarm, Date().timeIntervalSince(lastPrewarm) < 5 { return }
        lastPrewarm = Date()
        ensureSession()
        for accent in SpeechAccent.allCases {
            let utterance = AVSpeechUtterance(string: " ")
            utterance.voice = Self.voice(for: accent)
            utterance.volume = 0
            utterance.rate = 0.45
            synthesizer.speak(utterance)
        }
        Diagnostics.log("speech prewarm")
    }

    /// 确保音频会话已激活：首次发音前若会话未激活，要现场激活，开头一小段会被吞掉/卡一下。
    private func ensureSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category.rawValue != AVAudioSession.Category.playback.rawValue {
            try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        }
        try? session.setActive(true)
    }

    func speak(_ text: String, accent: SpeechAccent = .us) {
        ensureSession()
        let utterance = AVSpeechUtterance(string: text)
        let voice = Self.voice(for: accent)
        utterance.voice = voice
        utterance.rate = 0.45
        // 留一点前导静音，让语音引擎/音频管线先就绪再出声。
        utterance.preUtteranceDelay = 0.08
        Diagnostics.log("speak word=\(text) accent=\(accent.rawValue) voice=\(voice?.name ?? "-") speaking=\(synthesizer.isSpeaking)")
        if synthesizer.isSpeaking || synthesizer.isPaused {
            // stopSpeaking(.immediate) 异步生效，紧接着 speak 会被吞掉或发音中途停顿一拍；
            // 先停，等一拍再读。
            synthesizer.stopSpeaking(at: .immediate)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 80_000_000)
                self?.synthesizer.speak(utterance)
            }
        } else {
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}

/// 四档 SRS 复习：忘记会在本轮重新出现；模糊/认识/熟练按难度安排下次到期。
struct ReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [GlobalVocabEntry]
    @State private var revealed = false
    @State private var finished = false
    @State private var answered = 0
    @State private var againCount = 0
    @State private var remainingDue = 0
    @State private var wordTranslation: String?
    @State private var wordTranslationIsOffline = false
    @State private var wordPhonetic: String?
    @State private var translationError: String?
    @State private var translating = false
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var selected: GlobalVocabEntry?
    @State private var autoSpeak = true
    @State private var autoGraded = false
    @StateObject private var speaker = VocabularySpeaker.shared

    init(entries: [GlobalVocabEntry]) {
        self._queue = State(initialValue: entries)
    }

    private var current: GlobalVocabEntry? { queue.first }

    var body: some View {
        NavigationStack {
            Group {
                if finished {
                    summaryView
                } else if let current {
                    cardView(current)
                } else {
                    emptyView
                }
            }
            .navigationTitle("词汇复习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .translationTask(translationConfig) { session in
                await translateWord(session)
            }
            .sheet(item: $selected) { entry in
                WordMeaningSheet(entry: vocabEntry(entry), videoPath: entry.videoPath)
            }
            .onAppear {
                if !finished, let current { prepare(current) }
                if ProcessInfo.processInfo.environment["SMR_DEBUG_VOCAB_REVEAL"] == "1" {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        if let first = queue.first { reveal(first) }
                    }
                }
                if let raw = ProcessInfo.processInfo.environment["SMR_DEBUG_VOCAB_AUTOGRADE"],
                   let grade = VocabReviewGrade(rawValue: Int(raw) ?? -1), !autoGraded {
                    autoGraded = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard let first = queue.first else { return }
                        if !revealed { reveal(first) }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        answer(grade)
                    }
                }
            }
            .onDisappear { speaker.stop() }
        }
    }

    private func cardView(_ entry: GlobalVocabEntry) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    HStack {
                        Text("本轮 \(answered + queue.count) 个")
                        Spacer()
                        Text("已完成 \(answered)")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ProgressView(value: Double(answered), total: Double(max(answered + queue.count, 1)))
                        .tint(.orange)
                }

                Text(entry.word)
                    .font(.system(size: 46, weight: .bold, design: .serif))
                    .textSelection(.enabled)
                    .padding(.top, 16)

                HStack(spacing: 12) {
                    Button {
                        speaker.speak(entry.word)
                    } label: {
                        Label("听发音", systemImage: "speaker.wave.2.fill")
                    }
                    .buttonStyle(.bordered)
                    Toggle("自动朗读", isOn: $autoSpeak)
                        .font(.caption)
                }

                Text(entry.videoTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                GroupBox("字幕原句") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.sentence)
                            .font(.system(size: 19, design: .serif))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if revealed, let cn = entry.sentenceCN, !cn.isEmpty {
                            Text(cn)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !revealed {
                    Button("显示答案") {
                        reveal(entry)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                } else {
                    GroupBox("这个词的中文含义") {
                        VStack(alignment: .leading, spacing: 8) {
                            if let wordPhonetic, !wordPhonetic.isEmpty {
                                Text("/\(wordPhonetic)/")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if translating {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("翻译中…").font(.callout)
                                }
                            } else if let wordTranslation, !wordTranslation.isEmpty {
                                Text(wordTranslation)
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                if wordTranslationIsOffline {
                                    Text("来源：离线词典")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            } else if let translationError {
                                Text(translationError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            } else {
                                Text("暂无本地翻译").foregroundStyle(.secondary)
                            }
                            HStack {
                                if !wordTranslationIsOffline {
                                    Button("重新翻译") { startTranslation(entry) }
                                        .font(.caption)
                                }
                                Spacer()
                                Button("查看完整词卡") { selected = entry }
                                    .font(.caption)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 8) {
                        gradeButton(.again, tint: .red)
                        gradeButton(.hard, tint: .orange)
                        gradeButton(.good, tint: .green)
                        gradeButton(.easy, tint: .blue)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
        }
        .background(Palette.bg.ignoresSafeArea())
    }

    private func gradeButton(_ grade: VocabReviewGrade, tint: Color) -> some View {
        Button {
            answer(grade)
        } label: {
            Text(grade.title)
                .font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }

    private var summaryView: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(.orange)
            Text("本轮复习完成")
                .font(.title2.bold())
            HStack(spacing: 26) {
                summaryStat("复习", "\(answered)")
                summaryStat("记住", "\(max(0, answered - againCount))")
                summaryStat("忘记", "\(againCount)")
            }
            Text("当前还有 \(remainingDue) 个词到期")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                if remainingDue > 0 {
                    Button("再来一轮") { startAnotherRound() }
                        .buttonStyle(.bordered)
                }
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
            }
        }
        .padding(30)
    }

    private func summaryStat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title.bold())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var emptyView: some View {
        ContentUnavailableView(
            "今天没有到期词汇",
            systemImage: "checkmark.seal",
            description: Text("继续看视频积累词汇吧。")
        )
    }

    private func prepare(_ entry: GlobalVocabEntry) {
        revealed = false
        wordTranslation = nil
        wordTranslationIsOffline = false
        wordPhonetic = nil
        translationError = nil
        translating = false
        translationConfig = nil
        if autoSpeak { speaker.speak(entry.word) }
    }

    private func reveal(_ entry: GlobalVocabEntry) {
        guard !revealed else { return }
        revealed = true
        startTranslation(entry)
    }

    private func startTranslation(_ entry: GlobalVocabEntry) {
        translationError = nil
        if let local = OfflineDictionaryService.shared.lookup(entry.word),
           !local.translation.isEmpty {
            wordTranslation = local.translation
            wordTranslationIsOffline = true
            let isExternalFormMatch = local.matchedForm.map {
                $0.localizedCaseInsensitiveCompare(local.word) != .orderedSame
            } ?? false
            wordPhonetic = isExternalFormMatch ? nil : local.phonetic
            translating = false
            translationConfig = nil
            diagnosing("offline word=\(entry.word) word=\(local.word)")
            return
        }

        wordTranslationIsOffline = false
        wordPhonetic = nil
        translating = true
        wordTranslation = nil
        if let cached = TranslationCache.shared.get(
            videoPath: entry.videoPath,
            provider: "apple-word",
            target: "zh-Hans",
            source: entry.word
        ) {
            wordTranslation = cached
            translating = false
            return
        }
        translationConfig = TranslationSession.Configuration(
            source: Locale.Language(identifier: "en"),
            target: Locale.Language(identifier: "zh-Hans")
        )
    }

    private func translateWord(_ session: TranslationSession) async {
        guard let entry = current else { return }
        do {
            try await session.prepareTranslation()
            let response = try await session.translate(entry.word)
            wordTranslation = response.targetText
            wordTranslationIsOffline = false
            wordPhonetic = nil
            TranslationCache.shared.set(
                videoPath: entry.videoPath,
                provider: "apple-word",
                target: "zh-Hans",
                source: entry.word,
                translation: response.targetText
            )
            diagnosing("translated word=\(entry.word)")
        } catch {
            translationError = "翻译失败：\(error.localizedDescription)"
        }
        translating = false
    }

    private func answer(_ grade: VocabReviewGrade) {
        guard let entry = queue.first else { return }
        let outcome = VocabularyStore.shared.recordReview(word: entry.word, grade: grade)
        Diagnostics.log("vocab review answer word=\(entry.word) grade=\(grade.rawValue) interval=\(outcome?.intervalDays ?? -1)")
        answered += 1
        if grade == .again { againCount += 1 }
        queue.removeFirst()
        if grade == .again { queue.append(entry) }
        if queue.isEmpty {
            remainingDue = VocabularyStore.shared.reviewStats().due
            finished = true
            speaker.stop()
        } else if let next = queue.first {
            prepare(next)
        }
    }

    private func startAnotherRound() {
        queue = VocabularyStore.shared.reviewQueue()
        answered = 0
        againCount = 0
        remainingDue = 0
        finished = false
        if let first = queue.first { prepare(first) }
    }

    private func vocabEntry(_ entry: GlobalVocabEntry) -> VocabEntry {
        VocabEntry(
            id: entry.word,
            word: entry.word,
            firstLineIndex: entry.lineIndex,
            count: entry.count,
            time: entry.time,
            sentence: entry.sentence,
            sentenceCN: entry.sentenceCN
        )
    }

    private func diagnosing(_ message: String) {
        Diagnostics.log("vocab review \(message)")
    }
}
