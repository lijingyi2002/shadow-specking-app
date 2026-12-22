import Foundation
import SQLite3

struct GlobalVocabEntry: Identifiable, Hashable {
    let word: String
    let videoTitle: String
    let videoPath: String
    let sentence: String
    let sentenceCN: String?
    let count: Int
    let time: Double
    let videoOrder: Int
    let lineIndex: Int

    var id: String { word }
}

enum VocabReviewGrade: Int, CaseIterable {
    case again
    case hard
    case good
    case easy

    var title: String {
        switch self {
        case .again: return "忘记"
        case .hard: return "模糊"
        case .good: return "认识"
        case .easy: return "熟练"
        }
    }
}

struct VocabReviewStats {
    let total: Int
    let due: Int
    let mastered: Int
    let reviewedToday: Int
}

struct VocabReviewOutcome {
    let intervalDays: Int
    let dueAt: Double
    let easeFactor: Double
    let streak: Int
}

/// 跨视频词汇库 + 复习记录（SQLite）。
///
/// 词按「视频首次播放顺序 → 视频内首次出现顺序」聚合；同一个词只保留最早出现的语境。
final class VocabularyStore {
    static let shared = VocabularyStore()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.vocabdb")

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let path = docs.appendingPathComponent("vocabulary.sqlite3").path
        if sqlite3_open(path, &db) != SQLITE_OK {
            print("[VocabDB] open failed")
            db = nil
            return
        }
        migrate()
    }

    deinit {
        sqlite3_close(db)
    }

    private func migrate() {
        guard let db else { return }
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS videos (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            path TEXT NOT NULL,
            video_order INTEGER NOT NULL,
            last_played REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS words (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            word TEXT NOT NULL,
            video_id TEXT NOT NULL,
            video_title TEXT NOT NULL,
            video_path TEXT NOT NULL,
            video_order INTEGER NOT NULL,
            line_index INTEGER NOT NULL,
            time REAL NOT NULL,
            sentence TEXT NOT NULL,
            sentence_cn TEXT,
            occurrences INTEGER NOT NULL,
            UNIQUE(word, video_id)
        );
        CREATE INDEX IF NOT EXISTS idx_words_order ON words(video_order, line_index);
        CREATE TABLE IF NOT EXISTS reviews (
            word TEXT PRIMARY KEY,
            interval_days INTEGER NOT NULL DEFAULT 0,
            review_count INTEGER NOT NULL DEFAULT 0,
            last_reviewed REAL,
            due_at REAL,
            last_known INTEGER NOT NULL DEFAULT 1
        );
        """
        var errorPointer: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorPointer) != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown"
            print("[VocabDB] migrate failed: \(message)")
            sqlite3_free(errorPointer)
        }
        // 兼容旧库：补上完整复习流程需要的 SRS 字段。
        for ddl in [
            "ALTER TABLE reviews ADD COLUMN ease_factor REAL NOT NULL DEFAULT 2.5",
            "ALTER TABLE reviews ADD COLUMN streak INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE reviews ADD COLUMN lapses INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE reviews ADD COLUMN last_grade INTEGER NOT NULL DEFAULT 0",
            "ALTER TABLE reviews ADD COLUMN first_reviewed REAL",
        ] {
            sqlite3_exec(db, ddl, nil, nil, nil)
        }
        // 清掉旧版轻量词形归一产生的截断词（如 everyth）。
        let badStems = [
            "everyth", "someth", "noth", "anyth", "everyon", "someon", "anyon",
            "runn", "mak", "tak", "com", "giv", "liv", "lov", "mov",
            "don", "isn", "aren", "wasn", "weren", "didn", "doesn", "couldn",
            "wouldn", "shouldn", "hasn", "haven", "hadn", "won",
        ]
        let placeholders = Array(repeating: "?", count: badStems.count).joined(separator: ",")
        exec(db, "DELETE FROM words WHERE word IN (\(placeholders));", bindings: badStems)
    }

    func saveVideo(videoID: String, title: String, path: String, lines: [SubtitleLine], vocabulary: [VocabEntry]) {
        queue.sync {
            guard let db else { return }
            let existingOrder = videoOrder(db: db, id: videoID)
            let order: Int
            if let existingOrder {
                order = existingOrder
            } else {
                order = nextVideoOrder(db: db)
            }
            exec(db, """
                INSERT INTO videos(id,title,path,video_order,last_played)
                VALUES(?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title, path=excluded.path, last_played=excluded.last_played;
                """, bindings: [videoID, title, path, String(order), String(Date().timeIntervalSince1970)])
            exec(db, "DELETE FROM words WHERE video_id=?;", bindings: [videoID])
            for item in vocabulary {
                let lineIndex = item.firstLineIndex
                guard lineIndex >= 0, lineIndex < lines.count else { continue }
                let line = lines[lineIndex]
                exec(db, """
                    INSERT OR IGNORE INTO words(word,video_id,video_title,video_path,video_order,line_index,time,sentence,sentence_cn,occurrences)
                    VALUES(?,?,?,?,?,?,?,?,?,?);
                    """, bindings: [
                        item.word, videoID, title, path, String(order), String(lineIndex),
                        String(line.start), line.en, line.cn ?? "", String(item.count),
                    ])
            }
        }
    }

    /// 补全词汇条目的原句中文（词卡翻译完 / 缓存回填）。
    func updateSentenceCNs(_ updates: [(word: String, videoPath: String, sentenceCN: String)]) {
        guard !updates.isEmpty else { return }
        queue.sync {
            guard let db else { return }
            exec(db, "BEGIN;", bindings: [])
            for item in updates {
                exec(db, "UPDATE words SET sentence_cn=? WHERE word=? AND video_id=?;", bindings: [item.sentenceCN, item.word, item.videoPath])
            }
            exec(db, "COMMIT;", bindings: [])
        }
    }

    func allWords() -> [GlobalVocabEntry] {
        queue.sync {
            guard let db else { return [] }
            let sql = """
            SELECT word, video_title, video_path, sentence, sentence_cn, occurrences, time, video_order, line_index
            FROM words ORDER BY video_order ASC, line_index ASC, id ASC;
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            var seen = Set<String>()
            var result: [GlobalVocabEntry] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let word = string(statement, 0)
                if seen.contains(word) { continue }
                seen.insert(word)
                result.append(GlobalVocabEntry(
                    word: word,
                    videoTitle: string(statement, 1),
                    videoPath: string(statement, 2),
                    sentence: string(statement, 3),
                    sentenceCN: string(statement, 4),
                    count: Int(sqlite3_column_int(statement, 5)),
                    time: sqlite3_column_double(statement, 6),
                    videoOrder: Int(sqlite3_column_int(statement, 7)),
                    lineIndex: Int(sqlite3_column_int(statement, 8))
                ))
            }
            return result
        }
    }

    func reviewQueue(limit: Int = 20) -> [GlobalVocabEntry] {
        let all = allWords()
        let statuses = reviewStatuses()
        let now = Date().timeIntervalSince1970
        let due = all.filter { entry in
            guard let status = statuses[entry.word] else { return true }
            return status.dueAt <= now
        }
        let reviewedDue = due.filter { statuses[$0.word] != nil }
        let newWords = due.filter { statuses[$0.word] == nil }
        return Array((reviewedDue + newWords).prefix(max(0, limit)))
    }

    func reviewStats() -> VocabReviewStats {
        let all = allWords()
        let statuses = reviewStatuses()
        let now = Date().timeIntervalSince1970
        let startOfDay = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        var due = 0
        var mastered = 0
        var reviewedToday = 0
        for entry in all {
            guard let status = statuses[entry.word] else {
                due += 1
                continue
            }
            if status.dueAt <= now { due += 1 }
            if status.intervalDays >= 21 || status.streak >= 3 { mastered += 1 }
            if status.lastReviewed >= startOfDay { reviewedToday += 1 }
        }
        return VocabReviewStats(total: all.count, due: due, mastered: mastered, reviewedToday: reviewedToday)
    }

    @discardableResult
    func recordReview(word: String, grade: VocabReviewGrade) -> VocabReviewOutcome? {
        var result: VocabReviewOutcome?
        queue.sync {
            guard let db else { return }
            let now = Date().timeIntervalSince1970
            let old = reviewStatus(db: db, word: word)
            let previousInterval = max(0, old?.intervalDays ?? 0)
            var ease = old?.easeFactor ?? 2.5
            var streak = old?.streak ?? 0
            var lapses = old?.lapses ?? 0
            var interval = previousInterval
            switch grade {
            case .again:
                ease = max(1.3, ease - 0.2)
                streak = 0
                lapses += 1
                interval = 0
            case .hard:
                ease = max(1.3, ease - 0.15)
                streak += 1
                interval = max(1, Int((Double(max(previousInterval, 1)) * 1.2).rounded()))
            case .good:
                streak += 1
                interval = previousInterval == 0 ? 1 : max(1, Int((Double(previousInterval) * ease).rounded()))
            case .easy:
                ease = min(3.0, ease + 0.15)
                streak += 1
                interval = previousInterval == 0 ? 2 : max(2, Int((Double(previousInterval) * ease * 1.3).rounded()))
            }
            interval = min(interval, 180)
            let due = grade == .again ? now + 600 : now + Double(interval) * 86400
            let lastKnown = (grade == .good || grade == .easy) ? 1 : 0
            let count = (old?.reviewCount ?? 0) + 1
            exec(db, """
                INSERT INTO reviews(word,interval_days,review_count,last_reviewed,due_at,last_known,ease_factor,streak,lapses,last_grade,first_reviewed)
                VALUES(?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(word) DO UPDATE SET
                    interval_days=excluded.interval_days,
                    review_count=reviews.review_count + 1,
                    last_reviewed=excluded.last_reviewed,
                    due_at=excluded.due_at,
                    last_known=excluded.last_known,
                    ease_factor=excluded.ease_factor,
                    streak=excluded.streak,
                    lapses=excluded.lapses,
                    last_grade=excluded.last_grade,
                    first_reviewed=COALESCE(reviews.first_reviewed, excluded.first_reviewed);
                """, bindings: [
                    word, String(interval), String(count), String(now), String(due), String(lastKnown),
                    String(ease), String(streak), String(lapses), String(grade.rawValue),
                    String(old?.firstReviewed ?? now),
                ])
            result = VocabReviewOutcome(intervalDays: interval, dueAt: due, easeFactor: ease, streak: streak)
        }
        return result
    }

    private struct ReviewStatus {
        let intervalDays: Int
        let reviewCount: Int
        let dueAt: Double
        let easeFactor: Double
        let streak: Int
        let lapses: Int
        let lastReviewed: Double
        let lastGrade: Int
        let firstReviewed: Double
    }

    private func reviewStatuses() -> [String: ReviewStatus] {
        guard let db else { return [:] }
        var result: [String: ReviewStatus] = [:]
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT word,interval_days,review_count,due_at,ease_factor,streak,lapses,last_reviewed,last_grade,first_reviewed FROM reviews;", -1, &statement, nil) == SQLITE_OK else { return [:] }
        while sqlite3_step(statement) == SQLITE_ROW {
            result[string(statement, 0)] = ReviewStatus(
                intervalDays: Int(sqlite3_column_int(statement, 1)),
                reviewCount: Int(sqlite3_column_int(statement, 2)),
                dueAt: sqlite3_column_double(statement, 3),
                easeFactor: sqlite3_column_double(statement, 4),
                streak: Int(sqlite3_column_int(statement, 5)),
                lapses: Int(sqlite3_column_int(statement, 6)),
                lastReviewed: sqlite3_column_double(statement, 7),
                lastGrade: Int(sqlite3_column_int(statement, 8)),
                firstReviewed: sqlite3_column_double(statement, 9)
            )
        }
        return result
    }

    private func reviewStatus(db: OpaquePointer, word: String) -> ReviewStatus? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT interval_days,review_count,due_at,ease_factor,streak,lapses,last_reviewed,last_grade,first_reviewed FROM reviews WHERE word=?;", -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(statement, 1, word, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return ReviewStatus(
            intervalDays: Int(sqlite3_column_int(statement, 0)),
            reviewCount: Int(sqlite3_column_int(statement, 1)),
            dueAt: sqlite3_column_double(statement, 2),
            easeFactor: sqlite3_column_double(statement, 3),
            streak: Int(sqlite3_column_int(statement, 4)),
            lapses: Int(sqlite3_column_int(statement, 5)),
            lastReviewed: sqlite3_column_double(statement, 6),
            lastGrade: Int(sqlite3_column_int(statement, 7)),
            firstReviewed: sqlite3_column_double(statement, 8)
        )
    }

    private func videoOrder(db: OpaquePointer, id: String) -> Int? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT video_order FROM videos WHERE id=?;", -1, &statement, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(statement, 1, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(statement, 0))
    }

    private func nextVideoOrder(db: OpaquePointer) -> Int {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(video_order),0)+1 FROM videos;", -1, &statement, nil) == SQLITE_OK else { return 1 }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 1 }
        return Int(sqlite3_column_int(statement, 0))
    }

    private func exec(_ db: OpaquePointer, _ sql: String, bindings: [String]) {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        for (offset, value) in bindings.enumerated() {
            sqlite3_bind_text(statement, Int32(offset + 1), value, -1, SQLITE_TRANSIENT)
        }
        sqlite3_step(statement)
    }

    private func string(_ statement: OpaquePointer?, _ column: Int32) -> String {
        guard let cString = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: cString)
    }
}

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
