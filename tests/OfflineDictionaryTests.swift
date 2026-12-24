import Foundation
import SQLite3

@main
struct OfflineDictionaryTests {
    static func main() async {
        startWatchdog()

        guard CommandLine.arguments.count >= 2 else {
            check(false, "缺少离线词典 SQLite 路径参数")
            finish("OfflineDictionary")
        }
        let databaseURL = URL(fileURLWithPath: CommandLine.arguments[1])
        check(FileManager.default.fileExists(atPath: databaseURL.path), "离线词典数据库应存在")

        let service = OfflineDictionaryService(databaseURL: databaseURL)
        testDatabaseMetadata(url: databaseURL)
        testCommonWordFields(service)
        testNormalizationAndUnknown(service)
        testInflectedForms(service)
        testIndependentHeadwords(service)
        testMissingBaseDefinitionsStayHeadwords(service)
        testCompoundFormLabels(service)
        testExamples(service)
        await testDictionaryServiceOfflineFirst(service: service)

        finish("OfflineDictionary")
    }

    private static func testDatabaseMetadata(url: URL) {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        check(sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, "数据库应可只读打开")
        guard let database else { return }
        defer { sqlite3_close(database) }

        check(scalarInt(database, "PRAGMA user_version") == 1, "schema user_version 应为 1")
        check(scalarText(database, "SELECT value FROM metadata WHERE key='schema_version'") == "1", "metadata schema_version 应为 1")
        check(scalarText(database, "SELECT value FROM metadata WHERE key='ecdict_license'") == "MIT", "ECDICT 许可应记录为 MIT")
        check(scalarInt(database, "SELECT count(*) FROM words") >= 38_000, "常用词词条应不少于 38,000")
        check(scalarInt(database, "SELECT count(*) FROM forms") >= 28_000, "词形映射应不少于 28,000")
        check(scalarInt(database, "SELECT count(*) FROM examples") >= 25_000, "本地例句应不少于 25,000")
        check(scalarText(database, "PRAGMA integrity_check") == "ok", "SQLite integrity_check 应为 ok")
    }

    private static func testCommonWordFields(_ service: OfflineDictionaryService) {
        guard let apple = service.lookup("apple") else {
            check(false, "apple 应在离线词典中")
            return
        }
        check(apple.word == "apple", "apple 规范词条应为 apple")
        check(apple.translation.contains("苹果"), "apple 应有中文释义")
        check(apple.definitions.contains { $0.text.lowercased().contains("fruit") }, "apple 应有英文释义")
        check(apple.definitions.contains { !$0.partOfSpeech.isEmpty }, "apple 英文释义应解析出词性")
        check(apple.phonetic?.isEmpty == false, "apple 应有音标")
        check(apple.collinsStars == 3, "apple Collins 星级应为 3")
        check(apple.isOxford3000, "apple 应为 Oxford 3000")
        check(apple.examTagLabels.contains("中考"), "apple 应带中考标签")
        check(apple.examTagLabels.contains("高考"), "apple 应带高考标签")
        check(apple.bncRank == 2446, "apple BNC 排名应为 2446")
        check(apple.modernFrequencyRank == 2695, "apple 现代语料排名应为 2695")

        guard let love = service.lookup("love") else {
            check(false, "love 应在离线词典中")
            return
        }
        check(!love.translation.isEmpty, "love 应有中文释义")
        check(love.collinsStars == 5 && love.isOxford3000, "love 应带 Collins 5 和 Oxford 3000")
    }

    private static func testNormalizationAndUnknown(_ service: OfflineDictionaryService) {
        check(service.lookup("LOVE.")?.word == "love", "查询应忽略大小写和首尾标点")
        check(service.lookup("  Love!!  ")?.word == "love", "查询应清理首尾空白与标点")
        check(service.lookup("zzzznotadictionaryword") == nil, "不存在的词应返回 nil")
        check(service.lookup("") == nil, "空查询应返回 nil")
    }

