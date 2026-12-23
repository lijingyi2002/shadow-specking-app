import Foundation

// FavoriteSentenceMigration 纯逻辑测试：旧收藏按新台本时间范围展开并保持幂等。
// 运行 ./scripts/test-favorite-migration.sh

func line(_ id: Int, _ start: Double, _ end: Double, _ en: String, _ cn: String? = nil) -> SubtitleLine {
    SubtitleLine(id: id, start: start, end: end, en: en, cn: cn)
}

func favorite(
    videoPath: String,
    start: Double,
    end: Double,
    lineIndex: Int = 0,
    en: String = "old sentence",
    mediaTitle: String = "Media",
    showTitle: String = "Show",
    code: String = "S01E01",
    createdAt: Double = 1000
) -> FavoriteSentence {
    FavoriteSentence(
        id: FavoriteSentence.key(videoPath: videoPath, start: start),
        videoPath: videoPath,
        mediaTitle: mediaTitle,
        showTitle: showTitle,
        code: code,
        lineIndex: lineIndex,
        start: start,
        end: end,
        en: en,
        cn: "旧翻译",
        isLocal: false,
        createdAt: createdAt
    )
}

@main
struct FavoriteSentenceMigrationTests {
    static func main() {
        startWatchdog()
        testOneFavoriteExpandsToThreeLines()
        testExpansionIsIdempotent()
        testNoMatchPreservesFavorite()
        testOtherVideoUntouched()
        testExistingNewFavoriteIsNotOverwritten()
        testSubtitleOffsetIsApplied()
        testOverlappingLinesKeepExactFavoriteStable()
        testOverlappingLinesExpandOnceThenStayStable()
        finish("FavoriteSentenceMigration")
    }

    static func testOneFavoriteExpandsToThreeLines() {
        let path = "/nas/Show/episode.mkv"
        let old = favorite(videoPath: path, start: 10.0, end: 20.0)
        let newLines = [
            line(0, 10.0, 13.0, "One."),
            line(1, 13.2, 16.0, "Two."),
            line(2, 16.2, 20.0, "Three."),
        ]
        let result = FavoriteSentenceMigration.expandedFavorites(
            from: [old],
            videoPath: path,
            lines: newLines,
            subtitleOffset: 0
        )
        check(result.count == 3, "1 条旧收藏应展开为 3 条，实际 \(result.count)")
        check(result.map(\.lineIndex) == [0, 1, 2], "lineIndex 应更新为 0,1,2，实际 \(result.map(\.lineIndex))")
        check(result.map(\.en) == ["One.", "Two.", "Three."], "文本应匹配新台本")
        check(result.allSatisfy { $0.mediaTitle == "Media" && $0.code == "S01E01" && $0.createdAt == 1000 }, "旧收藏元数据应保留")
    }

    static func testExpansionIsIdempotent() {
        let path = "/nas/Show/episode.mkv"
        let old = favorite(videoPath: path, start: 10.0, end: 20.0)
        let newLines = [
            line(0, 10.0, 13.0, "One."),
            line(1, 13.2, 16.0, "Two."),
            line(2, 16.2, 20.0, "Three."),
        ]
        let first = FavoriteSentenceMigration.expandedFavorites(from: [old], videoPath: path, lines: newLines, subtitleOffset: 0)
        let second = FavoriteSentenceMigration.expandedFavorites(from: first, videoPath: path, lines: newLines, subtitleOffset: 0)
        check(second.count == 3, "重复执行不应增加收藏数量，实际 \(second.count)")
        check(Set(second.map(\.id)) == Set(first.map(\.id)), "重复执行后 id 集合应一致")
        check(Set(second.map(\.id)).count == second.count, "结果不应有重复 id")
    }

    static func testNoMatchPreservesFavorite() {
        let path = "/nas/Show/episode.mkv"
        let old = favorite(videoPath: path, start: 100.0, end: 110.0)
        let newLines = [line(0, 1.0, 2.0, "One."), line(1, 3.0, 4.0, "Two.")]
        let result = FavoriteSentenceMigration.expandedFavorites(from: [old], videoPath: path, lines: newLines, subtitleOffset: 0)
        check(result == [old], "无匹配时必须原样保留旧收藏")
    }

