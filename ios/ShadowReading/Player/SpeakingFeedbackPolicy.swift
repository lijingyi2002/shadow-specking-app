import Foundation

enum SpeechPace: Equatable, Sendable {
    case fast
    case close
    case slow
}

enum PausePattern: Equatable, Sendable {
    case smooth
    case choppy
    case unknown
}

enum FeedbackReliability: Equatable, Sendable {
    case reliable
    case unclear
    case unsupported
}

struct SpeechTimingSummary: Equatable, Sendable {
    let speechStart: TimeInterval
    let speechEnd: TimeInterval
    let speechDuration: TimeInterval
    let noticeablePauseCount: Int
    let longPauseCount: Int
    let longestPause: TimeInterval
    let pace: SpeechPace?
    let pausePattern: PausePattern
    let isReliable: Bool

    static let unavailable = SpeechTimingSummary(
        speechStart: 0,
        speechEnd: 0,
        speechDuration: 0,
        noticeablePauseCount: 0,
        longPauseCount: 0,
        longestPause: 0,
        pace: nil,
        pausePattern: .unknown,
        isReliable: false
    )
}

struct SpeakingFeedbackResult: Equatable, Sendable {
    let missingContentWords: [String]
    let missingSmallWordCount: Int
    let extraContentWords: [String]
    let pace: SpeechPace?
    let pausePattern: PausePattern
    let reliability: FeedbackReliability

    static let unclear = SpeakingFeedbackResult(
        missingContentWords: [],
        missingSmallWordCount: 0,
        extraContentWords: [],
        pace: nil,
        pausePattern: .unknown,
        reliability: .unclear
    )
}

/// 录音内容反馈：只比较词序列、粗略语速与明显停顿，不评价重音、连读和语调。
enum SpeakingFeedbackPolicy {
    static let maxDisplayedWords = 4
    static let minimumReliableConfidence: Double = 0.55

    private static let wordPattern = try! NSRegularExpression(
        pattern: "[A-Za-z]+(?:['’\\-][A-Za-z]+)*"
    )

    private static let fillers: Set<String> = [
        "uh", "um", "er", "erm", "ah", "hmm", "mm",
    ]

    /// 只把不承载主要语义的语法词归为“小词”；not/no/never 保留为内容词，
    /// 因为漏掉否定词会改变整句意思。
    private static let smallWords: Set<String> = [
        "a", "an", "the",
        "and", "or", "but", "if", "so", "because", "as", "than", "then",
        "of", "to", "in", "on", "at", "for", "from", "with", "by", "about",
        "into", "over", "after", "before", "up", "down", "out", "off", "under",
        "i", "me", "my", "mine", "myself", "you", "your", "yours", "yourself",
        "he", "him", "his", "himself", "she", "her", "hers", "herself",
        "it", "its", "itself", "we", "us", "our", "ours", "ourselves",
        "they", "them", "their", "theirs", "themselves", "what", "which", "who",
        "whom", "whose", "where", "when", "why", "how", "this", "that", "these", "those", "there", "here",
        "am", "is", "are", "was", "were", "be", "been", "being",
        "have", "has", "had", "having", "do", "does", "did", "doing",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "oh", "aw", "aww", "ooh", "wow", "whoa", "hey", "hi", "hello", "okay", "ok",
        "please", "thank", "thanks", "sorry",
        "too", "very", "just", "also", "there's",
    ]

    private static let contractions: [String: [String]] = [
        "i'm": ["i", "am"], "i've": ["i", "have"], "i'll": ["i", "will"], "i'd": ["i", "would"],
        "you're": ["you", "are"], "you've": ["you", "have"], "you'll": ["you", "will"], "you'd": ["you", "would"],
        "we're": ["we", "are"], "we've": ["we", "have"], "we'll": ["we", "will"], "we'd": ["we", "would"],
        "they're": ["they", "are"], "they've": ["they", "have"], "they'll": ["they", "will"], "they'd": ["they", "would"],
        "he's": ["he", "is"], "he'll": ["he", "will"], "he'd": ["he", "would"],
        "she's": ["she", "is"], "she'll": ["she", "will"], "she'd": ["she", "would"],
        "it's": ["it", "is"], "it'll": ["it", "will"], "it'd": ["it", "would"],
        "that's": ["that", "is"], "there's": ["there", "is"], "what's": ["what", "is"],
        "who's": ["who", "is"], "where's": ["where", "is"], "how's": ["how", "is"],
        "let's": ["let", "us"],
        "don't": ["do", "not"], "dont": ["do", "not"],
        "doesn't": ["does", "not"], "doesnt": ["does", "not"],
        "didn't": ["did", "not"], "didnt": ["did", "not"],
        "isn't": ["is", "not"], "isnt": ["is", "not"],
        "aren't": ["are", "not"], "arent": ["are", "not"],
        "wasn't": ["was", "not"], "wasnt": ["was", "not"],
        "weren't": ["were", "not"], "werent": ["were", "not"],
        "haven't": ["have", "not"], "havent": ["have", "not"],
        "hasn't": ["has", "not"], "hasnt": ["has", "not"],
        "hadn't": ["had", "not"], "hadnt": ["had", "not"],
        "can't": ["can", "not"], "cant": ["can", "not"], "cannot": ["can", "not"],
        "won't": ["will", "not"], "wont": ["will", "not"],
        "wouldn't": ["would", "not"], "wouldnt": ["would", "not"],
        "couldn't": ["could", "not"], "couldnt": ["could", "not"],
        "shouldn't": ["should", "not"], "shouldnt": ["should", "not"],
        "mustn't": ["must", "not"], "mustnt": ["must", "not"],
        "im": ["i", "am"], "ive": ["i", "have"], "youre": ["you", "are"], "theyre": ["they", "are"], "weve": ["we", "have"],
    ]