    private static func testInflectedForms(_ service: OfflineDictionaryService) {
        guard let go = service.lookup("go") else {
            check(false, "go 应在离线词典中")
            return
        }
        check(go.inflections.first { $0.code == "p" }?.forms.contains("went") == true, "go 过去式应含 went")
        check(go.inflections.first { $0.code == "d" }?.forms.contains("gone") == true, "go 过去分词应含 gone")
        check(go.inflections.first { $0.code == "i" }?.forms.contains("going") == true, "go 现在分词应含 going")
        check(go.inflections.first { $0.code == "3" }?.forms.contains("goes") == true, "go 第三人称单数应含 goes")

        guard let went = service.lookup("went") else {
            check(false, "went 应通过词形映射命中 go")
            return
        }
        check(went.word == "go", "went 规范词条应为 go")
        check(went.lemma == "go", "went 原形应为 go")
        check(went.matchedForm == "went", "went 应记录 matchedForm")
        check(went.matchedFormKind == "p", "went 词形类型应为 p")
        check(went.matchedFormLabel == "过去式", "went 应显示过去式")

        let children = service.lookup("children")
        check(children?.word == "children", "children 精确词条应保留自身词头")
        check(children?.lemma == "child", "children 的词形关系应指向 child")
        check(children?.matchedForm == "children", "children 应记录词形关系")
        check(children?.matchedFormKind == "s", "children 词形类型应为复数 s")
        check(children?.matchedFormLabel == "复数", "children 应显示复数")
        check(children?.translation.contains("孩子") == true, "children 词卡应保留复数词条释义")

        let saw = service.lookup("saw")
        check(saw?.word == "saw" && saw?.lemma == "saw", "saw 是有独立义项的词头，不应重定向")
        check(saw?.translation.contains("锯子") == true, "saw 词卡不能丢失自身名词/动词义项")
        check(saw?.definitions.contains { $0.text.lowercased().contains("hand tool") } == true, "saw 应保留锯子的英文释义")

        let happier = service.lookup("happier")
        check(happier?.word == "happy", "happier 应反查到 happy")
        check(happier?.matchedFormKind == "r" && happier?.matchedFormLabel == "比较级", "happier 应为比较级")

        let gave = service.lookup("gave")
        check(gave?.word == "give", "gave 应反查到 give")
        check(gave?.matchedFormKind == "p", "gave 词形类型应为过去式 p")
    }

    private static func testIndependentHeadwords(_ service: OfflineDictionaryService) {
        let expected: [(word: String, translation: String)] = [
            ("number", "数字"),
            ("building", "建筑物"),
            ("meeting", "会议"),
            ("ground", "地面"),
            ("later", "以后"),
            ("better", "较好"),
            ("evening", "傍晚"),
            ("left", "左边"),
            ("saw", "锯子"),
        ]
        for item in expected {
            let entry = service.lookup(item.word)
            check(entry?.word == item.word, "\(item.word) 应保留自身词头")
            check(entry?.lemma == item.word, "\(item.word) 不应被误标为其他词形")
            check(entry?.translation.contains(item.translation) == true, "\(item.word) 应返回自身释义")
        }

        let numberExamples = service.lookup("number")?.examples.map { $0.sentence.lowercased() } ?? []
        check(numberExamples.contains { $0.contains("number") }, "number 应拥有包含 number 的例句")
        let numbExamples = service.lookup("numb")?.examples.map { $0.sentence.lowercased() } ?? []
        check(!numbExamples.contains { $0.contains("number") }, "numb 不应占有 number 的例句")

        let groundExamples = service.lookup("ground")?.examples.map { $0.sentence.lowercased() } ?? []
        check(groundExamples.contains { $0.contains("ground") }, "ground 应拥有包含 ground 的例句")
        let grindExamples = service.lookup("grind")?.examples.map { $0.sentence.lowercased() } ?? []
        check(!grindExamples.contains { $0.contains("ground") }, "grind 不应占有 ground 的例句")
    }

