import Foundation
import SRTCore

struct VocabEntry: Identifiable, Hashable {
    let id: String
    let word: String
    let firstLineIndex: Int
    let count: Int
    let time: Double
    let sentence: String
    let sentenceCN: String?
}

enum SharedVocabulary {
    static func extract(from lines: [SubtitleLine]) -> [VocabEntry] {
        let words = VocabularyExtractor().extract(lines: lines.map(\.en))
        return words.compactMap { item in
            let lineIndex = Int(item.firstLineIndex)
            guard lineIndex >= 0, lineIndex < lines.count else { return nil }
            let line = lines[lineIndex]
            return VocabEntry(
                id: item.word,
                word: item.word,
                firstLineIndex: lineIndex,
                count: Int(item.count),
                time: line.start,
                sentence: line.en,
                sentenceCN: line.cn
            )
        }
    }
}
