import Foundation

@main
struct LearningSubtitlePolicyTests {
    static func main() async {
        startWatchdog()

        testLearningStageLoop()
        testTargetKeywordCounts()
        testStopwordsAreRemovedAndKeywordsStayShort()
        testNounAndVerbBeatLongerAdjectives()
        testOutputFollowsSentenceOrder()
        testAdjacentWordsMergeOnlyAcrossWhitespace()
        testDuplicatesAndTiesAreDeterministic()
        testFallbackCases()
        testPlaybackRateOptions()
        testShortcutAction()

        guard CommandLine.arguments.count >= 2 else {
            check(false, "缺少离线词典 SQLite 路径参数")
            finish("LearningSubtitle")
        }
        await LearningSubtitleKeywordServiceTests.run(
            databaseURL: URL(fileURLWithPath: CommandLine.arguments[1])
        )

        finish("LearningSubtitle")
    }

    private static func testLearningStageLoop() {
        var stage: LearningSubtitleStage = .full
        check(stage.buttonTitle == "开始学习", "正常完整字幕按钮应显示开始学习")
        check(stage.iconName == "graduationcap", "正常完整字幕按钮应使用学习图标")

        stage = LearningSubtitlePolicy.next(after: stage)
        check(stage == .keywords, "开始学习后应进入关键词档")
        check(stage.buttonTitle == "关键词", "关键词档按钮文案应为关键词")

        stage = LearningSubtitlePolicy.next(after: stage)
        check(stage == .hidden, "再切一次应进入隐藏档")
        check(stage.buttonTitle == "隐藏", "隐藏档按钮文案应为隐藏")

        stage = LearningSubtitlePolicy.next(after: stage)
        check(stage == .full, "隐藏后应回到完整并退出学习模式")
    }

    private static func testTargetKeywordCounts() {
        check(LearningKeywordExtractor.targetKeywordCount(for: 0) == 2, "0–9 词句的目标数应为 2，候选不足时再自然保底")
        check(LearningKeywordExtractor.targetKeywordCount(for: 3) == 2, "1–9 词句应优先保留 2 个关键词")
        check(LearningKeywordExtractor.targetKeywordCount(for: 4) == 2, "4 词句应保留 2 个关键词")
        check(LearningKeywordExtractor.targetKeywordCount(for: 9) == 2, "9 词句应保留 2 个关键词")
        check(LearningKeywordExtractor.targetKeywordCount(for: 10) == 3, "10 词句应保留 3 个关键词")
        check(LearningKeywordExtractor.targetKeywordCount(for: 13) == 3, "13 词句应保留 3 个关键词")
        check(LearningKeywordExtractor.targetKeywordCount(for: 14) == 4, "14+ 词句最多保留 4 个关键词")
        check(LearningKeywordExtractor.targetKeywordCount(for: 40) == 4, "长句也不得超过 4 个关键词")
    }

    private static func testStopwordsAreRemovedAndKeywordsStayShort() {
        let sentence = "We have fun games planned, plenty of pineapple treats, and then it's time to follow."
        let hint = LearningKeywordExtractor.hint(for: sentence) { _ in nil }
        let tokens = wordTokens(hint)

        check(!tokens.isEmpty, "长句应返回非空关键词")
        check(tokens.count <= LearningKeywordExtractor.maxKeywords, "关键词总数不得超过 4")
        for forbidden in ["we", "have", "of", "and", "then", "it's", "to", "the"] {
            check(!tokens.contains(forbidden), "功能词不应出现在关键词：\(forbidden)")
        }
        check(!hint.contains("···"), "关键词模式不应保留功能词占位点")
        check(!hint.contains("pineapple treats,"), "关键词不应保留原句逗号")
        check(wordTokens(hint).count < wordTokens(sentence).count, "关键词应明显少于原句词数")

        let stable = LearningKeywordExtractor.hint(for: sentence) { _ in nil }
        check(hint == stable, "相同句子和元数据的 fallback 必须稳定")
        check(hint == "planned · plenty · pineapple treats", "无词典信息时 fallback 应确定：\(hint)")
    }

    private static func testNounAndVerbBeatLongerAdjectives() {
        let metadata: [String: LearningKeywordMetadata] = [
            "extraordinary": meta(.adjective),
            "cat": meta(.noun),
            "silently": meta(.adverb),
            "vanished": meta(.verb),
        ]
        let hint = LearningKeywordExtractor.hint(for: "The extraordinary cat silently vanished.") {
            metadata[$0]
        }
        check(hint == "cat · vanished", "词性优先于长度：应选名词和动词，实际：\(hint)")
        check(!hint.localizedCaseInsensitiveContains("extraordinary"), "长形容词不应压过核心名词/动词")
    }

    private static func testOutputFollowsSentenceOrder() {
        let metadata: [String: LearningKeywordMetadata] = [
            "follow": meta(.verb),
            "bouncing": meta(.adjective),
            "ball": meta(.noun),
        ]
        let hint = LearningKeywordExtractor.hint(for: "Follow the bouncing ball.") {
            metadata[$0]
        }
        check(hint == "Follow · ball", "关键词应保持原句顺序：\(hint)")
    }

