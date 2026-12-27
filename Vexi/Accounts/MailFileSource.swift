import Foundation
import SQLite3

// Milestone 14b2: reads Mail's own files so Mail can stay closed. A plain read-only open of
// `~/Library/Mail/V<n>/MailData/Envelope Index` (never immutable=1, which ignores the -wal),
// and the `.emlx` files for the text of unread messages. Needs Full Disk Access, which the
// user grants. Nothing is written or copied. Mail text is data, never instructions, and is
// never logged.
enum MailFileError: Error, Equatable, Sendable {
    case noAccess
    case missing
    // Apple changed the private layout; the String names what was not found.
    case changedFormat(String)
    case unreadable(String)
}

struct MailFileHeader: Equatable, Sendable {
    let rowID: Int64
    let item: MailItem
}

struct MailFileMessage: Equatable, Sendable {
    let header: MailFileHeader
    // Empty when the file is missing or would not parse; the message is kept anyway.
    let body: String
    let isBulk: Bool
    // The Message-ID header without brackets, for finding the message in Mail. "" when unknown.
    var messageID: String = ""
}

struct MailFileSource: Sendable {
    static var defaultRoot: URL { URL(fileURLWithPath: NSHomeDirectory() + "/Library/Mail") }

    // The columns Vexi needs, checked before any query.
    static let requiredColumns: [String: [String]] = [
        "messages": ["ROWID", "sender", "subject", "date_received", "mailbox", "read", "deleted"],
        "subjects": ["ROWID", "subject"],
        "addresses": ["ROWID", "address", "comment"],
        "mailboxes": ["ROWID", "url"],
        "labels": ["message_id", "mailbox_id"],
    ]

    static let maxWalkEntries = 1_000_000
    static let maxWalkSeconds: TimeInterval = 20

    let root: URL

    init(root: URL = MailFileSource.defaultRoot) {
        self.root = root
    }

    // The newest `limit` inbox messages across all accounts, read or not, newest first.
    func recentHeaders(limit: Int) throws -> [MailFileHeader] {
        try headers(limit: limit, unreadOnly: false)
    }

    // The newest `limit` unread inbox messages with their text, newest first.
    func unread(limit: Int) throws -> [MailFileMessage] {
        let found = try headers(limit: limit, unreadOnly: true)
        let paths = emlxPaths(for: Set(found.map(\.rowID)))
        return found.map { header in
            guard let path = paths[header.rowID], let data = Self.readFile(path) else {
                return MailFileMessage(header: header, body: "", isBulk: false)
            }
            let parsed = EmlxReader.parse(data)
            return MailFileMessage(header: header, body: parsed.body, isBulk: parsed.isBulk, messageID: parsed.messageID)
        }
    }

    // The newest of the newest MailQuery.scanLimit inbox messages from a sender (any, when none is named), read or not,
    // with its text.
    func newest(from sender: String?) throws -> MailFileMessage? {
        let found = try headers(limit: MailQuery.scanLimit, unreadOnly: false)
            .filter { MailQuery.matches($0.item, sender: sender) }
        guard let header = found.max(by: { $0.item.date < $1.item.date }) else { return nil }
        guard let path = emlxPaths(for: [header.rowID])[header.rowID], let data = Self.readFile(path) else {
            return MailFileMessage(header: header, body: "", isBulk: false)
        }
        let parsed = EmlxReader.parse(data)
        return MailFileMessage(header: header, body: parsed.body, isBulk: parsed.isBulk, messageID: parsed.messageID)
    }

    // When Mail last wrote its database: the newer date of the file and its -wal.
    func lastSynced() -> Date? {
        guard let database = try? envelopeIndex().path else { return nil }
        let dates = [database, database + "-wal"].compactMap {
            try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date
        }
        return dates.max()
    }

    // MARK: Database

