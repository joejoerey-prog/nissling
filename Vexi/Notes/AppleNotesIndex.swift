import Foundation
import SQLite3

// Milestone 20d: a full-text index of Apple Notes, in the same style as MemoryIndex.
// The app keeps it in memory only, so no plain copy of the notes is left on disk for other
// programs to read; a file is used only by tests. It is a
// disposable copy: the Notes database stays the source of truth and the index can be
// rebuilt. Note text and titles are never logged and never put in an error.
final class AppleNotesIndex {
    enum IndexError: Error, Equatable {
        case cannotOpen
        case sql(String)
        // The read found no notes but the index holds some: kept, not wiped.
        case wouldEmptyIndex
    }

    struct Counts: Equatable {
        var indexed = 0
        // Indexed with secret lines removed, and left out whole.
        var secretLinesRemoved = 0
        var secretSkipped = 0
        var lockedSkipped = 0
        var deletedSkipped = 0
        var unreadableSkipped = 0
        var emptyText = 0
        var badData = 0
        var noFolder = 0
        var noIdentifier = 0
        var lastRefresh: Date?
    }

    struct Hit: Equatable {
        let id: String
        let title: String
        let modified: Date
        let excerpt: String
    }

    // One whole stored note (cleaned text), for note-fact learning.
    struct StoredNote: Equatable {
        let id: String
        let title: String
        let modified: Date
        let text: String
    }

    static let excerptLength = 1500
    // Bump when the cleaning rules change: an index built by older rules is rebuilt in full.
    static let indexVersion = 2.0
    static let replacementTitle = "Untitled note"

    static var defaultURL: URL {
        AppFolder.url(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appending(path: "AppleNotesIndex.sqlite")
    }

    private let fileURL: URL
    private var db: OpaquePointer?

    // SQLite copies bound text immediately (SQLITE_TRANSIENT).
    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }

    static let inMemory = URL(fileURLWithPath: ":memory:")

    init(fileURL: URL = AppleNotesIndex.defaultURL) throws {
        self.fileURL = fileURL
        try open()
    }

    deinit {
        sqlite3_close(db)
    }

    // MARK: Refresh

