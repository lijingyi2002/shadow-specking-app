import Foundation
import SQLite3

struct OfflineDictionaryDefinition: Identifiable, Hashable {
    let id: String
    let partOfSpeech: String
    let text: String
}

struct OfflineDictionaryInflection: Identifiable, Hashable {
    let code: String
    let label: String
    let forms: [String]

    var id: String { code }
    var displayText: String { "\(label)：\(forms.joined(separator: " / "))" }
}

struct OfflineDictionaryExample: Identifiable, Hashable {
    let id: String
    let sentence: String
    let translation: String?
    let source: String
    let attribution: String?
}

struct OfflineDictionaryEntry: Identifiable, Hashable {
    let word: String
    let displayWord: String
    let lemma: String
    let matchedForm: String?
    let matchedFormKind: String?
    let phonetic: String?
    let translation: String
    let definitions: [OfflineDictionaryDefinition]
    let collinsStars: Int
    let isOxford3000: Bool
    let tags: [String]
    let bncRank: Int?
    let modernFrequencyRank: Int?
    let inflections: [OfflineDictionaryInflection]
    let examples: [OfflineDictionaryExample]

    var id: String { "\(word)|\(matchedForm ?? "")" }

    var matchedFormLabel: String? {
        guard let matchedFormKind, !matchedFormKind.isEmpty else { return nil }
        return OfflineDictionaryService.formTitle(for: matchedFormKind)
    }

    var examTagLabels: [String] {
        tags.map { OfflineDictionaryService.examTagTitle(for: $0) }
    }

    var hasMetadata: Bool {
        collinsStars > 0 || isOxford3000 || !tags.isEmpty || bncRank != nil || modernFrequencyRank != nil
    }
}

/// 只读离线词典。数据库随 App Bundle 发布，不写入 Documents，也不修改用户的词汇/复习库。
final class OfflineDictionaryService: @unchecked Sendable {
    static let shared = OfflineDictionaryService()

    private static let wordColumns = """
    w.id, w.word, w.display_word, w.lemma, w.phonetic, w.translation, w.definition,
    w.part_of_speech, w.collins, w.oxford, w.tags, w.bnc, w.frq, w.exchange
    """

    private static let formLabels: [String: String] = [
        "p": "过去式",
        "d": "过去分词",
        "i": "现在分词",
        "3": "第三人称单数",
        "r": "比较级",
        "t": "最高级",
        "s": "复数",
        "dp": "过去式与过去分词",
        "pd": "过去式与过去分词",
        "s3": "复数与第三人称单数",
        "3s": "复数与第三人称单数",
    ]

    private static let formOrder = ["p", "d", "i", "3", "r", "t", "s"]

    private static let examTags: [String: String] = [
        "zk": "中考",
        "gk": "高考",
        "cet4": "四级",
        "cet6": "六级",
        "ky": "考研",
        "toefl": "托福",
        "ielts": "雅思",
        "gre": "GRE",
    ]

    let databaseURL: URL?
    private var database: OpaquePointer?
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.offline-dictionary")
    private var cache: [String: OfflineDictionaryEntry] = [:]
    private var cacheOrder: [String] = []
    private var missing: Set<String> = []
    private var missingOrder: [String] = []
    private let cacheLimit = 256
    private let missingLimit = 512

    init(databaseURL: URL? = OfflineDictionaryService.bundledDatabaseURL()) {
        self.databaseURL = databaseURL
        guard let databaseURL else {
            database = nil
            return
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            database = nil
            return
        }
        sqlite3_busy_timeout(handle, 500)
        sqlite3_exec(handle, "PRAGMA query_only=ON", nil, nil, nil)
        database = handle
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    static func bundledDatabaseURL(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "offline_dictionary", withExtension: "sqlite")
    }

