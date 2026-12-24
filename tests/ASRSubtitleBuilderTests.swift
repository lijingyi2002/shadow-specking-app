import Foundation

private func asrWordCount(_ text: String) -> Int {
    let pattern = #"[A-Za-z0-9]+(?:['’-][A-Za-z0-9]+)*"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return 0 }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.numberOfMatches(in: text, options: [], range: range)
}

@main
struct ASRSubtitleBuilderTests {
    static func main() {
        startWatchdog()

        testFiltersEmptyPunctuationAndInvalidSegments()
        testShortSegmentsPreserveOrderIDsAndSRT()
        testOverlappingSegmentsAreClamped()
        testPunctuationDivisorsCreateSeparateLines()
        testNaturalBoundaryIsPreferred()
        testS01E05LongSentenceStaysCoherent()
        testLongSegmentsNeverExceedWordLimit()
        testTimeAllocationForLongSegment()
        testSidecarPathsAndLegacyCacheCleanup()
        testSRTFormattingAndTimeClamping()

        finish("ASRSubtitleBuilder")
    }

    /// 空文本、纯标点、无效时间、极短时间段都应该被丢弃。
    static func testFiltersEmptyPunctuationAndInvalidSegments() {
        let raw = [
            ASRSegment(start: 0, end: 1, text: "   "),
            ASRSegment(start: 1, end: 2, text: "..."),
            ASRSegment(start: -3, end: -1, text: "Hello."),
            ASRSegment(start: 3, end: 3.01, text: "Too short"),
            ASRSegment(start: .nan, end: 4, text: "NaN"),
            ASRSegment(start: 5, end: 6, text: "Hello there."),
        ]
        let result = ASRSubtitleBuilder.build(from: raw)
        check(result.lines.count == 1, "应只保留有效文本，实际 \(result.lines.count)")
        check(result.lines.first?.en == "Hello there.", "有效文本不应被改写")
    }

    /// 输入无序时应按时间排序，ID 连续，并输出可解析的 SRT。
    static func testShortSegmentsPreserveOrderIDsAndSRT() {
        let result = ASRSubtitleBuilder.build(from: [
            ASRSegment(start: 5, end: 6, text: "Second."),
            ASRSegment(start: 1, end: 2, text: "First?"),
        ])
        check(result.lines.count == 2, "应保留 2 条，实际 \(result.lines.count)")
        check(result.lines.map(\.id) == [0, 1], "ID 应连续从 0 开始")
        check(result.lines.map(\.en) == ["First?", "Second."], "应按时间排序")
        check(result.lines[0].start == 1 && result.lines[0].end == 2, "第一条时间不应改变")
        check(result.lines[1].start == 5 && result.lines[1].end == 6, "第二条时间不应改变")
        check(result.srt.contains("1\n00:00:01,000 --> 00:00:02,000\nFirst?\n"), "SRT 应包含第一条字幕")
        check(result.srt.contains("2\n00:00:05,000 --> 00:00:06,000\nSecond.\n"), "SRT 应包含第二条字幕")
    }

    /// 原始 ASR 时间段有重叠时，输出必须保持单调、不越界、不重叠。
    static func testOverlappingSegmentsAreClamped() {
        let result = ASRSubtitleBuilder.build(from: [
            ASRSegment(start: 1, end: 3, text: "First."),
            ASRSegment(start: 2, end: 4, text: "Second."),
            ASRSegment(start: 3, end: 5, text: "Third."),
        ])
        check(result.lines.count == 3, "三条有效字幕都应保留，实际 \(result.lines.count)")
        for index in 1..<result.lines.count {
            check(result.lines[index].start >= result.lines[index - 1].end - 1e-9, "第 \(index) 条与上一条重叠")
        }
        check(result.lines.allSatisfy { $0.start >= 0 && $0.end >= $0.start }, "时间不得为负或倒置")
    }