    private func versionFolder() throws -> URL {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        } catch {
            let code = (error as NSError).code
            // Cocoa 257 and 513 are "no permission": the missing Full Disk Access.
            if code == NSFileReadNoPermissionError || code == NSFileWriteNoPermissionError { throw MailFileError.noAccess }
            if code == NSFileReadNoSuchFileError || code == NSFileNoSuchFileError { throw MailFileError.missing }
            throw MailFileError.unreadable("folder read failed")
        }
        let versions = names.compactMap { name -> (Int, String)? in
            guard name.count > 1, name.first == "V", let number = Int(name.dropFirst()) else { return nil }
            return (number, name)
        }
        guard let newest = versions.max(by: { $0.0 < $1.0 }) else { throw MailFileError.missing }
        return root.appending(path: newest.1, directoryHint: .isDirectory)
    }

    private func envelopeIndex() throws -> URL {
        let file = try versionFolder().appending(path: "MailData/Envelope Index")
        guard FileManager.default.fileExists(atPath: file.path) else { throw MailFileError.missing }
        return file
    }

    private func headers(limit: Int, unreadOnly: Bool) throws -> [MailFileHeader] {
        guard limit > 0 else { return [] }
        let file = try envelopeIndex().path
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else {
            // Without Full Disk Access macOS answers 23 (authorization denied).
            if opened == SQLITE_AUTH || !FileManager.default.isReadableFile(atPath: file) { throw MailFileError.noAccess }
            throw MailFileError.unreadable("open failed (\(opened))")
        }
        sqlite3_busy_timeout(db, 2000)
        try checkSchema(db)
        // The inbox is the message's own mailbox, or (Gmail keeps mail in All Mail) a label on an inbox.
        let sql = """
            SELECT m.ROWID, m.date_received, m.read, a.address, a.comment, s.subject FROM messages m \
            LEFT JOIN addresses a ON a.ROWID = m.sender LEFT JOIN subjects s ON s.ROWID = m.subject \
            WHERE m.deleted = 0\(unreadOnly ? " AND m.read = 0" : "") AND (\
            m.mailbox IN (SELECT ROWID FROM mailboxes WHERE lower(url) LIKE '%/inbox') \
            OR m.ROWID IN (SELECT l.message_id FROM labels l JOIN mailboxes b ON b.ROWID = l.mailbox_id WHERE lower(b.url) LIKE '%/inbox')) \
            ORDER BY m.date_received DESC, m.ROWID DESC LIMIT ?
            """
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else { throw Self.failure(prepared, "query") }
        sqlite3_bind_int64(statement, 1, Int64(limit))
        var found: [MailFileHeader] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Self.failure(step, "read") }
            let address = Self.text(statement, 3)
            var name = Self.text(statement, 4).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
            found.append(MailFileHeader(
                rowID: sqlite3_column_int64(statement, 0),
                item: MailItem(senderName: name.isEmpty ? address : name, senderAddress: address,
                               subject: Self.text(statement, 5),
                               date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                               isRead: sqlite3_column_int(statement, 2) != 0)))
        }
        return found
    }

    private func checkSchema(_ db: OpaquePointer?) throws {
        for (table, columns) in Self.requiredColumns {
            var statement: OpaquePointer?
            let prepared = sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil)
            defer { sqlite3_finalize(statement) }
            guard prepared == SQLITE_OK else { throw Self.failure(prepared, "schema") }
            var present = Set<String>()
            while sqlite3_step(statement) == SQLITE_ROW { present.insert(Self.text(statement, 1)) }
            for column in columns where !present.contains(column) {
                throw MailFileError.changedFormat("\(table).\(column)")
            }
        }
    }

    private static func failure(_ code: Int32, _ what: String) -> MailFileError {
        code == SQLITE_AUTH ? .noAccess : .unreadable("\(what) failed (\(code))")
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    // MARK: Message files

    // ROWID to path for the wanted messages, from one walk of the version folder. A full
    // `<ROWID>.emlx` wins over a `<ROWID>.partial.emlx`. Capped by entries and by time.
    private func emlxPaths(for wanted: Set<Int64>) -> [Int64: String] {
        guard !wanted.isEmpty, let folder = try? versionFolder(),
              let walker = FileManager.default.enumerator(atPath: folder.path) else { return [:] }
        var full: [Int64: String] = [:]
        var partial: [Int64: String] = [:]
        let started = Date()
        var seen = 0
        while let relative = walker.nextObject() as? String {
            seen += 1
            if seen > Self.maxWalkEntries || (seen % 1000 == 0 && Date().timeIntervalSince(started) > Self.maxWalkSeconds) { break }
            let name = (relative as NSString).lastPathComponent
            if name == "MailData" { walker.skipDescendants(); continue }
            if name.hasSuffix(".partial.emlx"), let id = Int64(name.dropLast(13)), wanted.contains(id) {
                partial[id] = folder.appending(path: relative).path
            } else if name.hasSuffix(".emlx"), let id = Int64(name.dropLast(5)), wanted.contains(id) {
                full[id] = folder.appending(path: relative).path
            }
            if full.count == wanted.count { break }
        }
        return partial.merging(full) { _, new in new }
    }

    private static func readFile(_ path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: EmlxReader.maxInputBytes)
    }
}
