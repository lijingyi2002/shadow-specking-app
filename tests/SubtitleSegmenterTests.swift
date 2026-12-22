import Foundation

// SubtitleSegmenter 纯逻辑测试：碎片合并规则 + 合并后 id 重新编号（「第 N 句 / 共 M 句」不再错位）。
// 运行 ./scripts/test-subtitle-segmenter.sh

func cue(_ id: Int, _ start: Double, _ end: Double, _ en: String, _ cn: String? = nil) -> SubtitleLine {
    SubtitleLine(id: id, start: start, end: end, en: en, cn: cn)
}

func ids(_ lines: [SubtitleLine]) -> [Int] { lines.map(\.id) }

@main
struct SubtitleSegmenterTests {
    static func main() {
        startWatchdog()

        testEmptyInput()
        testFragmentsMergeAndRenumber()
        testNoMergeKeepsDenseIds()
        testMusicIsNotMerged()
        testMergedLineFields()

        finish("SubtitleSegmenter")
    }

    /// 空输入返回空数组。
    static func testEmptyInput() {
        check(SubtitleSegmenter.merge([]).isEmpty, "空输入应返回空数组")
    }

    /// 碎片（无句末标点 + 间隔 < 1.5s）合并后，id 必须重新连续编号。
    /// 这是「共 66 句但显示到第 74 句」的根因回归用例。
    static func testFragmentsMergeAndRenumber() {
        let raw = [
            cue(0, 0.0, 1.0, "Hello there"),
            cue(1, 1.1, 2.0, "friend."),
            cue(2, 5.0, 6.0, "Good morning."),
            cue(3, 8.0, 9.0, "What time"),
            cue(4, 9.1, 10.0, "is it?"),
            cue(5, 12.0, 13.0, "Bye."),
        ]
        let merged = SubtitleSegmenter.merge(raw)

        check(merged.count == 4, "应合并成 4 句，实际 \(merged.count)")
        check(ids(merged) == [0, 1, 2, 3], "合并后 id 应连续 0..3，实际 \(ids(merged))")
        check(
            merged.map(\.id).max() == merged.count - 1,
            "最大 id 应等于 count-1（否则「第 N 句 / 共 M 句」错位）：max=\(merged.map(\.id).max() ?? -1) count=\(merged.count)"
        )

        let all = SubtitleSegmenter.merge(raw + [
            cue(6, 14.0, 15.0, "Another."),
        ])
        check(all.count == 5, "追加一句后应为 5 句，实际 \(all.count)")
        check(ids(all) == Array(0..<all.count), "再次合并后 id 仍应连续，实际 \(ids(all))")
    }

    /// 句末有标点的短句不合并，id 保持连续。
    static func testNoMergeKeepsDenseIds() {
        let raw = [
            cue(0, 0.0, 1.0, "One."),
            cue(1, 1.2, 2.0, "Two?"),
            cue(2, 2.2, 3.0, "Three!"),
            cue(3, 3.2, 4.0, "Four…"),
        ]
        let merged = SubtitleSegmenter.merge(raw)
        check(merged.count == 4, "带句末标点不应合并，实际 \(merged.count)")
        check(ids(merged) == [0, 1, 2, 3], "id 应保持 0..3，实际 \(ids(merged))")
    }

    /// 音乐/音效（[..] / ♪ / (..)）不参与跨句合并。
    static func testMusicIsNotMerged() {
        let raw = [
            cue(0, 0.0, 1.0, "[music]"),
            cue(1, 1.1, 2.0, "Hello there"),
            cue(2, 2.1, 3.0, "♪ la la"),
            cue(3, 3.1, 4.0, "Goodbye."),
        ]
        let merged = SubtitleSegmenter.merge(raw)
        check(merged.count == 4, "音乐/音效不应与台词合并，实际 \(merged.count)")
        check(ids(merged) == [0, 1, 2, 3], "id 应连续，实际 \(ids(merged))")
    }

    /// 合并后的时间/文本/中文应按规则拼接。
    static func testMergedLineFields() {
        let raw = [
            cue(0, 0.0, 1.0, "Hello there", "你好"),
            cue(1, 1.1, 2.5, "friend.", "朋友"),
            cue(2, 5.0, 6.0, "Bye."),
        ]
        let merged = SubtitleSegmenter.merge(raw)
        guard let first = merged.first else {
            check(false, "应有合并结果")
            return
        }
        check(first.start == 0.0, "start 取第一句")
        check(first.end == 2.5, "end 取最后合并句，实际 \(first.end)")
        check(first.en == "Hello there friend.", "英文应以空格拼接，实际 \(first.en)")
        check(first.cn == "你好 朋友", "中文应以空格拼接，实际 \(first.cn ?? "nil")")
        check(merged.count == 2, "应剩 2 句，实际 \(merged.count)")
        check(ids(merged) == [0, 1], "id 应重编为 0,1，实际 \(ids(merged))")
    }
}
