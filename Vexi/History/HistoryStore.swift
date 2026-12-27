import Foundation
import SQLite3

// Milestone 6: one finished stretch of activity in the diary. Excluded apps and windows
// are stored as "an excluded app" with no title; time away as "Away".
struct HistoryEntry: Identifiable, Equatable, Sendable {
    enum Kind: Int, Sendable {
        case app = 0, excluded = 1, away = 2
    }

    let id: UUID
    let appName: String
    let title: String?
    let start: Date
    let end: Date
    let kind: Kind

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    // From a finished activity-log entry. Excluded entries keep no name or title, and away
    // entries keep only their time, whatever the log held.
    init(id: UUID = UUID(), appName: String, title: String?, start: Date, end: Date, kind: Kind) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        switch kind {
        case .app:
            self.appName = appName
            self.title = title
        case .excluded:
            self.appName = ActivityLog.excludedName
            self.title = nil
        case .away:
            self.appName = ActivityLog.awayName
            self.title = nil
        }
    }

    init(_ entry: ActivityLog.Entry, end: Date) {
        let kind: Kind = entry.isAway ? .away : entry.isExcluded ? .excluded : .app
        self.init(id: entry.id, appName: entry.appName, title: entry.title, start: entry.start, end: end, kind: kind)
    }
}

// The diary on disk: a SQLite database in Vexi's own container (Apple's built-in SQLite,
// as MemoryIndex uses), with a full-text index of app names and titles for search.
final class HistoryStore {
    enum StoreError: Error {
        case cannotOpen
        case sql(String)
    }

    private var db: OpaquePointer?

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    // Pass nil for an in-memory store (tests).
    init(fileURL: URL?) throws {
        guard sqlite3_open(fileURL?.path ?? ":memory:", &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw StoreError.cannotOpen
        }
        try execute("PRAGMA secure_delete = ON") // deleted titles must not linger in free pages
        try execute("""
        CREATE TABLE IF NOT EXISTS entries (
            id TEXT PRIMARY KEY, app TEXT NOT NULL, title TEXT, start REAL NOT NULL, end REAL NOT NULL, kind INTEGER NOT NULL)
        """)
        try execute("CREATE INDEX IF NOT EXISTS entries_start ON entries(start)")
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS entries_fts USING fts5(id UNINDEXED, app, title, tokenize = 'porter unicode61')")
    }

    deinit {
        sqlite3_close(db)
    }

    func add(_ entry: HistoryEntry) throws {
        try transaction { try insertRows(entry) }
    }

    // Replaces everything with these entries in one go. Milestone 6b's archive index is a
    // disposable copy rebuilt from the notes, which stay the source of truth.
    func rebuild(with entries: [HistoryEntry]) throws {
        try transaction {
            try execute("DELETE FROM entries")
            try execute("DELETE FROM entries_fts")
            for entry in entries { try insertRows(entry) }
        }
        try execute("VACUUM") // outside the transaction: drops the old pages
    }