    /// 句末标点应该优先把同一 ASR 段拆成独立字幕。
    static func testPunctuationDivisorsCreateSeparateLines() {
        let result = ASRSubtitleBuilder.build(from: [
            ASRSegment(start: 0, end: 4, text: "Hello there. How are you?"),
        ])
        check(result.lines.count == 2, "两句话应拆成两条，实际 \(result.lines.count)")
        check(result.lines.map(\.en) == ["Hello there.", "How are you?"], "句末标点应作为优先切分点")
        check(result.lines[0].end <= result.lines[1].start + 1e-9, "拆分后的时间应连续不重叠")
    }

    /// 超过 15 词时优先在逗号/连接词附近切，而不是盲目按词数中点切。
    static func testNaturalBoundaryIsPreferred() {
        let text = "One two three, four five six seven, nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen"
        let result = ASRSubtitleBuilder.build(from: [
            ASRSegment(start: 0, end: 10, text: text),
        ])
        check(result.lines.count == 2, "16 词应拆成 2 条，实际 \(result.lines.count)")
        check(result.lines.first?.en == "One two three, four five six seven,", "应优先在靠近均衡点的逗号处切分，实际 \(result.lines.first?.en ?? "nil")")
        check(result.lines.allSatisfy { asrWordCount($0.en) <= 15 }, "每一段都应 <=15 词")
    }

    /// S01E05 的 27 词真实 ASR 结果应切成连贯的 13 + 14 两段，不在名词短语中间断句。
    static func testS01E05LongSentenceStaysCoherent() {
        let text = "We have fun games planned, plenty of pineapple treats, and then it's time to follow the pineapple e unicorn float from the Big Pineapple Party Day parade."
        let result = ASRSubtitleBuilder.build(from: [
            ASRSegment(start: 101.70, end: 110.88, text: text),
        ])
        let counts = result.lines.map { asrWordCount($0.en) }
        check(counts == [13, 14], "27 词样本应切成 13+14，实际 \(counts)")
        check(result.lines.first?.en == "We have fun games planned, plenty of pineapple treats, and then it's time", "第一段应在 time 后切分")
        check(result.lines.last?.en == "to follow the pineapple e unicorn float from the Big Pineapple Party Day parade.", "第二段应从 to follow 开始")
        check(result.lines.allSatisfy { asrWordCount($0.en) <= 15 }, "每段都应 <=15 词")
    }

    /// 所有长度的 ASR 结果都必须在生成阶段切成 <=15 词，且 15 词本身不拆。
    static func testLongSegmentsNeverExceedWordLimit() {
        let expected: [Int: [Int]] = [
            15: [15],
            16: [8, 8],
            25: [13, 12],
            30: [15, 15],
            37: [13, 12, 12],
        ]
        for count in [15, 16, 25, 30, 37] {
            let text = (1...count).map { "w\($0)" }.joined(separator: " ")
            let result = ASRSubtitleBuilder.build(from: [
                ASRSegment(start: 0, end: Double(count), text: text),
            ])
            let counts = result.lines.map { asrWordCount($0.en) }
            check(counts == expected[count], "\(count) 词输出应为 \(expected[count] ?? [])，实际 \(counts)")
            check(counts.allSatisfy { $0 <= 15 }, "\(count) 词输入存在超过 15 词的输出：\(counts)")
            check(result.lines.map(\.id) == Array(0..<result.lines.count), "\(count) 词输入 ID 应连续")
        }
    }

    /// 长段拆分后的时间应按词数比例分配，最后一条覆盖原结束时间。
    static func testTimeAllocationForLongSegment() {
        let text = (1...16).map { "w\($0)" }.joined(separator: " ")
        let result = ASRSubtitleBuilder.build(from: [
            ASRSegment(start: 10, end: 26, text: text),
        ])
        check(result.lines.count == 2, "16 词应拆成 2 条，实际 \(result.lines.count)")
        guard result.lines.count == 2 else { return }
        check(abs(result.lines[0].start - 10) < 1e-9, "第一条应从原 start 开始")
        check(result.lines[0].end <= result.lines[1].start + 1e-9, "两条时间不应重叠")
        check(abs(result.lines[1].end - 26) < 1e-9, "最后一条应覆盖原 end")
        check(result.lines.allSatisfy { $0.end > $0.start }, "每条时长必须为正")
    }

