import Foundation
import SQLite3

struct PlaybackHistoryRecord: Identifiable, Hashable {
    let mediaID: String
    let title: String
    let path: String
    let isLocal: Bool
    let position: Double
    let duration: Double
    let updatedAt: Double

    var id: String { mediaID }
}

/// 播放历史 + 断点续播（SQLite）。
final class PlaybackHistoryStore {
    static let shared = PlaybackHistoryStore()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.historydb")

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let path = docs.appendingPathComponent("playback-history.sqlite3").path
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            print("[HistoryDB] open failed")
            db = nil
            return
        }
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS history (
            media_id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            path TEXT NOT NULL,
            is_local INTEGER NOT NULL,
            position REAL NOT NULL,
            duration REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            print("[HistoryDB] migrate failed")
        }
    }

    func save(mediaID: String, title: String, path: String, isLocal: Bool, position: Double, duration: Double) {
        guard position.isFinite, position >= 0 else { return }
        queue.sync {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard let db else { return }
            let sql = """
            INSERT INTO history(media_id,title,path,is_local,position,duration,updated_at)
            VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(media_id) DO UPDATE SET
                title=excluded.title, path=excluded.path, is_local=excluded.is_local,
                position=excluded.position, duration=excluded.duration, updated_at=excluded.updated_at;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            bind(statement, 1, mediaID)
            bind(statement, 2, title)
            bind(statement, 3, path)
            sqlite3_bind_int(statement, 4, isLocal ? 1 : 0)
            sqlite3_bind_double(statement, 5, position)
            sqlite3_bind_double(statement, 6, duration)
            sqlite3_bind_double(statement, 7, Date().timeIntervalSince1970)
            sqlite3_step(statement)
        }
    }

    func record(for mediaID: String) -> PlaybackHistoryRecord? {
        queue.sync {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard let db else { return nil }
            guard sqlite3_prepare_v2(db, "SELECT media_id,title,path,is_local,position,duration,updated_at FROM history WHERE media_id=?;", -1, &statement, nil) == SQLITE_OK else { return nil }
            bind(statement, 1, mediaID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return read(statement)
        }
    }

    func recent(limit: Int = 20) -> [PlaybackHistoryRecord] {
        queue.sync {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard let db else { return [] }
            guard sqlite3_prepare_v2(db, "SELECT media_id,title,path,is_local,position,duration,updated_at FROM history ORDER BY updated_at DESC LIMIT ?;", -1, &statement, nil) == SQLITE_OK else { return [] }
            sqlite3_bind_int(statement, 1, Int32(limit))
            var result: [PlaybackHistoryRecord] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                result.append(read(statement))
            }
            return result
        }
    }

    private func read(_ statement: OpaquePointer?) -> PlaybackHistoryRecord {
        PlaybackHistoryRecord(
            mediaID: string(statement, 0),
            title: string(statement, 1),
            path: string(statement, 2),
            isLocal: sqlite3_column_int(statement, 3) == 1,
            position: sqlite3_column_double(statement, 4),
            duration: sqlite3_column_double(statement, 5),
            updatedAt: sqlite3_column_double(statement, 6)
        )
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, SQLITE_TRANSIENT)
        }
    }

    private func string(_ statement: OpaquePointer?, _ column: Int32) -> String {
        guard let text = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: text)
    }
}