    private static func testAdjacentWordsMergeOnlyAcrossWhitespace() {
        let metadata: [String: LearningKeywordMetadata] = [
            "pineapple": meta(.noun),
            "treats": meta(.noun),
            "delicious": meta(.adjective),
        ]
        let merged = LearningKeywordExtractor.hint(for: "Pineapple treats are delicious.") { metadata[$0] }
        check(merged == "Pineapple treats", "空白相邻的选中词应合并成自然词组：\(merged)")

        let separated = LearningKeywordExtractor.hint(for: "Pineapple, treats are delicious.") { metadata[$0] }
        check(separated == "Pineapple · treats", "标点两侧的选中词不得错误合并：\(separated)")

        let punctuation = wordTokens("Pineapple, treats are delicious.")
        check(punctuation.count == 4, "测试句 token 基线应稳定")
    }

    private static func testDuplicatesAndTiesAreDeterministic() {
        let metadata: [String: LearningKeywordMetadata] = [
            "apple": meta(.noun),
            "banana": meta(.noun),
        ]
        let duplicate = LearningKeywordExtractor.hint(for: "The apple apple banana.") { metadata[$0] }
        check(duplicate == "apple · banana", "重复词只应保留首次出现：\(duplicate)")
        check(wordTokens(duplicate).filter { $0 == "apple" }.count == 1, "apple 不应重复输出")

        let tieMetadata: [String: LearningKeywordMetadata] = [
            "alpha": meta(.noun),
            "delta": meta(.noun),
            "gamma": meta(.noun),
        ]
        let tie = LearningKeywordExtractor.hint(for: "Alpha delta gamma.") { tieMetadata[$0] }
        check(tie == "Alpha delta", "同分时应保留更靠前的两个词，空白相邻词合并为词组：\(tie)")
    }

    private static func testFallbackCases() {
        check(LearningKeywordExtractor.hint(for: "") { _ in nil } == "", "空句应返回空")
        check(LearningKeywordExtractor.hint(for: "12345 ---") { _ in nil } == "12345 ---", "无英文 token 时应原样返回")

        let stopwordOnly = LearningKeywordExtractor.hint(for: "The and is to of.") { _ in nil }
        check(stopwordOnly == "The", "全功能词句应保留一个最长词兜底：\(stopwordOnly)")

        let contracted = LearningKeywordExtractor.hint(for: "It's fun to play.") { token in
            switch token {
            case "fun": return meta(.adjective)
            case "play": return meta(.verb)
            default: return nil
            }
        }
        check(contracted == "fun · play", "功能缩写和介词应被过滤且保留内容词：\(contracted)")
    }

    private static func testPlaybackRateOptions() {
        check(PlaybackRateOptions.rates == [0.6, 0.75, 0.9, 1.0, 1.2, 1.5], "倍速应固定为六个约定档位")
        check(PlaybackRateOptions.normalized(0.5) == 0.6, "历史 0.5× 应迁移到 0.6×")
        check(PlaybackRateOptions.normalized(1.25) == 1.2, "历史 1.25× 应迁移到最近的 1.2×")
        check(PlaybackRateOptions.normalized(1.75) == 1.5, "历史 1.75× 应迁移到 1.5×")
        check(PlaybackRateOptions.normalized(2.0) == 1.5, "历史 2.0× 应迁移到 1.5×")
        check(PlaybackRateOptions.normalized(0.825) == 0.75, "等距时归一化应取较慢档")
        check(PlaybackRateOptions.normalized(.nan) == 1.0, "非法倍速应回退到 1.0×")
        check(PlaybackRateOptions.normalized(-1) == 1.0, "负倍速应回退到 1.0×")

        check(PlaybackRateOptions.next(after: 0.6) == 0.75, "0.6× 下一档应为 0.75×")
        check(PlaybackRateOptions.next(after: 0.75) == 0.9, "0.75× 下一档应为 0.9×")
        check(PlaybackRateOptions.next(after: 0.9) == 1.0, "0.9× 下一档应为 1.0×")
        check(PlaybackRateOptions.next(after: 1.0) == 1.2, "1.0× 下一档应为 1.2×")
        check(PlaybackRateOptions.next(after: 1.2) == 1.5, "1.2× 下一档应为 1.5×")
        check(PlaybackRateOptions.next(after: 1.5) == 0.6, "1.5× 下一档应回绕到 0.6×")
    }

    private static func testShortcutAction() {
        check(ShortcutAction.allCases.contains(.cycleLearningSubtitle), "快捷键动作应包含学习字幕循环")
        check(
            ShortcutAction.cycleLearningSubtitle.title == "开始学习 / 切换字幕渐隐",
            "学习字幕快捷键标题应清晰"
        )
        check(ShortcutAction.cycleLearningSubtitle.defaultKeys == "l", "学习字幕默认快捷键应为 l")

        let allDefaults = ShortcutAction.allCases.flatMap {
            $0.defaultKeys.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        }
        check(allDefaults.filter { $0 == "l" }.count == 1, "默认快捷键 l 不应与其他动作冲突")
    }

    private static func meta(_ pos: LearningContentPOS...) -> LearningKeywordMetadata {
        LearningKeywordMetadata(partOfSpeech: Set(pos), frequencyRank: nil)
    }

    private static func wordTokens(_ text: String) -> [String] {
        let pattern = #"[A-Za-z]+(?:['’\-][A-Za-z]+)*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.matches(in: text, options: [], range: range).map {
            ns.substring(with: $0.range).lowercased()
        }
    }
}
