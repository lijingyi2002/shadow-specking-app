import Foundation

/// 英文字幕学习模式：正常完整字幕 → 关键词提示 → 隐藏 → 回到完整。
enum LearningSubtitleStage: String, CaseIterable, Equatable {
    case full
    case keywords
    case hidden

    var buttonTitle: String {
        switch self {
        case .full: return "开始学习"
        case .keywords: return "关键词"
        case .hidden: return "隐藏"
        }
    }

    var iconName: String {
        switch self {
        case .full: return "graduationcap"
        case .keywords: return "text.word.spacing"
        case .hidden: return "eye.slash"
        }
    }
}

enum LearningSubtitlePolicy {
    static func next(after stage: LearningSubtitleStage) -> LearningSubtitleStage {
        switch stage {
        case .full: return .keywords
        case .keywords: return .hidden
        case .hidden: return .full
        }
    }
}

enum LearningContentPOS: Hashable {
    case noun
    case verb
    case adjective
    case adverb
}

struct LearningKeywordMetadata: Equatable {
    let partOfSpeech: Set<LearningContentPOS>
    let frequencyRank: Int?
    let primaryPartOfSpeech: LearningContentPOS?

    init(
        partOfSpeech: Set<LearningContentPOS>,
        frequencyRank: Int?,
        primaryPartOfSpeech: LearningContentPOS? = nil
    ) {
        self.partOfSpeech = partOfSpeech
        self.frequencyRank = frequencyRank
        self.primaryPartOfSpeech = primaryPartOfSpeech
    }
}

/// 从英文句子中选出少量语义锚点，供学习模式的关键词阶段显示。
///
/// 纯规则、可注入词典元数据，方便独立测试；不访问 SQLite 或 SwiftUI。
enum LearningKeywordExtractor {
    static let separator = " · "
    static let maxKeywords = 4

    private static let wordPattern = try! NSRegularExpression(
        pattern: "[A-Za-z]+(?:['’\\-][A-Za-z]+)*"
    )

