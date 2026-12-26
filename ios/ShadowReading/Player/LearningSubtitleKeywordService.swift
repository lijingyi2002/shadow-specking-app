import Foundation

/// 把离线词典的词性/词频接到学习关键词提取器，并按整句缓存结果。
///
/// 查询全部在后台串行队列完成，不写 Documents，不修改词典数据库。
final class LearningSubtitleKeywordService: @unchecked Sendable {
    static let shared = LearningSubtitleKeywordService()

    private let dictionary: OfflineDictionaryService
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.learning-keywords", qos: .utility)
    private let cacheLimit = 256
    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []

    init(dictionary: OfflineDictionaryService = .shared) {
        self.dictionary = dictionary
    }

    static func fallbackHint(for sentence: String) -> String {
        LearningKeywordExtractor.hint(for: sentence) { _ in nil }
    }

    func cachedHint(for sentence: String) -> String? {
        queue.sync { cache[sentence] }
    }

    func metadata(for token: String) -> LearningKeywordMetadata? {
        Self.metadata(for: token, dictionary: dictionary)
    }

    func hintAsync(for sentence: String) async -> String {
        guard !sentence.isEmpty else { return "" }
        if let cached = cachedHint(for: sentence) { return cached }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: computeAndRemember(sentence))
            }
        }
    }

    func prewarm(_ sentences: [String]) {
        let pending = sentences.filter { !$0.isEmpty }
        guard !pending.isEmpty else { return }
        queue.async { [weak self] in
            guard let self else { return }
            for sentence in pending where self.cache[sentence] == nil {
                _ = self.computeAndRemember(sentence)
            }
        }
    }

    private func computeAndRemember(_ sentence: String) -> String {
        if let cached = cache[sentence] { return cached }
        let hint = LearningKeywordExtractor.hint(for: sentence) { [dictionary = self.dictionary] token in
            Self.metadata(for: token, dictionary: dictionary)
        }
        if cache[sentence] == nil {
            if cacheOrder.count >= cacheLimit {
                let evicted = cacheOrder.removeFirst()
                cache.removeValue(forKey: evicted)
            }
            cacheOrder.append(sentence)
        }
        cache[sentence] = hint
        return hint
    }

    private static func metadata(
        for token: String,
        dictionary: OfflineDictionaryService
    ) -> LearningKeywordMetadata? {
        guard let entry = dictionary.lookup(token) else { return nil }
        var partOfSpeech = Set<LearningContentPOS>()
        var primaryPartOfSpeech: LearningContentPOS?
        func add(_ pos: LearningContentPOS) {
            partOfSpeech.insert(pos)
            if primaryPartOfSpeech == nil {
                primaryPartOfSpeech = pos
            }
        }
        for definition in entry.definitions {
            if let pos = mapPOS(definition.partOfSpeech) {
                add(pos)
            }
        }
        for line in entry.translation.split(whereSeparator: { $0.isNewline }) {
            let prefix = line.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            if let pos = mapPOS(prefix) {
                add(pos)
            }
        }
        let ranks = [entry.modernFrequencyRank, entry.bncRank]
            .compactMap { $0 }
            .filter { $0 > 0 }
        return LearningKeywordMetadata(
            partOfSpeech: partOfSpeech,
            frequencyRank: ranks.min(),
            primaryPartOfSpeech: primaryPartOfSpeech
        )
    }

    private static func mapPOS(_ raw: String) -> LearningContentPOS? {
        let cleaned = raw
            .lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        switch cleaned {
        case "n", "noun": return .noun
        case "v", "vt", "vi", "verb": return .verb
        case "a", "s", "adj", "adjective": return .adjective
        case "r", "ad", "adv", "adverb": return .adverb
        default: return nil
        }
    }
}
