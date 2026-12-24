import Foundation

struct ASRSegment: Equatable {
    let start: Double
    let end: Double
    let text: String
}

struct ASRSubtitleBuildResult: Equatable {
    let lines: [SubtitleLine]
    let srt: String
}

/// 把 Apple SpeechAnalyzer 的原始结果整理成适合儿童跟读的短句。
/// ASR 结果是新生成的字幕，因此在生成阶段就按停顿/标点切到 <= 15 词；
/// 这不是对已有字幕的二次拆分。
enum ASRSubtitleBuilder {
    static let maxWordsPerLine = 15
    static let minimumDuration = 0.05

    private static let sentenceTerminators: Set<Character> = [".", "!", "?", "。", "！", "？"]
    private static let clausePunctuation: Set<Character> = [",", ";", ":", "—", "–"]
    private static let continuationWords: Set<String> = [
        "and", "but", "so", "or", "because", "when", "if", "that", "then",
        "who", "which", "while", "after", "before", "as", "though", "although",
        "to"
    ]

    static func build(from rawSegments: [ASRSegment]) -> ASRSubtitleBuildResult {
        let segments = rawSegments
            .compactMap(normalize)
            .sorted {
                if $0.start == $1.start { return $0.end < $1.end }
                return $0.start < $1.start
            }

        var lines: [SubtitleLine] = []
        var cursor = 0.0

        for segment in segments {
            let start = max(segment.start, cursor)
            let end = max(start, segment.end)
            guard end - start >= minimumDuration else { continue }

            let chunks = splitText(segment.text, maxWords: maxWordsPerLine)
            guard !chunks.isEmpty else { continue }
            let totalWords = chunks.reduce(0) { $0 + $1.count }
            guard totalWords > 0 else { continue }

            var consumedWords = 0
            for (chunkIndex, chunk) in chunks.enumerated() {
                let ratioStart = Double(consumedWords) / Double(totalWords)
                let ratioEnd = Double(consumedWords + chunk.count) / Double(totalWords)
                let chunkStart = start + (end - start) * ratioStart
                let chunkEnd = chunkIndex == chunks.count - 1
                    ? end
                    : start + (end - start) * ratioEnd
                let safeStart = min(end, max(start, chunkStart))
                let safeEnd = min(end, max(safeStart, chunkEnd))

                lines.append(SubtitleLine(
                    id: lines.count,
                    start: safeStart,
                    end: safeEnd,
                    en: chunk.joined(separator: " "),
                    cn: nil
                ))
                consumedWords += chunk.count
            }
            cursor = max(cursor, end)
        }

        let renumbered = lines.enumerated().map { index, line in
            SubtitleLine(id: index, start: line.start, end: line.end, en: line.en, cn: line.cn)
        }
        return ASRSubtitleBuildResult(lines: renumbered, srt: srt(from: renumbered))
    }

    static func sidecarPath(for videoPath: String) -> String {
        (videoPath as NSString).deletingPathExtension + ".asr.srt"
    }

    static func isASRSubtitlePath(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".asr.srt")
    }

    /// ASR 字幕只持久化到 NAS 的 `视频名.asr.srt`。
    /// 启动时清掉旧版本遗留的本地 ASR 缓存，确保删除 NAS 文件后能重新生成。
    @discardableResult
    static func removeLegacyLocalASRCaches(
        documentsURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> Int {
        let docs = documentsURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs else { return 0 }
        let cacheDir = docs.appendingPathComponent("SubtitleCache", isDirectory: true)
        guard let files = try? fileManager.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var removed = 0
        for file in files where isASRSubtitlePath(file.lastPathComponent) {
            do {
                try fileManager.removeItem(at: file)
                removed += 1
            } catch {
                continue
            }
        }
        return removed
    }

    static func srt(from lines: [SubtitleLine]) -> String {
        lines.enumerated().map { index, line in
            "\(index + 1)\n\(srtTime(line.start)) --> \(srtTime(line.end))\n\(line.en)\n"
        }.joined(separator: "\n")
    }

    static func srtTime(_ seconds: Double) -> String {
        let total = max(0, Int((seconds * 1000).rounded()))
        let ms = total % 1000
        let s = (total / 1000) % 60
        let m = (total / 60000) % 60
        let h = total / 3600000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    private static func normalize(_ raw: ASRSegment) -> ASRSegment? {
        guard raw.start.isFinite, raw.end.isFinite else { return nil }
        let text = normalizeText(raw.text)
        guard !text.isEmpty, containsContent(text) else { return nil }
        let start = max(0, raw.start)
        let end = max(start, raw.end)
        guard end - start >= minimumDuration else { return nil }
        return ASRSegment(start: start, end: end, text: text)
    }

    private static func normalizeText(_ text: String) -> String {
        text
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsContent(_ text: String) -> Bool {
        text.range(of: "[A-Za-z0-9]", options: .regularExpression) != nil
    }

    private static func splitText(_ text: String, maxWords: Int) -> [[String]] {
        let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }

        let sentences = splitSentences(tokens)
        return sentences.flatMap { splitSentence($0, maxWords: maxWords) }
    }

    private static func splitSentences(_ tokens: [String]) -> [[String]] {
        var result: [[String]] = []
        var current: [String] = []
        for token in tokens {
            current.append(token)
            if let last = token.last, sentenceTerminators.contains(last) {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func splitSentence(_ tokens: [String], maxWords: Int) -> [[String]] {
        guard tokens.count > maxWords else { return [tokens] }
        var remaining = tokens
        var chunks: [[String]] = []

        while remaining.count > maxWords {
            let upper = min(maxWords, remaining.count - 1)
            let totalChunks = Int(ceil(Double(remaining.count) / Double(maxWords)))
            let target = max(1, min(upper, Int(ceil(Double(remaining.count) / Double(totalChunks)))))
            var bestCut = target
            var bestDistance = Int.max

            for cut in 1...upper where isNaturalBoundary(previous: remaining[cut - 1], next: remaining[cut]) {
                let distance = abs(cut - target)
                if distance < bestDistance {
                    bestDistance = distance
                    bestCut = cut
                }
            }

            chunks.append(Array(remaining.prefix(bestCut)))
            remaining.removeFirst(bestCut)
        }
        if !remaining.isEmpty { chunks.append(remaining) }
        return chunks
    }

    private static func isNaturalBoundary(previous: String, next: String) -> Bool {
        if let last = previous.last, clausePunctuation.contains(last) { return true }
        let word = next.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased()
        return continuationWords.contains(word)
    }
}