    private static let stopwords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "so", "because", "as",
        "of", "to", "in", "on", "at", "for", "from", "with", "by", "about",
        "into", "over", "after", "before", "up", "down", "out", "off", "under",
        "i", "me", "my", "mine", "myself", "you", "your", "yours", "yourself",
        "he", "him", "his", "himself", "she", "her", "hers", "herself",
        "it", "its", "itself", "we", "us", "our", "ours", "ourselves",
        "they", "them", "their", "theirs", "themselves", "what", "which", "who",
        "whom", "whose", "this", "that", "these", "those", "there", "here",
        "am", "is", "are", "was", "were", "be", "been", "being",
        "have", "has", "had", "having", "do", "does", "did", "doing",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "not", "no", "yes", "oh", "hey", "hi", "hello", "okay", "ok", "please",
        "thank", "thanks", "sorry", "then", "than", "too", "very", "just", "also",
        "i'm", "i've", "i'll", "i'd", "you're", "you've", "you'll", "you'd",
        "he's", "he'll", "he'd", "she's", "she'll", "she'd", "it's", "it'll", "it'd",
        "we're", "we've", "we'll", "we'd", "they're", "they've", "they'll", "they'd",
        "that's", "there's", "what's", "who's", "where's", "how's", "let's",
        "don't", "doesn't", "didn't", "isn't", "aren't", "wasn't", "weren't",
        "haven't", "hasn't", "hadn't", "won't", "wouldn't", "can't", "couldn't",
        "shouldn't", "mustn't", "gonna", "wanna", "gotta", "um", "uh", "ah",
    ]

    private struct Token {
        let original: String
        let normalized: String
        let index: Int
        let range: NSRange
    }

    private struct Candidate {
        let original: String
        let normalized: String
        let index: Int
        let range: NSRange
        let metadata: LearningKeywordMetadata?
        let score: Int
    }

    static func targetKeywordCount(for englishWordCount: Int) -> Int {
        switch englishWordCount {
        case ...9: return 2
        case 10...13: return 3
        default: return maxKeywords
        }
    }

    /// `metadata` 以 normalized token 为 key。返回结果为原句顺序的实义词，
    /// 原 token 索引相邻的词合并为自然词组，词组之间用 ` · ` 分隔。
    static func hint(
        for sentence: String,
        metadata: (String) -> LearningKeywordMetadata?
    ) -> String {
        let ns = sentence as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = wordPattern.matches(in: sentence, range: fullRange)
        guard !matches.isEmpty else { return sentence }

        let tokens: [Token] = matches.enumerated().map { index, match in
            let original = ns.substring(with: match.range)
            return Token(
                original: original,
                normalized: normalize(original),
                index: index,
                range: match.range
            )
        }

        var seen = Set<String>()
        var candidates: [Candidate] = []
        for token in tokens {
            guard !token.normalized.isEmpty,
                  !stopwords.contains(token.normalized),
                  seen.insert(token.normalized).inserted else { continue }
            let info = metadata(token.normalized)
            candidates.append(Candidate(
                original: token.original,
                normalized: token.normalized,
                index: token.index,
                range: token.range,
                metadata: info,
                score: score(for: token, metadata: info)
            ))
        }

        if candidates.isEmpty {
            return fallbackWord(from: tokens)
        }

        let target = targetKeywordCount(for: tokens.count)
        let ranked = candidates.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.index < $1.index
        }
        var chosen = Set<Int>()
        if target >= 2 {
            for pos in [LearningContentPOS.noun, LearningContentPOS.verb] {
                if chosen.count < target,
                   let match = ranked.first(where: {
                       !chosen.contains($0.index) && $0.metadata?.primaryPartOfSpeech == pos
                   }) ?? ranked.first(where: {
                       !chosen.contains($0.index) && $0.metadata?.partOfSpeech.contains(pos) == true
                   }) {
                    chosen.insert(match.index)
                }
            }
        }
        for candidate in ranked where chosen.count < target {
            chosen.insert(candidate.index)
        }

        let selected = candidates.filter { chosen.contains($0.index) }.sorted { $0.index < $1.index }
        guard !selected.isEmpty else { return fallbackWord(from: tokens) }

        var groups: [[Candidate]] = []
        for candidate in selected {
            if let lastGroup = groups.last,
               let previous = lastGroup.last,
               candidate.index == previous.index + 1,
               hasWhitespaceOnlyGap(from: previous.range, to: candidate.range, in: ns) {
                groups[groups.count - 1].append(candidate)
            } else {
                groups.append([candidate])
            }
        }
        return groups
            .map { $0.map(\.original).joined(separator: " ") }
            .joined(separator: separator)
    }

    private static func hasWhitespaceOnlyGap(
        from previous: NSRange,
        to next: NSRange,
        in text: NSString
    ) -> Bool {
        let previousEnd = NSMaxRange(previous)
        guard next.location >= previousEnd else { return false }
        let gapRange = NSRange(location: previousEnd, length: next.location - previousEnd)
        return text.substring(with: gapRange).allSatisfy(\.isWhitespace)
    }

    private static func score(for token: Token, metadata: LearningKeywordMetadata?) -> Int {
        let posScore: Int
        if let part = metadata?.partOfSpeech, !part.isEmpty {
            let primary = metadata?.primaryPartOfSpeech ?? highestPriorityPOS(in: part)
            if primary == .noun {
                posScore = 400
            } else if primary == .verb {
                posScore = 350
            } else if primary == .adjective {
                posScore = 300
            } else {
                posScore = 250
            }
            // 多词性同时存在时略加分，但始终服从上面的主词性顺序。
            let posScoreWithOverlap = posScore + min(3, max(0, part.count - 1)) * 5
            return posScoreWithOverlap + frequencyScore(metadata?.frequencyRank) + min(token.normalized.count, 8)
        }

        let unknownPenalty = token.original.first?.isUppercase == true ? -6 : 0
        return 80 + unknownPenalty + min(token.normalized.count, 8)
    }

    private static func highestPriorityPOS(in part: Set<LearningContentPOS>) -> LearningContentPOS? {
        if part.contains(.noun) { return .noun }
        if part.contains(.verb) { return .verb }
        if part.contains(.adjective) { return .adjective }
        if part.contains(.adverb) { return .adverb }
        return nil
    }

    private static func frequencyScore(_ rank: Int?) -> Int {
        guard let rank, rank > 0 else { return 0 }
        switch rank {
        case ...500: return 0
        case 501...1500: return 2
        case 1501...5000: return 5
        case 5001...10000: return 7
        default: return 9
        }
    }

    private static func fallbackWord(from tokens: [Token]) -> String {
        guard var best = tokens.first else { return "" }
        for token in tokens.dropFirst() {
            if token.normalized.count > best.normalized.count {
                best = token
            }
        }
        return best.original
    }

    private static func normalize(_ token: String) -> String {
        token
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
    }
}
