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
    @State private var offlineEntry: OfflineDictionaryEntry?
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
                    if let phonetic = offlineEntry?.phonetic, !phonetic.isEmpty {
                        Text(isInflectedLookup ? "原形音标 /\(phonetic)/" : "/\(phonetic)/")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let entry = offlineEntry, let relation = inflectionRelationText(for: entry) {
                        Label(relation, systemImage: "arrow.turn.up.left")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    HStack(spacing: 12) {
                        if let count {
                            Label("出现 \(count) 次", systemImage: "repeat")
                        }
                        if let time {
                            Text(formatTime(time))
                        }
                        if offlineEntry != nil {
                            Label("离线词典", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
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
                            if let translation, !translation.isEmpty {
                                Text(translation)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let local = offlineEntry, !local.translation.isEmpty {
                                    Text("来源：离线词典")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            } else if isLoading {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("翻译中…")
                                }
                            } else if let errorMessage {
                                Text(errorMessage).font(.caption).foregroundStyle(.red)
                            } else {
                                Text("尚未翻译").foregroundStyle(.secondary)
                            }
                            if isLoading, translation != nil {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("原句翻译中…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if shouldShowTranslationButton {
                                Button(translationButtonTitle) {
                                    startTranslation()
                                }
                                .buttonStyle(.bordered)
                                .disabled(isLoading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let entry = offlineEntry, entry.hasMetadata {
                        GroupBox("词频与考试标签") {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 94), spacing: 8, alignment: .leading)],
                                alignment: .leading,
                                spacing: 8
                            ) {
                                if entry.collinsStars > 0 {
                                    metadataBadge("Collins \(String(repeating: "★", count: entry.collinsStars))")
                                }
                                if entry.isOxford3000 {
                                    metadataBadge("Oxford 3000")
                                }
                                ForEach(entry.examTagLabels, id: \.self) { tag in
                                    metadataBadge(tag)
                                }
                                if let rank = entry.bncRank {
                                    metadataBadge("BNC #\(rank)")
                                }
                                if let rank = entry.modernFrequencyRank {
                                    metadataBadge("现代语料 #\(rank)")
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    GroupBox(offlineEntry == nil ? "英文释义 / 词性（在线回退）" : "英文释义 / 词性（离线词典）") {
                        VStack(alignment: .leading, spacing: 10) {
                            if dictionaryLoading {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("查词典中…")
                                }
                            } else if let entry = offlineEntry {
                                if entry.definitions.isEmpty {
                                    Text("离线词条未收录英文释义。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(entry.definitions) { definition in
                                        VStack(alignment: .leading, spacing: 4) {
                                            if !definition.partOfSpeech.isEmpty {
                                                Text(definition.partOfSpeech)
                                                    .font(.caption2.bold())
                                                    .foregroundStyle(.orange)
                                            }
                                            Text(definition.text).font(.callout)
                                        }
                                    }
                                }
                            } else if senses.isEmpty {
                                Text("本地词典未收录，在线词典暂无英文释义。")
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

                    if let inflections = offlineEntry?.inflections, !inflections.isEmpty {
                        GroupBox("词形变化") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(inflections) { inflection in
                                    Text(inflection.displayText)
                                        .font(.callout)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if let examples = offlineEntry?.examples, !examples.isEmpty {
                        GroupBox("更多例句") {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(examples) { example in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(example.sentence)
                                            .font(.system(size: 17, design: .serif))
                                            .fixedSize(horizontal: false, vertical: true)
                                        if let translation = example.translation, !translation.isEmpty {
                                            Text(translation)
                                                .font(.callout)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        HStack(alignment: .top, spacing: 4) {
                                            Image(systemName: "book.closed")
                                            Text(example.source)
                                            if let attribution = example.attribution, !attribution.isEmpty {
                                                Text("· \(attribution)")
                                                    .lineLimit(2)
                                            }
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Text("提示：单词含义会脱离语境；请结合上面的字幕原句理解。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if offlineEntry != nil {
                        Text("离线词库：ECDICT (MIT) · Open English WordNet (CC BY 4.0) · Tatoeba (CC BY 2.0 FR)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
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
                let result = await DictionaryService.lookup(word)
                offlineEntry = result.offline
                senses = result.onlineSenses
                if let local = result.offline, !local.translation.isEmpty {
                    translation = local.translation
                }
                dictionaryLoading = false
                let sourceName: String
                switch result.source {
                case .offline: sourceName = "offline"
                case .online: sourceName = "online"
                case .none: sourceName = "none"
                }
                Diagnostics.log("word lookup complete word=\(word) source=\(sourceName) senses=\(result.onlineSenses.count)")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var sentenceNeedsTranslation: Bool {
        (sentenceTranslation ?? sentenceCN)?.isEmpty != false && !sentence.isEmpty
    }

    private var isInflectedLookup: Bool {
        guard let entry = offlineEntry, let matched = entry.matchedForm else { return false }
        return matched.localizedCaseInsensitiveCompare(entry.word) != .orderedSame
    }

    private var shouldShowTranslationButton: Bool {
        translation == nil || sentenceNeedsTranslation
    }

    private var translationButtonTitle: String {
        if translation == nil {
            return sentenceNeedsTranslation ? "翻译单词与原句" : "翻译单词"
        }
        return sentenceNeedsTranslation ? "翻译原句" : "重新翻译"
    }

    private func metadataBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }

    private func inflectionRelationText(for entry: OfflineDictionaryEntry) -> String? {
        guard let matched = entry.matchedForm else { return nil }
        let sameHeadword = matched.localizedCaseInsensitiveCompare(entry.word) == .orderedSame
        let baseWord = sameHeadword ? entry.lemma : entry.displayWord
        guard baseWord.localizedCaseInsensitiveCompare(matched) != .orderedSame else { return nil }
        let form = entry.matchedFormLabel.map { "（\($0)）" } ?? ""
        return "\(matched) 的原形：\(baseWord)\(form)"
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
        if translation == nil {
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
        }
        if sentenceNeedsTranslation {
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
        let needSentence = sentenceNeedsTranslation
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
