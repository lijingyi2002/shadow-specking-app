import Foundation

enum LearningSubtitleKeywordServiceTests {
    static func run(databaseURL: URL) async {
        let dictionary = OfflineDictionaryService(databaseURL: databaseURL)
        let service = LearningSubtitleKeywordService(dictionary: dictionary)

        let apple = service.metadata(for: "apple")
        check(apple?.partOfSpeech.contains(.noun) == true, "apple 的离线词典元数据应包含名词")
        check(apple?.primaryPartOfSpeech == .noun, "apple 的主词性应为名词")
        check(apple?.frequencyRank == 2446, "apple 词频应取 BNC 2446 与现代语料 2695 的较小值")

        let sentence = "We have fun games planned, plenty of pineapple treats, and then it's time to follow."
        check(service.cachedHint(for: sentence) == nil, "首次查询前不应命中关键词缓存")
        let first = await service.hintAsync(for: sentence)
        let cached = service.cachedHint(for: sentence)
        let second = await service.hintAsync(for: sentence)

        check(!first.isEmpty, "真实句子应返回非空关键词")
        check(first == second, "重复查询应返回完全一致的关键词")
        check(cached == first, "hintAsync 完成后应写入整句缓存")
        check(!first.contains("···"), "真实关键词不应包含占位点")

        let parts = first.components(separatedBy: LearningKeywordExtractor.separator).filter { !$0.isEmpty }
        let tokens = wordTokens(first)
        check(parts.count >= 1 && parts.count <= 4, "真实句应输出 1–4 个语义块，实际：\(first)")
        check(tokens.count >= 2 && tokens.count <= 4, "14+ 词句应选 2–4 个实义词，实际：\(first)")
        for forbidden in ["to", "the", "and", "of", "is", "it's", "have"] {
            check(!tokens.contains(forbidden), "真实词典关键词不应包含功能词：\(forbidden)")
        }

        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shadow-reading-missing-\(UUID().uuidString).sqlite")
        let missingDictionary = OfflineDictionaryService(
            databaseURL: missingURL
        )
        let missingService = LearningSubtitleKeywordService(dictionary: missingDictionary)
        let fallback = await missingService.hintAsync(for: sentence)
        let expectedFallback = LearningSubtitleKeywordService.fallbackHint(for: sentence)
        check(fallback == expectedFallback, "词典缺失时服务应返回确定的纯规则 fallback")
        check(!fallback.isEmpty, "词典缺失时 fallback 也不能为空")
        check(!fallback.contains("···"), "词典缺失时 fallback 不应使用点占位")

        let empty = await service.hintAsync(for: "")
        check(empty.isEmpty, "空句不应生成关键词")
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
