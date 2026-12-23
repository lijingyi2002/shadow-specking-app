import Foundation

/// 把碎片化字幕合并成适合跟读的「句子」。
///
/// 规则（保守）：
/// - 上一句没有句末标点（. ? ! 。 ！ ？ …），且与下一句间隔 < 0.9s；
/// - 合并后最多 12 个英文单词、总时长 <= 12s、总长度 <= 200 字符；
/// - 只合并原始字幕，不拆分任何原始字幕（长原句也原样保留）；
/// - 音乐/音效 `[..]`、`♪` 不参与跨句合并，避免把歌词和台词混在一起。
enum SubtitleSegmenter {
    static let maxMergedCues = 4
    static let maxMergedWords = 12
    static let maxMergeGap = 0.9
    static let maxMergedDuration = 12.0
    static let maxMergedCharacters = 200

    private static let englishWordRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9]+(?:['’-][A-Za-z0-9]+)*"#
    )

    static func merge(_ lines: [SubtitleLine]) -> [SubtitleLine] {
        guard !lines.isEmpty else { return [] }
        var result: [SubtitleLine] = []
        var current = lines[0]
        var currentCueCount = 1
        for next in lines.dropFirst() {
            if currentCueCount < maxMergedCues, shouldMerge(current: current, next: next) {
                current = SubtitleLine(
                    id: current.id,
                    start: current.start,
                    end: next.end,
                    en: join(current.en, next.en),
                    cn: joinOptional(current.cn, next.cn)
                )
                currentCueCount += 1
            } else {
                result.append(current)
                current = next
                currentCueCount = 1
            }
        }
        result.append(current)
        return renumber(result)
    }

    /// 统计英文字幕中的单词数。缩写和连字符词按一个词计算：
    /// `don't`、`it's`、`t-shirt` 均为 1 个词，`one two three` 为 3 个词。
    static func englishWordCount(_ text: String) -> Int {
        guard let regex = englishWordRegex else { return 0 }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.numberOfMatches(in: text, options: [], range: range)
    }

    /// 合并后句子数变少，原始 cue id 会不连续（最大 id 可能大于 count-1），
    /// 导致「第 N 句 / 共 M 句」显示错位；这里按合并后的顺序重新编号 0..<count。
    private static func renumber(_ lines: [SubtitleLine]) -> [SubtitleLine] {
        lines.enumerated().map { index, line in
            SubtitleLine(
                id: index,
                start: line.start,
                end: line.end,
                en: line.en,
                cn: line.cn
            )
        }
    }

    private static func shouldMerge(current: SubtitleLine, next: SubtitleLine) -> Bool {
        let text = current.en.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if endsSentence(text) { return false }
        if isSoundOrMusic(text) || isSoundOrMusic(next.en) { return false }
        let gap = next.start - current.end
        guard gap >= -0.1, gap < maxMergeGap else { return false }
        guard next.end - current.start <= maxMergedDuration else { return false }
        guard text.count + next.en.count <= maxMergedCharacters else { return false }
        guard englishWordCount(text) + englishWordCount(next.en) <= maxMergedWords else { return false }
        return true
    }

    /// 跳过句末的引号、括号等闭合符号，再判断句子是否已经结束。
    /// 例如 `"Hello."`、`(真的吗？)` 都应被视为已经结束。
    private static func endsSentence(_ text: String) -> Bool {
        let closingScalars: Set<Unicode.Scalar> = ["\"", "'", "”", "’", ")", "]", "}", "»", "」", "』"]
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.unicodeScalars.last, closingScalars.contains(last) {
            trimmed.removeLast()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.hasSuffix(".") || trimmed.hasSuffix("?") || trimmed.hasSuffix("!")
            || trimmed.hasSuffix("。") || trimmed.hasSuffix("？") || trimmed.hasSuffix("！")
            || trimmed.hasSuffix("…") || trimmed.hasSuffix("...")
    }

    private static func isSoundOrMusic(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") || trimmed.hasPrefix("♪") || trimmed.hasPrefix("(")
    }

    private static func join(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }

    private static func joinOptional(_ first: String?, _ second: String?) -> String? {
        let a = first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let b = second?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if a.isEmpty { return b.isEmpty ? nil : b }
        if b.isEmpty { return a }
        return a + " " + b
    }
}

/// 台本分段规则升级时的兼容迁移。
/// 分段变化后录音行号会失效，首次升级时一次性清空旧录音；清理成功后才写入版本号，
/// 失败时保留旧版本，下次启动可重试。
enum SubtitleSegmentationMigration {
    static let currentVersion = 2
    static let defaultsKey = "subtitle.segmentation.version"

    @discardableResult
    static func purgeOldRecordingsIfNeeded(
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        documentsURL: URL? = nil,
        log: (String) -> Void = { _ in }
    ) -> Bool {
        if defaults.integer(forKey: defaultsKey) >= currentVersion {
            return false
        }
        let docs = documentsURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs else {
            log("segmentation migrate recordings failed: Documents unavailable")
            return false
        }
        let recordings = docs.appendingPathComponent("Recordings", isDirectory: true)
        do {
            if fileManager.fileExists(atPath: recordings.path) {
                try fileManager.removeItem(at: recordings)
            }
            try fileManager.createDirectory(at: recordings, withIntermediateDirectories: true)
            defaults.set(currentVersion, forKey: defaultsKey)
            log("segmentation migrate recordings purged version=\(currentVersion)")
            return true
        } catch {
            log("segmentation migrate recordings failed: \(error.localizedDescription)")
            return false
        }
    }
}
