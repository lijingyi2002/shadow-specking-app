import SwiftUI
import Translation

struct VocabularySheet: View {
    let entries: [VocabEntry]
    let videoPath: String
    @Environment(\.dismiss) private var dismiss
    @State private var selected: VocabEntry?
    @State private var query = ""

    private var filtered: [VocabEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.word.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { entry in
                Button {
                    selected = entry
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.word)
                                .font(.headline)
                            Spacer()
                            Text("\(entry.count) 次")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(formatTime(entry.time))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.sentence)
                            .font(.system(size: 14, design: .serif))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if let cn = entry.sentenceCN, !cn.isEmpty {
                            Text(cn)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: "搜索词汇")
            .navigationTitle("词汇 · \(entries.count) 个")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("还没有词汇", systemImage: "text.book.closed", description: Text("字幕加载后会自动抽取。"))
                }
            }
        }
        .sheet(item: $selected) { entry in
            WordMeaningSheet(entry: entry, videoPath: videoPath)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct WordMeaningSheet: View {
    let word: String
    let count: Int?
    let time: Double?
    let sentence: String
    let sentenceCN: String?
    let videoPath: String
    @Environment(\.dismiss) private var dismiss
    @State private var translation: String?
    @State private var sentenceTranslation: String?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var senses: [DictionarySense] = []
    @State private var dictionaryLoading = false
    @State private var config: TranslationSession.Configuration?
    @StateObject private var speaker = VocabularySpeaker.shared

    init(entry: VocabEntry, videoPath: String) {
        self.word = entry.word
        self.count = entry.count
        self.time = entry.time
        self.sentence = entry.sentence
        self.sentenceCN = entry.sentenceCN
        self.videoPath = videoPath
    }

    init(word: String, sentence: String, sentenceCN: String?, videoPath: String) {
        self.word = word
        self.count = nil
        self.time = nil
        self.sentence = sentence
        self.sentenceCN = sentenceCN
        self.videoPath = videoPath
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        Text(word)
                            .font(.system(size: 34, weight: .bold, design: .serif))
                        accentButton(.us)
                        accentButton(.uk)
                    }
                    HStack(spacing: 12) {
                        if let count {
                            Label("出现 \(count) 次", systemImage: "repeat")
                        }
                        if let time {
                            Text(formatTime(time))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    GroupBox("字幕原句") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(sentence)
                                .font(.system(size: 18, design: .serif))
                            if let cn = sentenceTranslation ?? sentenceCN, !cn.isEmpty {
                                Text(cn).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("这个词的中文含义") {
                        VStack(alignment: .leading, spacing: 10) {
                            if isLoading {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("本地翻译中…")
                                }
                            } else if let translation {
                                Text(translation)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.orange)
                            } else if let errorMessage {
                                Text(errorMessage).font(.caption).foregroundStyle(.red)
                            } else {
                                Text("尚未翻译").foregroundStyle(.secondary)
                            }
                            Button(translation == nil ? "翻译" : "重新翻译") {
                                startTranslation()
                            }
                            .buttonStyle(.bordered)
                            .disabled(isLoading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("英文释义 / 词性") {
                        VStack(alignment: .leading, spacing: 10) {
                            if dictionaryLoading {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("查词典中…")
                                }
                            } else if senses.isEmpty {
                                Text("暂无英文释义（需要网络）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(senses) { sense in
                                    VStack(alignment: .leading, spacing: 4) {
                                        if !sense.partOfSpeech.isEmpty {
                                            Text(sense.partOfSpeech)
                                                .font(.caption2.bold())
                                                .foregroundStyle(.orange)
                                        }
                                        Text(sense.definition).font(.callout)
                                        if let example = sense.example, !example.isEmpty {
                                            Text(example)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text("提示：单词含义会脱离语境；请结合上面的字幕原句理解。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("词汇释义")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .translationTask(config) { session in
                await translate(session)
            }
            .task {
                Diagnostics.log("word lookup sheet word=\(word)")
                Diagnostics.log("word voices \(VocabularySpeaker.describeVoices())")
                speaker.prewarm()
                dictionaryLoading = true
                senses = await DictionaryService.lookup(word)
                dictionaryLoading = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func accentButton(_ accent: SpeechAccent) -> some View {
        Button {
            speaker.speak(word, accent: accent)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "speaker.wave.2.fill")
                Text(accent.title).font(.caption.weight(.semibold))
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accent.title)朗读")
    }

    private func startTranslation() {
        guard !isLoading else { return }
        var needsConfig = false
        if let cached = TranslationCache.shared.get(
            videoPath: videoPath,
            provider: "apple-word",
            target: "zh-Hans",
            source: word
        ) {
            translation = cached
        } else {
            needsConfig = true
        }
        if (sentenceTranslation ?? sentenceCN)?.isEmpty != false, !sentence.isEmpty {
            if let cached = TranslationCache.shared.get(
                videoPath: videoPath,
                provider: "apple",
                target: "zh-Hans",
                source: sentence
            ) {
                sentenceTranslation = cached
                persistSentenceCN(cached)
            } else {
                needsConfig = true
            }
        }
        if needsConfig {
            config = TranslationSession.Configuration(
                source: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: "zh-Hans")
            )
        }
    }

    private func translate(_ session: TranslationSession) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let needWord = translation == nil
        let needSentence = (sentenceTranslation ?? sentenceCN)?.isEmpty != false && !sentence.isEmpty
        var wordFailed: Error?
        do {
            try await session.prepareTranslation()
            if needWord {
                let response = try await session.translate(word)
                translation = response.targetText
                Diagnostics.log("word translation ok word=\(word) result=\(response.targetText)")
                TranslationCache.shared.set(
                    videoPath: videoPath,
                    provider: "apple-word",
                    target: "zh-Hans",
                    source: word,
                    translation: response.targetText
                )
            }
        } catch {
            wordFailed = error
        }
        // 原句单独翻：句子可能包含符号/太长而失败，不能连累单词翻译。
        if needSentence {
            do {
                let response = try await session.translate(sentence)
                let text = response.targetText
                sentenceTranslation = text
                Diagnostics.log("sentence translation ok word=\(word) chars=\(text.count)")
                TranslationCache.shared.set(
                    videoPath: videoPath,
                    provider: "apple",
                    target: "zh-Hans",
                    source: sentence,
                    translation: text
                )
                persistSentenceCN(text)
            } catch {
                Diagnostics.log("sentence translation failed word=\(word) error=\(error.localizedDescription)")
            }
        }
        if let wordFailed {
            errorMessage = "翻译失败：\(wordFailed.localizedDescription)"
            Diagnostics.log("word translation failed word=\(word) error=\(wordFailed.localizedDescription)")
        }
    }

    /// 把翻译出的原句中文写回词汇库，下次打开不需要再翻。
    private func persistSentenceCN(_ text: String) {
        VocabularyStore.shared.updateSentenceCNs([(word: word, videoPath: videoPath, sentenceCN: text)])
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
