import Foundation
import SQLite3

/// Meeting Scribe plays a meeting from its own SQLite index
/// (data/index.db, recordings.audio_file), which it only rebuilds on
/// "reindex" — and that re-sends text to OpenAI for embeddings. When this
/// app changes a folder's audio_file, it updates just that row instead.
enum MeetingScribeIndex {
    static var databaseURL: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            "Library/Application Support/MeetingScribe/data/index.db",
        ].map { home.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Returns the number of rows changed (0 when Meeting Scribe doesn't know the folder).
    @discardableResult
    static func setAudioFile(folder: URL, to name: String) -> Int {
        guard let url = databaseURL else { return 0 }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return 0 }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5_000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE recordings SET audio_file = ? WHERE folder = ?", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, name, -1, transient)
        sqlite3_bind_text(stmt, 2, folder.standardizedFileURL.path, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
        return Int(sqlite3_changes(db))
    }
}