    /// ASR 只使用 NAS 侧车命名；旧版本遗留的本地 .asr.srt 应被清理，普通 .srt 不动。
    static func testSidecarPathsAndLegacyCacheCleanup() {
        check(ASRSubtitleBuilder.sidecarPath(for: "/Eason/LoveMonster/S1E05.mp4") == "/Eason/LoveMonster/S1E05.asr.srt", "侧车路径应以 .asr.srt 结尾")
        check(ASRSubtitleBuilder.isASRSubtitlePath("S1E05.asr.srt"), "应识别小写 .asr.srt")
        check(ASRSubtitleBuilder.isASRSubtitlePath("S1E05.ASR.SRT"), "应识别大写 .ASR.SRT")
        check(!ASRSubtitleBuilder.isASRSubtitlePath("S1E05.srt"), "普通 .srt 不能被误判为 ASR 字幕")

        let fm = FileManager.default
        let docs = fm.temporaryDirectory.appendingPathComponent("shadow-reading-asr-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: docs) }
        let cache = docs.appendingPathComponent("SubtitleCache", isDirectory: true)
        do {
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: cache.appendingPathComponent("old-one.asr.srt"))
            try Data("old-upper".utf8).write(to: cache.appendingPathComponent("old-two.ASR.SRT"))
            try Data("keep".utf8).write(to: cache.appendingPathComponent("keep.srt"))
            try Data("other".utf8).write(to: cache.appendingPathComponent("other.txt"))
        } catch {
            check(false, "创建临时测试目录失败：\(error)")
            return
        }

        let first = ASRSubtitleBuilder.removeLegacyLocalASRCaches(documentsURL: docs, fileManager: fm)
        check(first == 2, "应清理 2 个旧 ASR 本地缓存，实际 \(first)")
        check(!fm.fileExists(atPath: cache.appendingPathComponent("old-one.asr.srt").path), "old-one.asr.srt 应被删除")
        check(!fm.fileExists(atPath: cache.appendingPathComponent("old-two.ASR.SRT").path), "old-two.ASR.SRT 应被删除")
        check(fm.fileExists(atPath: cache.appendingPathComponent("keep.srt").path), "普通 keep.srt 不应被删除")
        check(fm.fileExists(atPath: cache.appendingPathComponent("other.txt").path), "非字幕 other.txt 不应被删除")

        let second = ASRSubtitleBuilder.removeLegacyLocalASRCaches(documentsURL: docs, fileManager: fm)
        check(second == 0, "重复清理应返回 0，实际 \(second)")

        let missingDocs = docs.appendingPathComponent("MissingDocuments", isDirectory: true)
        let missing = ASRSubtitleBuilder.removeLegacyLocalASRCaches(documentsURL: missingDocs, fileManager: fm)
        check(missing == 0, "SubtitleCache 不存在时应返回 0，实际 \(missing)")
    }

    /// SRT 时间格式和负数夹紧。
    static func testSRTFormattingAndTimeClamping() {
        check(ASRSubtitleBuilder.srtTime(-1) == "00:00:00,000", "负时间应夹紧到 0")
        check(ASRSubtitleBuilder.srtTime(1.234) == "00:00:01,234", "毫秒格式错误")
        check(ASRSubtitleBuilder.srtTime(3661.002) == "01:01:01,002", "小时格式错误")
        let lines = [
            SubtitleLine(id: 0, start: 0.5, end: 1.5, en: "Hello.", cn: nil),
            SubtitleLine(id: 1, start: 2, end: 3, en: "World.", cn: nil),
        ]
        let srt = ASRSubtitleBuilder.srt(from: lines)
        check(srt.hasPrefix("1\n00:00:00,500 --> 00:00:01,500\nHello.\n"), "SRT 前缀不正确：\(srt)")
        check(srt.contains("\n\n2\n00:00:02,000 --> 00:00:03,000\nWorld.\n"), "SRT 条数/序号不正确：\(srt)")
    }
}