    static func testOtherVideoUntouched() {
        let path = "/nas/Show/episode.mkv"
        let other = favorite(videoPath: "/nas/Other/episode.mkv", start: 10.0, end: 20.0)
        let old = favorite(videoPath: path, start: 10.0, end: 20.0)
        let newLines = [line(0, 10.0, 13.0, "One."), line(1, 13.2, 20.0, "Two.")]
        let result = FavoriteSentenceMigration.expandedFavorites(from: [other, old], videoPath: path, lines: newLines, subtitleOffset: 0)
        check(result.contains(other), "其他视频的收藏不得被修改")
        check(result.filter { $0.videoPath == path }.count == 2, "目标视频收藏应展开为 2 条")
    }

    static func testExistingNewFavoriteIsNotOverwritten() {
        let path = "/nas/Show/episode.mkv"
        let old = favorite(videoPath: path, start: 10.0, end: 20.0, mediaTitle: "Old Media", code: "OLD")
        let existing = favorite(videoPath: path, start: 13.2, end: 16.0, mediaTitle: "Existing Media", code: "KEEP")
        let newLines = [line(0, 10.0, 13.0, "One."), line(1, 13.2, 16.0, "Two."), line(2, 16.2, 20.0, "Three.")]
        let result = FavoriteSentenceMigration.expandedFavorites(from: [old, existing], videoPath: path, lines: newLines, subtitleOffset: 0)
        let kept = result.first { $0.id == existing.id }
        check(kept?.mediaTitle == "Existing Media", "已有新行收藏应保留自己的元数据")
        check(kept?.code == "KEEP", "已有新行收藏 code 不应被旧收藏覆盖")
        check(result.count == 3, "已有收藏不应造成重复，实际 \(result.count)")
    }

    static func testSubtitleOffsetIsApplied() {
        let path = "/nas/Show/episode.mkv"
        let old = favorite(videoPath: path, start: 11.5, end: 23.0)
        let newLines = [line(0, 10.0, 13.0, "One."), line(1, 13.2, 16.0, "Two."), line(2, 21.5, 21.6, "After.")]
        let result = FavoriteSentenceMigration.expandedFavorites(from: [old], videoPath: path, lines: newLines, subtitleOffset: 1.5)
        check(result.count == 2, "按字幕偏移后应匹配前两条，实际 \(result.count)")
        check(result.allSatisfy { $0.start >= 11.49 && $0.end <= 17.5 }, "收藏起止时间应包含字幕偏移")
    }

    /// 新台本相邻行存在 0.1s 重叠时，精确对应 A 的收藏不能被扩展到重叠的 B。
    static func testOverlappingLinesKeepExactFavoriteStable() {
        let path = "/nas/Show/overlap.mkv"
        let lines = [
            line(0, 0.0, 3.1, "A."),
            line(1, 3.0, 6.1, "B."),
            line(2, 6.0, 9.1, "C."),
        ]
        let exactA = favorite(videoPath: path, start: 0.0, end: 3.1, en: "A.")

        let first = FavoriteSentenceMigration.expandedFavorites(
            from: [exactA],
            videoPath: path,
            lines: lines,
            subtitleOffset: 0
        )
        let second = FavoriteSentenceMigration.expandedFavorites(
            from: first,
            videoPath: path,
            lines: lines,
            subtitleOffset: 0
        )

        check(first.count == 1, "精确匹配 A 的收藏不应扩展到重叠的 B，实际 \(first.count)")
        check(first.first?.lineIndex == 0, "精确匹配应保持 lineIndex=0，实际 \(first.first?.lineIndex ?? -1)")
        check(second == first, "重复执行后收藏应完全不变")
    }

    /// 真正跨越 A/B/C 的旧收藏第一次展开为三行；展开后的每一行都精确匹配，第二次不再增长。
    static func testOverlappingLinesExpandOnceThenStayStable() {
        let path = "/nas/Show/overlap.mkv"
        let lines = [
            line(0, 0.0, 3.1, "A."),
            line(1, 3.0, 6.1, "B."),
            line(2, 6.0, 9.1, "C."),
        ]
        let spanning = favorite(videoPath: path, start: 0.0, end: 9.1, en: "old merged")

        let first = FavoriteSentenceMigration.expandedFavorites(
            from: [spanning],
            videoPath: path,
            lines: lines,
            subtitleOffset: 0
        )
        let second = FavoriteSentenceMigration.expandedFavorites(
            from: first,
            videoPath: path,
            lines: lines,
            subtitleOffset: 0
        )

        check(first.count == 3, "跨 A/B/C 的旧收藏应展开为 3 条，实际 \(first.count)")
        check(first.map(\.lineIndex) == [0, 1, 2], "展开后应依次对应 A/B/C")
        check(second == first, "第二次执行不应把重叠的相邻行继续扩展进来")
        check(Set(second.map(\.id)).count == second.count, "结果不应有重复 id")
    }
}
