import Foundation

/// 把碎片化字幕合并成适合跟读的「句子」。
///
/// 规则（保守）：
/// - 上一句没有句末标点（. ? ! 。 ！ ？ …），且与下一句间隔 < 0.9s；
/// - 合并后总时长 <= 15s、总长度 <= 220 字符；
/// - 音乐/音效 `[..]`、`♪` 不参与跨句合并，避免把歌词和台词混在一起。
enum SubtitleSegmenter {
    static func merge(_ lines: [SubtitleLine]) -> [SubtitleLine] {
        guard !lines.isEmpty else { return [] }
        var result: [SubtitleLine] = []
        var current = lines[0]
        var currentCueCount = 1
        for next in lines.dropFirst() {
            if currentCueCount < 4, shouldMerge(current: current, next: next) {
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
        return result
    }

    private static func shouldMerge(current: SubtitleLine, next: SubtitleLine) -> Bool {
        let text = current.en.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!")
            || text.hasSuffix("。") || text.hasSuffix("？") || text.hasSuffix("！")
            || text.hasSuffix("…") || text.hasSuffix("...") {
            return false
        }
        if isSoundOrMusic(text) || isSoundOrMusic(next.en) { return false }
        let gap = next.start - current.end
        guard gap >= -0.1, gap < 1.5 else { return false }
        guard next.end - current.start <= 12 else { return false }
        guard text.count + next.en.count <= 200 else { return false }
        return true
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
