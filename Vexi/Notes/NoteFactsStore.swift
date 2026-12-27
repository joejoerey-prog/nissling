import Foundation
import SQLite3

// Milestone 20d: progress and waiting suggestions for learning facts from Apple Notes.
// A small SQLite file in Vexi's Application Support, owner-only, in the style of
// AppleNotesIndex. It holds suggested fact text, evidence and note titles, unencrypted;
// none of it is ever logged or put in an error.
final class NoteFactsStore {
    enum StoreError: Error, Equatable {
        case cannotOpen
        case sql(String)
    }

    struct Suggestion: Equatable, Identifiable {
        let id: UUID
        let text: String
        let category: MemoryNote.Category
        let evidence: String
        let isSensitive: Bool
        let updating: UUID?
        let noteID: String
        let noteTitle: String
        let noteModified: Date
    }

    static let pageSize = 50

    static var defaultURL: URL {
        AppFolder.url(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appending(path: "NoteFacts.sqlite")
    }

    private let fileURL: URL
    private var db: OpaquePointer?

    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    init(fileURL: URL = NoteFactsStore.defaultURL) throws {
        self.fileURL = fileURL
        try open()
    }

    deinit {
        sqlite3_close(db)
    }

    // MARK: Checked notes

    func markChecked(id: String, modified: Date) throws {
        try open()
        let statement = try prepare("INSERT OR REPLACE INTO checked (id, modified) VALUES (?, ?)")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, id, -1, Self.transient)
        sqlite3_bind_double(statement, 2, modified.timeIntervalSinceReferenceDate)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.sql(lastError) }
    }

    // Newest first, up to `limit`, skipping notes already checked at their current modified date.
    // A note changed since it was checked comes back.
    func uncheckedNotes(from index: AppleNotesIndex, limit: Int) -> [AppleNotesIndex.StoredNote] {
        Self.unchecked(from: index, checked: checkedNotes(), limit: limit)
    }

    // Checked note ids and their modified dates. The store stays on one thread: this is read
    // there, and the result goes to `unchecked` with the index.
    func checkedNotes() -> [String: Double] {
        var checked: [String: Double] = [:]
        guard (try? open()) != nil, let statement = try? prepare("SELECT id, modified FROM checked") else { return checked }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { checked[Self.text(statement, 0)] = sqlite3_column_double(statement, 1) }
        return checked
    }

    static func unchecked(from index: AppleNotesIndex, checked: [String: Double], limit: Int) -> [AppleNotesIndex.StoredNote] {
        guard limit > 0 else { return [] }
        var found: [AppleNotesIndex.StoredNote] = []
        var offset = 0
        while found.count < limit {
            let page = index.notes(limit: Self.pageSize, offset: offset)
            if page.isEmpty { break }
            offset += page.count
            for note in page where checked[note.id] != note.modified.timeIntervalSinceReferenceDate {
                found.append(note)
                if found.count == limit { break }
            }
        }
        return found
    }

    // MARK: Suggestions

    // Nil when the fact was declined before, or is already waiting.
    @discardableResult
    func add(_ candidate: MemoryExtractor.Candidate, noteID: String, noteTitle: String, noteModified: Date) throws -> Suggestion? {
        try open()
        let key = NoteFacts.key(for: candidate)
        guard !isDeclined(key: key) else { return nil }
        let suggestion = Suggestion(id: UUID(), text: candidate.text, category: candidate.category, evidence: candidate.evidence,
                                    isSensitive: candidate.isSensitive, updating: candidate.updating, noteID: noteID,
                                    noteTitle: noteTitle, noteModified: noteModified)
        let statement = try prepare("""
            INSERT OR IGNORE INTO suggestions (id, key, text, category, evidence, sensitive, updating, noteID, noteTitle, noteModified, added)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(statement) }
        let values: [String?] = [suggestion.id.uuidString, key, suggestion.text, suggestion.category.rawValue,
                                 suggestion.evidence]
        for (offset, value) in values.enumerated() { sqlite3_bind_text(statement, Int32(offset + 1), value, -1, Self.transient) }
        sqlite3_bind_int(statement, 6, suggestion.isSensitive ? 1 : 0)
        if let updating = suggestion.updating {
            sqlite3_bind_text(statement, 7, updating.uuidString, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, 7)
        }
        sqlite3_bind_text(statement, 8, noteID, -1, Self.transient)
        sqlite3_bind_text(statement, 9, noteTitle, -1, Self.transient)
        sqlite3_bind_double(statement, 10, noteModified.timeIntervalSinceReferenceDate)
        sqlite3_bind_double(statement, 11, Date().timeIntervalSinceReferenceDate)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.sql(lastError) }
        return sqlite3_changes(db) > 0 ? suggestion : nil
    }

    // Oldest first.
    func suggestions() -> [Suggestion] {
        guard (try? open()) != nil, let statement = try? prepare(
            "SELECT id, text, category, evidence, sensitive, updating, noteID, noteTitle, noteModified FROM suggestions ORDER BY added, rowid"
        ) else { return [] }
        defer { sqlite3_finalize(statement) }
        var found: [Suggestion] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.text(statement, 0)),
                  let category = MemoryNote.Category(rawValue: Self.text(statement, 2)) else { continue }
            found.append(Suggestion(
                id: id, text: Self.text(statement, 1), category: category, evidence: Self.text(statement, 3),
                isSensitive: sqlite3_column_int(statement, 4) != 0,
                updating: sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : UUID(uuidString: Self.text(statement, 5)),
                noteID: Self.text(statement, 6), noteTitle: Self.text(statement, 7),
                noteModified: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 8))))
        }
        return found
    }

    func remove(id: UUID) throws {
        try open()
        try execute("DELETE FROM suggestions WHERE id = '\(id.uuidString)'")
    }

    // MARK: Declined

    // Removes the waiting suggestion and remembers its fact so it is never offered again.
    func decline(id: UUID) throws {
        try open()
        try execute("INSERT OR IGNORE INTO declined (key) SELECT key FROM suggestions WHERE id = '\(id.uuidString)'")
        try execute("DELETE FROM suggestions WHERE id = '\(id.uuidString)'")
    }

    // Accepted facts join the declined list so they are never offered again.
    func accept(id: UUID) throws {
        try open()
        try execute("INSERT OR IGNORE INTO declined (key) SELECT key FROM suggestions WHERE id = '\(id.uuidString)'")
        try execute("DELETE FROM suggestions WHERE id = '\(id.uuidString)'")
    }

    func isDeclined(key: String) -> Bool {
        guard (try? open()) != nil, let statement = try? prepare("SELECT 1 FROM declined WHERE key = ?") else { return false }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    // MARK: Round timing

    var lastRound: Date? {
        guard (try? open()) != nil, let statement = try? prepare("SELECT value FROM stats WHERE key = 'lastRound'") else { return nil }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)) : nil
    }

    func markRound(now: Date = Date()) throws {
        try open()
        try execute("INSERT OR REPLACE INTO stats (key, value) VALUES ('lastRound', \(now.timeIntervalSince1970))")
    }

    // MARK: Delete

    // Removes the database and its -wal and -shm files.
    func deleteAll() {
        sqlite3_close(db)
        db = nil
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: fileURL.path + suffix) }
    }

    // MARK: SQLite

    // Opens the file when it is not open (also after deleteAll). Owner-only before and after SQLite touches it.
    private func open() throws {
        guard db == nil else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: fileURL.path) {
            manager.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard sqlite3_open(fileURL.path, &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw StoreError.cannotOpen
        }
        try execute("PRAGMA secure_delete = ON") // deleted suggestions must not linger in free pages
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        try execute("CREATE TABLE IF NOT EXISTS checked (id TEXT PRIMARY KEY, modified REAL)")
        try execute("""
            CREATE TABLE IF NOT EXISTS suggestions (id TEXT PRIMARY KEY, key TEXT UNIQUE, text TEXT, category TEXT, evidence TEXT,
            sensitive INTEGER, updating TEXT, noteID TEXT, noteTitle TEXT, noteModified REAL, added REAL)
            """)
        try execute("CREATE TABLE IF NOT EXISTS declined (key TEXT PRIMARY KEY)")
        try execute("CREATE TABLE IF NOT EXISTS stats (key TEXT PRIMARY KEY, value REAL)")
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

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}