    // Makes the index match the result: new and changed notes (id plus modified date) are
    // replaced, unchanged ones left, notes that are gone removed. A note with a secret in its
    // title or text has its secret lines removed; a note that still trips the filter after
    // that is left out whole and removed if already there.
    func refresh(from result: AppleNotesResult, now: Date = Date()) throws {
        try open()
        var existing: [String: (rowid: Int64, modified: Double)] = [:]
        let rows = try prepare("SELECT rowid, id, modified FROM notes")
        while sqlite3_step(rows) == SQLITE_ROW {
            existing[Self.text(rows, 1)] = (sqlite3_column_int64(rows, 0), sqlite3_column_double(rows, 2))
        }
        sqlite3_finalize(rows)
        if result.notes.isEmpty, !existing.isEmpty { throw IndexError.wouldEmptyIndex }
        let outdated = storedVersion != Self.indexVersion

        try execute("BEGIN")
        do {
            if outdated {
                try execute("DELETE FROM notes")
                existing = [:]
            }
            var kept: Set<String> = []
            var secrets = 0
            var cleaned = 0
            let insert = try prepare("INSERT INTO notes (id, modified, title, text) VALUES (?, ?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            for note in result.notes where !kept.contains(note.id) {
                let (text, removed) = Self.removingSecrets(note.text)
                if SecretFilter.containsSecret(text) {
                    secrets += 1
                    continue
                }
                let titleTrips = SecretFilter.containsSecret(note.title)
                let title = titleTrips ? Self.replacementTitle : note.title
                if removed || titleTrips { cleaned += 1 }
                kept.insert(note.id)
                let modified = note.modified.timeIntervalSinceReferenceDate
                if let old = existing[note.id] {
                    if old.modified == modified { continue }
                    try execute("DELETE FROM notes WHERE rowid = \(old.rowid)")
                }
                sqlite3_bind_text(insert, 1, note.id, -1, Self.transient)
                sqlite3_bind_double(insert, 2, modified)
                sqlite3_bind_text(insert, 3, title, -1, Self.transient)
                sqlite3_bind_text(insert, 4, text, -1, Self.transient)
                guard sqlite3_step(insert) == SQLITE_DONE else { throw IndexError.sql(lastError) }
                sqlite3_reset(insert)
            }
            for (id, old) in existing where !kept.contains(id) {
                try execute("DELETE FROM notes WHERE rowid = \(old.rowid)")
            }
            for (key, value) in [("secret", Double(secrets)), ("secretLines", Double(cleaned)),
                                 ("locked", Double(result.lockedSkipped)), ("deleted", Double(result.deletedSkipped)),
                                 ("unreadable", Double(result.unreadableSkipped)), ("emptyText", Double(result.emptyText)),
                                 ("badData", Double(result.badData)), ("noFolder", Double(result.noFolder)),
                                 ("noIdentifier", Double(result.noIdentifier)), ("version", Self.indexVersion),
                                 ("refreshed", now.timeIntervalSince1970)] {
                try execute("INSERT OR REPLACE INTO stats (key, value) VALUES ('\(key)', \(value))")
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        if outdated { try execute("VACUUM") } // the full wipe above ran inside the transaction
    }

    // Removes every line that trips the secret filter and the next non-blank line after it
    // (a password is often on the line below), with no marker left. A line joined to its next
    // non-blank line is checked too, so a phrase or card number split over two lines is
    // caught; both lines go. Text with no secret comes back unchanged.
    static func removingSecrets(_ text: String) -> (text: String, removed: Bool) {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        func nextNonBlank(after index: Int) -> Int? {
            lines.indices.dropFirst(index + 1).first { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        }
        var drop: Set<Int> = []
        for index in lines.indices where !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            let next = nextNonBlank(after: index)
            if SecretFilter.containsSecret(lines[index]) {
                drop.insert(index)
                if let next { drop.insert(next) }
            } else if let next, !SecretFilter.containsSecret(lines[next]),
                      SecretFilter.containsSecret(lines[index] + " " + lines[next]) {
                drop.insert(index)
                drop.insert(next)
            }
        }
        guard !drop.isEmpty else { return (text, false) }
        return (lines.indices.filter { !drop.contains($0) }.map { lines[$0] }.joined(separator: "\n"), true)
    }

    private var storedVersion: Double? {
        guard let statement = try? prepare("SELECT value FROM stats WHERE key = 'version'") else { return nil }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_double(statement, 0) : nil
    }

    // The counts survive a relaunch: they are read from the file.
    var counts: Counts {
        guard (try? open()) != nil else { return Counts() }
        var values: [String: Double] = [:]
        if let statement = try? prepare("SELECT key, value FROM stats") {
            while sqlite3_step(statement) == SQLITE_ROW { values[Self.text(statement, 0)] = sqlite3_column_double(statement, 1) }
            sqlite3_finalize(statement)
        }
        var indexed = 0
        if let statement = try? prepare("SELECT count(*) FROM notes") {
            if sqlite3_step(statement) == SQLITE_ROW { indexed = Int(sqlite3_column_int64(statement, 0)) }
            sqlite3_finalize(statement)
        }
        return Counts(indexed: indexed, secretLinesRemoved: Int(values["secretLines"] ?? 0), secretSkipped: Int(values["secret"] ?? 0),
                      lockedSkipped: Int(values["locked"] ?? 0), deletedSkipped: Int(values["deleted"] ?? 0),
                      unreadableSkipped: Int(values["unreadable"] ?? 0), emptyText: Int(values["emptyText"] ?? 0),
                      badData: Int(values["badData"] ?? 0), noFolder: Int(values["noFolder"] ?? 0),
                      noIdentifier: Int(values["noIdentifier"] ?? 0),
                      lastRefresh: values["refreshed"].map { Date(timeIntervalSince1970: $0) })
    }

    // MARK: Search

    // Best matches first. Every word is quoted (a quote inside it doubled) so it cannot be
    // read as FTS syntax such as NEAR or a column filter, and matches word beginnings.
    // The words are OR-joined, as MemoryIndex does.
    func search(words: [String], limit: Int) -> [Hit] {
        let usable = words.filter { $0.contains { $0.isLetter || $0.isNumber } }
        guard !usable.isEmpty, (try? open()) != nil, let statement = try? prepare(
            "SELECT id, modified, title, text FROM notes WHERE notes MATCH ? ORDER BY bm25(notes) LIMIT ?"
        ) else { return [] }
        defer { sqlite3_finalize(statement) }
        let query = usable.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }.joined(separator: " OR ")
        sqlite3_bind_text(statement, 1, query, -1, Self.transient)
        sqlite3_bind_int(statement, 2, Int32(limit))
        var hits: [Hit] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            hits.append(Hit(id: Self.text(statement, 0), title: Self.text(statement, 2),
                            modified: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 1)),
                            excerpt: Self.excerpt(of: Self.text(statement, 3), around: usable)))
        }
        return hits
    }

    // Up to `excerptLength` characters around the first match, cut on word boundaries; the
    // whole note if it is shorter.
    // shortcut: the first literal match of a word (ignoring case and accents); a match that
    // only exists as a stem ("cycling" for "cycles") falls back to the start of the note.
    static func excerpt(of text: String, around words: [String]) -> String {
        let characters = Array(text)
        guard characters.count > excerptLength else { return text }
        var matchStart = 0
        var best = text.endIndex
        for word in words where !word.isEmpty {
            if let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]), range.lowerBound < best {
                best = range.lowerBound
            }
        }
        if best < text.endIndex { matchStart = text.distance(from: text.startIndex, to: best) }

        var start = max(0, min(matchStart - excerptLength / 3, characters.count - excerptLength))
        var end = start + excerptLength
        // A cut inside a word moves to the nearest space, never past the match.
        if start > 0, !characters[start - 1].isWhitespace, !characters[start].isWhitespace {
            while start < matchStart, !characters[start].isWhitespace { start += 1 }
        }
        if end < characters.count, !characters[end].isWhitespace, !characters[end - 1].isWhitespace {
            while end > start, !characters[end - 1].isWhitespace { end -= 1 }
        }
        return String(characters[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Read

    // Stored notes, newest first, in pages. The text is the cleaned text the index holds.
    func notes(limit: Int, offset: Int = 0) -> [StoredNote] {
        guard (try? open()) != nil, let statement = try? prepare(
            "SELECT id, modified, title, text FROM notes ORDER BY modified DESC, id LIMIT ? OFFSET ?"
        ) else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(limit))
        sqlite3_bind_int(statement, 2, Int32(offset))
        var found: [StoredNote] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            found.append(StoredNote(id: Self.text(statement, 0), title: Self.text(statement, 2),
                                    modified: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 1)),
                                    text: Self.text(statement, 3)))
        }
        return found
    }

    // MARK: Delete

    // Removes the database, its -wal and -shm files and the saved counts.
    func deleteAll() {
        sqlite3_close(db)
        db = nil
        if fileURL != Self.inMemory {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: fileURL.path + suffix) }
        }
    }

    // MARK: SQLite

    // Opens the file when it is not open (also after deleteAll). The file is made owner-only
    // before and after SQLite touches it.
    private func open() throws {
        guard db == nil else { return }
        let manager = FileManager.default
        let onDisk = fileURL != Self.inMemory
        if onDisk { try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true) }
        if onDisk, !manager.fileExists(atPath: fileURL.path) {
            manager.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard sqlite3_open(onDisk ? fileURL.path : ":memory:", &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw IndexError.cannotOpen
        }
        try execute("PRAGMA secure_delete = ON") // deleted note text must not linger in free pages
        if onDisk { try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path) }
        try execute("CREATE VIRTUAL TABLE IF NOT EXISTS notes USING fts5(id UNINDEXED, modified UNINDEXED, title, text, tokenize = 'porter unicode61')")
        try execute("CREATE TABLE IF NOT EXISTS stats (key TEXT PRIMARY KEY, value REAL)")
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

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}
