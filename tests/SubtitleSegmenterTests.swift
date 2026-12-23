import Foundation

// SubtitleSegmenter 纯逻辑测试：12 词合并上限、0.9s 间隔、长原句不拆、旧录音迁移。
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
        testTwelveWordMergeBoundary()
        testGapBoundary()
        testLongOriginalCueIsNotSplit()
        testTrailingQuoteDoesNotMerge()
        testEnglishWordCounting()
        testPurgeOldRecordingsMigration()
        testPurgeRecordingsFailureKeepsVersionUnset()
        testRealLoveMonsterSubtitleRegression()

        finish("SubtitleSegmenter")
    }

    /// 空输入返回空数组。
    static func testEmptyInput() {
        check(SubtitleSegmenter.merge([]).isEmpty, "空输入应返回空数组")
    }

    /// 碎片（无句末标点 + 间隔 < 0.9s）合并后，id 必须重新连续编号。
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

    /// 合并后正好 12 词允许，13 词必须拒绝。原始 cue 本身不拆。
    static func testTwelveWordMergeBoundary() {
        let twelve = [
            cue(0, 0.0, 1.0, "one two three four five"),
            cue(1, 1.1, 2.0, "six seven eight nine ten eleven twelve"),
        ]
        let mergedTwelve = SubtitleSegmenter.merge(twelve)
        check(mergedTwelve.count == 1, "正好 12 词应合并，实际 \(mergedTwelve.count)")
        check(SubtitleSegmenter.englishWordCount(mergedTwelve[0].en) == 12, "合并后应为 12 词")

        let thirteen = [
            cue(0, 0.0, 1.0, "one two three four five six"),
            cue(1, 1.1, 2.0, "seven eight nine ten eleven twelve thirteen"),
        ]
        let mergedThirteen = SubtitleSegmenter.merge(thirteen)
        check(mergedThirteen.count == 2, "合并后 13 词应拒绝合并，实际 \(mergedThirteen.count)")
        check(mergedThirteen[0].en == thirteen[0].en && mergedThirteen[1].en == thirteen[1].en, "13 词时原始文本应保持不变")
    }

    /// 间隔必须严格小于 0.9 秒。
    static func testGapBoundary() {
        let justUnder = [
            cue(0, 0.0, 1.0, "Hello"),
            cue(1, 1.89, 2.0, "there"),
        ]
        check(SubtitleSegmenter.merge(justUnder).count == 1, "间隔 0.89s 应允许合并")

        let exactBoundary = [
            // 使用二进制可精确表示的 0.0 -> 0.9，避免 1.9 - 1.0 的浮点误差把 0.9 算成 0.8999999999999999。
            cue(0, 0.0, 0.0, "Hello"),
            cue(1, 0.9, 1.0, "there"),
        ]
        check(SubtitleSegmenter.merge(exactBoundary).count == 2, "间隔 0.9s 应拒绝合并")
    }

    /// 单条原始字幕即便超过 15 词也不拆，也不能与相邻行合并。
    static func testLongOriginalCueIsNotSplit() {
        let longText = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen"
        let raw = [
            cue(0, 0.0, 1.0, "Hello"),
            cue(1, 1.1, 5.0, longText),
            cue(2, 5.1, 6.0, "Goodbye"),
        ]
        let merged = SubtitleSegmenter.merge(raw)
        check(merged.count == 3, "16 词原始字幕不应被合并或拆分，实际 \(merged.count)")
        check(merged[1].en == longText, "16 词原始字幕文本应原样保留")
        check(merged[1].start == 1.1 && merged[1].end == 5.0, "16 词原始字幕时间应保持不变")
        check(SubtitleSegmenter.englishWordCount(merged[1].en) == 16, "原始长句应保持 16 词")
    }

    /// 句末标点后面带引号/括号时仍应判为句末，不能继续合并。
    static func testTrailingQuoteDoesNotMerge() {
        let raw = [
            cue(0, 0.0, 1.0, "\"Hello.\""),
            cue(1, 1.1, 2.0, "friend"),
            cue(2, 2.1, 3.0, "(真的吗？)"),
            cue(3, 3.1, 4.0, "ok"),
        ]
        let merged = SubtitleSegmenter.merge(raw)
        check(merged.count == 4, "带引号/括号的句末标点不应合并，实际 \(merged.count)")
    }

    /// 缩写、连字符词各算一个词，数字按一个 token 计数。
    static func testEnglishWordCounting() {
        check(SubtitleSegmenter.englishWordCount("don't") == 1, "don't 应为 1 词")
        check(SubtitleSegmenter.englishWordCount("it's") == 1, "it's 应为 1 词")
        check(SubtitleSegmenter.englishWordCount("t-shirt") == 1, "t-shirt 应为 1 词")
        check(SubtitleSegmenter.englishWordCount("one two-three 123") == 3, "普通词/连字符/数字总计应为 3 词")
        check(SubtitleSegmenter.englishWordCount("don't it's t-shirt 123") == 4, "混合文本应计为 4 词")
    }

    /// 首次启动清空旧录音并写版本；再次启动不能删除新录音，也不能碰其他数据。
    static func testPurgeOldRecordingsMigration() {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("shadow-reading-seg-\(UUID().uuidString)", isDirectory: true)
        let suite = "shadow-reading-seg-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            check(false, "无法创建测试 UserDefaults")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: temp)
        }
        do {
            let recordings = temp.appendingPathComponent("Recordings", isDirectory: true)
            try fm.createDirectory(at: recordings, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: recordings.appendingPathComponent("old.m4a"))

            let localMedia = temp.appendingPathComponent("LocalMedia", isDirectory: true)
            try fm.createDirectory(at: localMedia, withIntermediateDirectories: true)
            try Data([4]).write(to: localMedia.appendingPathComponent("keep.mp4"))
            let subtitleCache = temp.appendingPathComponent("SubtitleCache", isDirectory: true)
            try fm.createDirectory(at: subtitleCache, withIntermediateDirectories: true)
            try Data([5]).write(to: subtitleCache.appendingPathComponent("keep.srt"))
            let favorites = temp.appendingPathComponent("favorites.json")
            try Data("[]".utf8).write(to: favorites)

            let first = SubtitleSegmentationMigration.purgeOldRecordingsIfNeeded(
                defaults: defaults,
                fileManager: fm,
                documentsURL: temp
            )
            check(first, "首次迁移应执行")
            check(defaults.integer(forKey: SubtitleSegmentationMigration.defaultsKey) == SubtitleSegmentationMigration.currentVersion, "迁移成功后应写入版本号")
            check(!fm.fileExists(atPath: recordings.appendingPathComponent("old.m4a").path), "旧录音应被删除")
            let remaining = (try? fm.contentsOfDirectory(at: recordings, includingPropertiesForKeys: nil)) ?? []
            check(remaining.isEmpty, "Recordings 应保留为空目录")
            check(fm.fileExists(atPath: localMedia.appendingPathComponent("keep.mp4").path), "不得删除 LocalMedia")
            check(fm.fileExists(atPath: subtitleCache.appendingPathComponent("keep.srt").path), "不得删除 SubtitleCache")
            check(fm.fileExists(atPath: favorites.path), "不得删除 favorites.json")

            let newRecording = recordings.appendingPathComponent("line-0.m4a")
            try Data([6]).write(to: newRecording)
            let second = SubtitleSegmentationMigration.purgeOldRecordingsIfNeeded(
                defaults: defaults,
                fileManager: fm,
                documentsURL: temp
            )
            check(!second, "版本已写入后不应再次清理")
            check(fm.fileExists(atPath: newRecording.path), "迁移后的新录音应保留")
        } catch {
            check(false, "录音迁移测试准备失败：\(error)")
        }
    }

    /// Documents 不可用时必须返回 false 且不能提前写版本号。
    static func testPurgeRecordingsFailureKeepsVersionUnset() {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("shadow-reading-seg-bad-\(UUID().uuidString)")
        let suite = "shadow-reading-seg-bad-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            check(false, "无法创建失败场景 UserDefaults")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: temp)
        }
        do {
            // documentsURL 指向一个文件，createDirectory(<file>/Recordings) 必然失败。
            try Data([7]).write(to: temp)
            let result = SubtitleSegmentationMigration.purgeOldRecordingsIfNeeded(
                defaults: defaults,
                fileManager: fm,
                documentsURL: temp
            )
            check(!result, "Documents 不可用时迁移应失败")
            check(defaults.integer(forKey: SubtitleSegmentationMigration.defaultsKey) == 0, "失败时不得写入版本号")
        } catch {
            check(false, "失败场景测试准备失败：\(error)")
        }
    }

    /// 真实 Love Monster SRT：只允许更少合并，不允许产生比原始更长的新句，也不能再出现 24 词长句。
    static func testRealLoveMonsterSubtitleRegression() {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sample = repoRoot.appendingPathComponent("media/S01E03. Three-Legged_Race_Day_副本.srt")
        guard let text = try? String(contentsOf: sample, encoding: .utf8) else {
            print("SKIP Love Monster SRT 样本不存在")
            return
        }
        let raw = SRTParser.parse(text)
        let merged = SubtitleSegmenter.merge(raw)
        let rawMax = raw.map { SubtitleSegmenter.englishWordCount($0.en) }.max() ?? 0
        let mergedMax = merged.map { SubtitleSegmenter.englishWordCount($0.en) }.max() ?? 0
        check(merged.count <= raw.count, "新规则只能减少台本行数，不得拆出更多行：raw=\(raw.count) merged=\(merged.count)")
        check(mergedMax <= rawMax, "不得产生比原始最长句更长的合并行：rawMax=\(rawMax) mergedMax=\(mergedMax)")
        check(mergedMax <= 16, "样本中原始最长 16 词，新合并结果不应超过 16 词，实际 \(mergedMax)")
        check(!merged.contains { SubtitleSegmenter.englishWordCount($0.en) >= 24 }, "原先 24 词的过长合并行不应再出现")
        check(merged.count == 76, "样本按新规则应合并为 76 行，实际 \(merged.count)")
    }
}