    private func insertRows(_ entry: HistoryEntry) throws {
        let insert = try prepare("INSERT OR REPLACE INTO entries (id, app, title, start, end, kind) VALUES (?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(insert) }
        bind(entry.id.uuidString, to: 1, of: insert)
        bind(entry.appName, to: 2, of: insert)
        bind(entry.title, to: 3, of: insert)
        sqlite3_bind_double(insert, 4, entry.start.timeIntervalSince1970)
        sqlite3_bind_double(insert, 5, entry.end.timeIntervalSince1970)
        sqlite3_bind_int(insert, 6, Int32(entry.kind.rawValue))
        guard sqlite3_step(insert) == SQLITE_DONE else { throw StoreError.sql(lastError) }
        // Only real app entries are searchable; excluded and away entries have no text.
        try deleteFromIndex(ids: [entry.id])
        if entry.kind == .app {
            let index = try prepare("INSERT INTO entries_fts (id, app, title) VALUES (?, ?, ?)")
            defer { sqlite3_finalize(index) }
            bind(entry.id.uuidString, to: 1, of: index)
            bind(entry.appName, to: 2, of: index)
            bind(entry.title ?? "", to: 3, of: index)
            guard sqlite3_step(index) == SQLITE_DONE else { throw StoreError.sql(lastError) }
        }
    }

    // Entries that overlap the interval, oldest first.
    func entries(in interval: DateInterval, limit: Int = 500) -> [HistoryEntry] {
        query("SELECT id, app, title, start, end, kind FROM entries WHERE end > ? AND start < ? ORDER BY start LIMIT ?") {
            sqlite3_bind_double($0, 1, interval.start.timeIntervalSince1970)
            sqlite3_bind_double($0, 2, interval.end.timeIntervalSince1970)
            sqlite3_bind_int($0, 3, Int32(limit))
        }
    }

    // App entries matching every word (word beginnings), newest first. With an interval
    // (Milestone 6b), only entries that overlap it.
    func search(_ text: String, in interval: DateInterval? = nil, limit: Int = 100) -> [HistoryEntry] {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return [] }
        let match = words.map { "\"\($0)\"*" }.joined(separator: " AND ")
        let from = interval?.start.timeIntervalSince1970 ?? -1e12
        let to = interval?.end.timeIntervalSince1970 ?? 1e12
        return query("""
        SELECT e.id, e.app, e.title, e.start, e.end, e.kind FROM entries e
        JOIN entries_fts f ON f.id = e.id WHERE entries_fts MATCH ? AND e.end > ? AND e.start < ?
        ORDER BY e.start DESC LIMIT ?
        """) {
            sqlite3_bind_text($0, 1, match, -1, Self.transient)
            sqlite3_bind_double($0, 2, from)
            sqlite3_bind_double($0, 3, to)
            sqlite3_bind_int($0, 4, Int32(limit))
        }
    }

    func delete(_ id: UUID) throws {
        try transaction {
            try run("DELETE FROM entries WHERE id = ?") { self.bind(id.uuidString, to: 1, of: $0) }
            try deleteFromIndex(ids: [id])
        }
    }

    // Deletes everything that started before the date: the retention limit.
    func deleteStarted(before date: Date) throws {
        try deleteWhere("start < ?", date.timeIntervalSince1970)
    }

    // Deletes everything that started at or after the date: "Forget Today".
    func deleteStarted(from date: Date) throws {
        try deleteWhere("start >= ?", date.timeIntervalSince1970)
    }

    func deleteAll() throws {
        try transaction {
            try execute("DELETE FROM entries")
            try execute("DELETE FROM entries_fts")
        }
        try execute("VACUUM")
    }

    var count: Int {
        guard let statement = try? prepare("SELECT COUNT(*) FROM entries") else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : 0
    }

    // MARK: - SQLite helpers

    private func deleteWhere(_ condition: String, _ value: Double) throws {
        try transaction {
            try run("DELETE FROM entries_fts WHERE id IN (SELECT id FROM entries WHERE \(condition))") {
                sqlite3_bind_double($0, 1, value)
            }
            try run("DELETE FROM entries WHERE \(condition)") { sqlite3_bind_double($0, 1, value) }
        }
    }

    private func deleteFromIndex(ids: [UUID]) throws {
        for id in ids {
            try run("DELETE FROM entries_fts WHERE id = ?") { self.bind(id.uuidString, to: 1, of: $0) }
        }
    }

    private func query(_ sql: String, bind: (OpaquePointer?) -> Void) -> [HistoryEntry] {
        guard let statement = try? prepare(sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        var result: [HistoryEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: idText)),
                  let appText = sqlite3_column_text(statement, 1),
                  let kind = HistoryEntry.Kind(rawValue: Int(sqlite3_column_int(statement, 5))) else { continue }
            let title = sqlite3_column_text(statement, 2).map { String(cString: $0) }
            result.append(HistoryEntry(
                id: id, appName: String(cString: appText), title: title,
                start: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                end: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                kind: kind
            ))
        }
        return result
    }

    private func run(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.sql(lastError) }
    }

    private func bind(_ text: String?, to index: Int32, of statement: OpaquePointer?) {
        if let text {
            sqlite3_bind_text(statement, index, text, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN")
        do {
            try work()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private var lastError: String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.sql(lastError) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw StoreError.sql(lastError)
        }
        return statement
    }
}