    static func normalize(_ rawWord: String) -> String {
        let folded = rawWord
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let removable = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .subtracting(CharacterSet(charactersIn: "'-"))
        return folded
            .trimmingCharacters(in: removable)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func formTitle(for code: String) -> String {
        formLabels[code] ?? (code == "f" ? "词形" : code)
    }

    static func examTagTitle(for code: String) -> String {
        let key = code.lowercased()
        return examTags[key] ?? code.uppercased()
    }

    /// 同步查询：SQLite 查询很小，测试与复习页可立即使用；UI 词卡可调用 `lookupAsync`。
    func lookup(_ rawWord: String) -> OfflineDictionaryEntry? {
        let key = Self.normalize(rawWord)
        guard !key.isEmpty else { return nil }
        return queue.sync { lookupOnQueue(key) }
    }

    func lookupAsync(_ rawWord: String) async -> OfflineDictionaryEntry? {
        let key = Self.normalize(rawWord)
        guard !key.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: lookupOnQueue(key))
            }
        }
    }

    private func lookupOnQueue(_ key: String) -> OfflineDictionaryEntry? {
        if let cached = cache[key] { return cached }
        if missing.contains(key) { return nil }

        guard let database else {
            rememberMissing(key)
            return nil
        }

        let resolved: OfflineDictionaryEntry?
        if let exact = fetchWord(in: database, matching: key) {
            let isInflection = exact.lemma != exact.word
            resolved = makeEntry(
                in: database,
                row: exact,
                matchedForm: isInflection ? exact.word : nil,
                matchedFormKind: isInflection ? Self.lemmaFormKind(from: exact.exchange) : nil
            )
        } else if let formMatch = fetchWord(in: database, throughForm: key) {
            resolved = makeEntry(
                in: database,
                row: formMatch.row,
                matchedForm: key,
                matchedFormKind: formMatch.kind
            )
        } else {
            resolved = nil
        }

        if let resolved {
            if cache[key] == nil {
                if cacheOrder.count >= cacheLimit {
                    let evicted = cacheOrder.removeFirst()
                    cache.removeValue(forKey: evicted)
                }
                cacheOrder.append(key)
            }
            cache[key] = resolved
        } else {
            rememberMissing(key)
        }
        return resolved
    }

    private func rememberMissing(_ key: String) {
        guard missing.insert(key).inserted else { return }
        missingOrder.append(key)
        if missingOrder.count > missingLimit {
            missing.remove(missingOrder.removeFirst())
        }
    }

    private struct WordRow {
        let id: Int64
        let word: String
        let displayWord: String
        let lemma: String
        let phonetic: String
        let translation: String
        let definition: String
        let partOfSpeech: String
        let collins: Int
        let oxford: Bool
        let tags: String
        let bnc: Int
        let frequency: Int
        let exchange: String

        init(_ statement: OpaquePointer, offset: Int32 = 0) {
            id = sqlite3_column_int64(statement, offset)
            word = Self.columnText(statement, offset + 1)
            displayWord = Self.columnText(statement, offset + 2)
            lemma = Self.columnText(statement, offset + 3)
            phonetic = Self.columnText(statement, offset + 4)
            translation = Self.columnText(statement, offset + 5)
            definition = Self.columnText(statement, offset + 6)
            partOfSpeech = Self.columnText(statement, offset + 7)
            collins = Int(sqlite3_column_int(statement, offset + 8))
            oxford = sqlite3_column_int(statement, offset + 9) != 0
            tags = Self.columnText(statement, offset + 10)
            bnc = Int(sqlite3_column_int(statement, offset + 11))
            frequency = Int(sqlite3_column_int(statement, offset + 12))
            exchange = Self.columnText(statement, offset + 13)
        }

        private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
            guard let value = sqlite3_column_text(statement, index) else { return "" }
            return String(cString: value)
        }
    }

    private func fetchWord(in database: OpaquePointer, matching word: String) -> WordRow? {
        let sql = "SELECT \(Self.wordColumns) FROM words w WHERE w.word = ? COLLATE NOCASE LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        bind(word, to: 1, in: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return WordRow(statement)
    }

    private func fetchWord(
        in database: OpaquePointer,
        throughForm form: String
    ) -> (row: WordRow, kind: String)? {
        let sql = """
        SELECT f.kind, \(Self.wordColumns)
        FROM forms f JOIN words w ON w.id = f.word_id
        WHERE f.form = ? COLLATE NOCASE
        LIMIT 1
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        bind(form, to: 1, in: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let row = WordRow(statement, offset: 1)
        let kind = Self.columnText(statement, 0)
        return (row, kind)
    }

    private func makeEntry(
        in database: OpaquePointer,
        row: WordRow,
        matchedForm: String?,
        matchedFormKind: String?
    ) -> OfflineDictionaryEntry {
        let translation = Self.normalizedText(row.translation)
        let definitions = Self.parseDefinitions(row.definition)
        let tags = row.tags.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let phonetic = Self.normalizePhonetic(row.phonetic)

        return OfflineDictionaryEntry(
            word: row.word,
            displayWord: row.displayWord.isEmpty ? row.word : row.displayWord,
            lemma: row.lemma,
            matchedForm: matchedForm,
            matchedFormKind: matchedFormKind,
            phonetic: phonetic.isEmpty ? nil : phonetic,
            translation: translation,
            definitions: definitions,
            collinsStars: max(0, min(5, row.collins)),
            isOxford3000: row.oxford,
            tags: tags,
            bncRank: row.bnc > 0 ? row.bnc : nil,
            modernFrequencyRank: row.frequency > 0 ? row.frequency : nil,
            inflections: Self.parseInflections(row.exchange),
            examples: fetchExamples(in: database, wordID: row.id)
        )
    }

    private func fetchExamples(
        in database: OpaquePointer,
        wordID: Int64
    ) -> [OfflineDictionaryExample] {
        let sql = """
        SELECT ordinal, sentence, translation, source, attribution
        FROM examples WHERE word_id = ? ORDER BY ordinal
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, wordID)

        var result: [OfflineDictionaryExample] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let ordinal = sqlite3_column_int(statement, 0)
            let sentence = Self.columnText(statement, 1)
            guard !sentence.isEmpty else { continue }
            let translation = Self.columnText(statement, 2)
            let source = Self.columnText(statement, 3)
            let attribution = Self.columnText(statement, 4)
            result.append(OfflineDictionaryExample(
                id: "\(wordID)-\(ordinal)",
                sentence: sentence,
                translation: translation.isEmpty ? nil : translation,
                source: source,
                attribution: attribution.isEmpty ? nil : attribution
            ))
        }
        return result
    }

    private func bind(_ value: String, to index: Int32, in statement: OpaquePointer) {
        _ = value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
        }
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: value)
    }

    private static func normalizedText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizePhonetic(_ raw: String) -> String {
        let cleaned = normalizedText(raw)
        return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    private static func parseDefinitions(_ raw: String) -> [OfflineDictionaryDefinition] {
        let text = normalizedText(raw)
        guard !text.isEmpty else { return [] }

        var result: [OfflineDictionaryDefinition] = []
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            var part = ""
            var definition = trimmed
            if let space = trimmed.firstIndex(where: { $0.isWhitespace }) {
                let prefix = String(trimmed[..<space])
                let dottedPart = prefix.hasSuffix(".") && prefix.count <= 6
                let barePart = ["n", "v", "a", "s", "r"].contains(prefix.lowercased())
                if dottedPart || barePart {
                    part = prefix
                    definition = String(trimmed[trimmed.index(after: space)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard !definition.isEmpty else { continue }
            result.append(OfflineDictionaryDefinition(
                id: "\(result.count)-\(part)-\(definition.prefix(24))",
                partOfSpeech: part,
                text: definition
            ))
        }
        return result
    }

    private static func parseInflections(_ exchange: String) -> [OfflineDictionaryInflection] {
        var grouped: [String: [String]] = [:]
        for token in exchange.split(separator: "/") {
            let pieces = token.split(separator: ":", maxSplits: 1).map(String.init)
            guard pieces.count == 2 else { continue }
            let code = pieces[0]
            let form = pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard code != "0", !code.isEmpty, !form.isEmpty else { continue }
            if grouped[code]?.contains(form) == true { continue }
            grouped[code, default: []].append(form)
        }

        var orderedCodes = formOrder.filter { grouped[$0] != nil }
        orderedCodes.append(contentsOf: grouped.keys
            .filter { !formOrder.contains($0) && $0 != "1" }
            .sorted())

        return orderedCodes.compactMap { code in
            guard let forms = grouped[code], !forms.isEmpty else { return nil }
            return OfflineDictionaryInflection(
                code: code,
                label: formTitle(for: code),
                forms: forms
            )
        }
    }

    private static func lemmaFormKind(from exchange: String) -> String? {
        for token in exchange.split(separator: "/") {
            let pieces = token.split(separator: ":", maxSplits: 1).map(String.init)
            if pieces.count == 2, pieces[0] == "1" {
                return pieces[1]
            }
        }
        return nil
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