    private static func testMissingBaseDefinitionsStayHeadwords(_ service: OfflineDictionaryService) {
        for word in ["panicked", "revered", "spiraling", "expedited"] {
            let entry = service.lookup(word)
            check(entry?.word == word, "\(word) 应保留自身词头")
            check(entry?.lemma == word, "\(word) 的原形缺失释义时不得建立错误关系")
            check(entry?.matchedForm == nil, "\(word) 不应显示错误原形提示")
        }
    }

    private static func testCompoundFormLabels(_ service: OfflineDictionaryService) {
        check(OfflineDictionaryService.formTitle(for: "dp") == "过去式与过去分词", "dp 应有组合词形标签")
        check(OfflineDictionaryService.formTitle(for: "pd") == "过去式与过去分词", "pd 应有组合词形标签")
        check(OfflineDictionaryService.formTitle(for: "s3") == "复数与第三人称单数", "s3 应有组合词形标签")
        check(OfflineDictionaryService.formTitle(for: "3s") == "复数与第三人称单数", "3s 应有组合词形标签")

        let advantages = service.lookup("advantages")
        check(advantages?.lemma == "advantage" && advantages?.matchedFormKind == "s3", "advantages 应保留 s3 组合关系")
        check(advantages?.matchedFormLabel == "复数与第三人称单数", "advantages 应展示组合词形中文标签")
    }

    private static func testExamples(_ service: OfflineDictionaryService) {
        guard let apple = service.lookup("apple") else {
            check(false, "apple 应有本地例句")
            return
        }
        check(!apple.examples.isEmpty, "apple 应有本地例句")
        check(apple.examples.count <= 3, "每个词最多展示 3 条例句")
        check(apple.examples.contains { $0.source == "Tatoeba" && $0.translation?.isEmpty == false }, "apple 应有带中文的 Tatoeba 例句")
        check(apple.examples.contains { $0.attribution?.contains("tatoeba.org") == true }, "Tatoeba 例句应保留逐句 attribution")

        for word in ["love", "run", "monster"] {
            let entry = service.lookup(word)
            check(entry?.examples.isEmpty == false, "\(word) 应有本地例句")
            let clauses = entry?.examples.map { $0.sentence.lowercased() } ?? []
            check(Set(clauses).count == clauses.count, "\(word) 的例句不应重复")
            check(entry?.examples.allSatisfy { !$0.source.isEmpty } == true, "\(word) 例句应标记来源")
        }

        if let child = service.lookup("child") {
            check(!child.examples.isEmpty, "child 应有自己的本地例句")
            check(!child.examples.contains { $0.sentence.lowercased().contains(" kids ") }, "child 不应展示只含近义词 kids 的无关例句")
        } else {
            check(false, "child 应在离线词典中")
        }
        if let children = service.lookup("children") {
            check(children.examples.contains { $0.sentence.lowercased().contains("children") }, "children 应拥有包含 children 的自身例句")
        } else {
            check(false, "children 应在离线词典中")
        }
    }

    private static func testDictionaryServiceOfflineFirst(service: OfflineDictionaryService) async {
        let result = await DictionaryService.lookup("apple", offline: service)
        check(result.source == .offline, "DictionaryService 对本地命中应返回 offline")
        check(result.offline?.word == "apple", "DictionaryService 应返回本地 apple 词条")
        check(result.onlineSenses.isEmpty, "本地命中时不应请求或混入在线 senses")

        let normalized = await DictionaryService.lookup("LOVE.", offline: service)
        check(normalized.source == .offline && normalized.offline?.word == "love", "DictionaryService 应复用离线归一化")
    }

    private static func scalarInt(_ database: OpaquePointer, _ sql: String) -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return -1 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private static func scalarText(_ database: OpaquePointer, _ sql: String) -> String {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return "" }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let text = sqlite3_column_text(statement, 0) else { return "" }
        return String(cString: text)
    }
}