    static func analyze(
        targetSentence: String,
        recognizedText: String,
        timing: SpeechTimingSummary?,
        recognitionConfidence: Double? = nil
    ) -> SpeakingFeedbackResult {
        let (target, recognized) = harmonizeCompounds(
            target: canonicalTokens(targetSentence),
            recognized: canonicalTokens(recognizedText)
        )
        guard !target.isEmpty, !recognized.isEmpty else { return .unclear }

        let minimumRecognized = target.count >= 3
            ? max(1, Int(ceil(Double(target.count) * 0.35)))
            : 1
        guard recognized.count >= minimumRecognized else { return .unclear }
        guard let timing, timing.isReliable else { return .unclear }
        if let recognitionConfidence,
           !recognitionConfidence.isFinite || recognitionConfidence < minimumReliableConfidence {
            return .unclear
        }

        let differences = unmatchedWords(target: target, recognized: recognized)
        let missingContent = uniqueLimited(
            differences.missing.filter { !smallWords.contains($0) },
            limit: maxDisplayedWords
        )
        let missingSmallCount = differences.missing.filter { smallWords.contains($0) }.count
        let extraContent = uniqueLimited(
            differences.extra.filter { !smallWords.contains($0) && !fillers.contains($0) },
            limit: maxDisplayedWords
        )

        return SpeakingFeedbackResult(
            missingContentWords: missingContent,
            missingSmallWordCount: missingSmallCount,
            extraContentWords: extraContent,
            pace: timing.pace,
            pausePattern: timing.pausePattern,
            reliability: .reliable
        )
    }

    private static func canonicalTokens(_ text: String) -> [String] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var result: [String] = []
        for match in wordPattern.matches(in: text, range: range) {
            let raw = ns.substring(with: match.range)
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "‘", with: "'")
                .lowercased()
            let parts = raw.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
            for part in parts {
                let cleaned = part.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
                guard !cleaned.isEmpty else { continue }
                if let expanded = contractions[cleaned] {
                    result.append(contentsOf: expanded)
                } else {
                    result.append(cleaned)
                }
            }
        }
        return result.filter { !fillers.contains($0) }
    }

    /// 语音识别常把一个两词短语合成一个词（如 `piggy back` → `piggyback`）。
    /// 只在两侧存在明确精确的相邻拼接对应时归一，避免扩大误匹配范围。
    private static func harmonizeCompounds(
        target: [String],
        recognized: [String]
    ) -> (target: [String], recognized: [String]) {
        let targetSet = Set(target)
        let recognizedSet = Set(recognized)

        func mergeAdjacentPairs(
            in tokens: [String],
            matching otherSet: Set<String>,
            ownSet: Set<String>
        ) -> [String] {
            var result: [String] = []
            result.reserveCapacity(tokens.count)
            var index = 0
            while index < tokens.count {
                if index + 1 < tokens.count {
                    let joined = tokens[index] + tokens[index + 1]
                    if otherSet.contains(joined), !ownSet.contains(joined) {
                        result.append(joined)
                        index += 2
                        continue
                    }
                }
                result.append(tokens[index])
                index += 1
            }
            return result
        }

        return (
            mergeAdjacentPairs(in: target, matching: recognizedSet, ownSet: targetSet),
            mergeAdjacentPairs(in: recognized, matching: targetSet, ownSet: recognizedSet)
        )
    }

    private struct Differences {
        let missing: [String]
        let extra: [String]
    }

    private static func unmatchedWords(target: [String], recognized: [String]) -> Differences {
        let m = target.count
        let n = recognized.count
        var table = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0, n > 0 {
            for i in 1...m {
                for j in 1...n {
                    if target[i - 1] == recognized[j - 1] {
                        table[i][j] = table[i - 1][j - 1] + 1
                    } else {
                        table[i][j] = max(table[i - 1][j], table[i][j - 1])
                    }
                }
            }
        }

        var missingReversed: [String] = []
        var extraReversed: [String] = []
        var i = m
        var j = n
        while i > 0 || j > 0 {
            if i > 0, j > 0, target[i - 1] == recognized[j - 1] {
                i -= 1
                j -= 1
            } else if i > 0, j == 0 || table[i - 1][j] >= table[i][j - 1] {
                missingReversed.append(target[i - 1])
                i -= 1
            } else if j > 0 {
                extraReversed.append(recognized[j - 1])
                j -= 1
            } else {
                break
            }
        }
        return Differences(
            missing: Array(missingReversed.reversed()),
            extra: Array(extraReversed.reversed())
        )
    }

    private static func uniqueLimited(_ values: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
            if result.count >= limit { break }
        }
        return result
    }
}
