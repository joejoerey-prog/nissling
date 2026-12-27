import Foundation
import SQLite3

// A full-text index of memory notes, using the FTS5 module in macOS's built-in SQLite.
// It's a disposable copy, rebuilt from the notes, which stay the source of truth.
final class MemoryIndex {
    enum IndexError: Error {
        case cannotOpen
        case sql(String)
    }

    private var db: OpaquePointer?

    // SQLite copies bound text immediately (SQLITE_TRANSIENT).
    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    // Pass nil for an in-memory index.
    init(fileURL: URL?) throws {
        guard sqlite3_open(fileURL?.path ?? ":memory:", &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw IndexError.cannotOpen
        }
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS memories USING fts5(id UNINDEXED, text, tokenize = 'porter unicode61')")
    }

    deinit {
        sqlite3_close(db)
    }

    func rebuild(with notes: [MemoryNote]) throws {
        try execute("BEGIN")
        do {
            try execute("DELETE FROM memories")
            let statement = try prepare("INSERT INTO memories (id, text) VALUES (?, ?)")
            defer { sqlite3_finalize(statement) }
            for note in notes {
                sqlite3_bind_text(statement, 1, note.id.uuidString, -1, Self.transient)
                sqlite3_bind_text(statement, 2, note.text, -1, Self.transient)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw IndexError.sql(lastError) }
                sqlite3_reset(statement)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // Best matches first. Terms come from MemoryRecall.searchTerms (letters and digits
    // only), and each matches word beginnings, so "tea" also finds "teas".
    func search(terms: [String], limit: Int) -> [UUID] {
        guard !terms.isEmpty, let statement = try? prepare(
            "SELECT id FROM memories WHERE memories MATCH ? ORDER BY bm25(memories) LIMIT ?"
        ) else { return [] }
        defer { sqlite3_finalize(statement) }
        let query = terms.map { "\"\($0)\"*" }.joined(separator: " OR ")
        sqlite3_bind_text(statement, 1, query, -1, Self.transient)
        sqlite3_bind_int(statement, 2, Int32(limit))
        var ids: [UUID] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: text)) {
                ids.append(id)
            }
        }
        return ids
    }

    private var lastError: String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw IndexError.sql(lastError) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw IndexError.sql(lastError)
        }
        return statement
    }
}
