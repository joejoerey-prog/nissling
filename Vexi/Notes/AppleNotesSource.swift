import Compression
import Foundation
import SQLite3

// Milestone 20d: reading Apple Notes from its own database file, read-only, with Notes closed.
// The format is private and can change with macOS, so every table and column is looked up
// first and anything required that is missing stops the read with `.formatChanged`.
// Locked notes are skipped and never decrypted. Note text and titles are never logged and
// never put in an error.
struct AppleNote: Equatable, Sendable {
    let id: String
    let title: String
    let text: String
    let modified: Date
}

struct AppleNotesResult: Equatable, Sendable {
    var notes: [AppleNote] = []
    var lockedSkipped = 0
    var deletedSkipped = 0
    // Why a note could not be read: counts only, never titles or text.
    var emptyText = 0
    var badData = 0
    var noFolder = 0
    var noIdentifier = 0

    var unreadableSkipped: Int { emptyText + badData + noFolder + noIdentifier }
    var notesRead: Int { notes.count }
}

protocol AppleNotesSource: Sendable {
    func readNotes() throws -> AppleNotesResult
}

enum AppleNotesError: Error, Equatable {
    case noAccess
    case missing
    case formatChanged
    case unreadable(String)
}

struct SQLiteAppleNotes: AppleNotesSource {
    static var defaultPath: String {
        NSHomeDirectory() + "/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite"
    }

    // A blob that unzips past this is treated as bad.
    static let maxUnzipped = 20 * 1024 * 1024

    let path: String
    // Where the fallback copy goes (Safari's history reader uses the same place).
    let tempRoot: URL

    init(path: String = SQLiteAppleNotes.defaultPath, tempRoot: URL = FileManager.default.temporaryDirectory) {
        self.path = path
        self.tempRoot = tempRoot
    }

    private struct Busy: Error {}

    func readNotes() throws -> AppleNotesResult {
        do {
            return try read(path)
        } catch is Busy {
            return try readCopy()
        }
    }

    // The fallback when Notes holds the file: read a copy of the file and its -wal and -shm.
    // The copy holds note text, so the folder and files are owner-only and always deleted.
    private func readCopy() throws -> AppleNotesResult {
        let folder = tempRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
                let copy = folder.appending(path: "NoteStore.sqlite" + suffix).path
                try FileManager.default.copyItem(atPath: path + suffix, toPath: copy)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy)
            }
        } catch {
            // Cocoa 513 is "no permission": the same missing Full Disk Access.
            if (error as NSError).code == 513 { throw AppleNotesError.noAccess }
            throw AppleNotesError.unreadable("copy failed")
        }
        do {
            return try read(folder.appending(path: "NoteStore.sqlite").path)
        } catch is Busy {
            throw AppleNotesError.unreadable("notes file busy")
        }
    }

    private func read(_ file: String) throws -> AppleNotesResult {
        // The plain read-only open. Never immutable=1: that ignores the -wal and returns stale rows.
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else {
            // Without Full Disk Access macOS answers 23 (authorization denied).
            if opened == SQLITE_AUTH { throw AppleNotesError.noAccess }
            if opened == SQLITE_BUSY || opened == SQLITE_LOCKED { throw Busy() }
            if opened == SQLITE_CANTOPEN, !FileManager.default.fileExists(atPath: file) { throw AppleNotesError.missing }
            throw AppleNotesError.unreadable("open failed (\(opened))")
        }

        let objects = try Self.columns(db, "ZICCLOUDSYNCINGOBJECT")
        let data = try Self.columns(db, "ZICNOTEDATA")
        // The locked flag is required: without it Vexi could not promise to skip locked notes.
        for column in ["Z_PK", "ZIDENTIFIER", "ZTITLE1", "ZNOTEDATA", "ZMODIFICATIONDATE1", "ZISPASSWORDPROTECTED"]
        where !objects.contains(column) { throw AppleNotesError.formatChanged }
        for column in ["Z_PK", "ZDATA"] where !data.contains(column) { throw AppleNotesError.formatChanged }

        // Recently Deleted is always skipped, so the folder and a way to tell it apart are
        // required: ZFOLDER, and at least one of ZFOLDERTYPE or ZTITLE2. ZMARKEDFORDELETION is extra.
        guard objects.contains("ZFOLDER"), objects.contains("ZFOLDERTYPE") || objects.contains("ZTITLE2")
        else { throw AppleNotesError.formatChanged }
        let markedDeleted = objects.contains("ZMARKEDFORDELETION") ? "n.ZMARKEDFORDELETION" : "0"
        let folderType = objects.contains("ZFOLDERTYPE") ? "f.ZFOLDERTYPE" : "0"
        let folderName = objects.contains("ZTITLE2") ? "f.ZTITLE2" : "''"
        let sql = """
            SELECT n.ZIDENTIFIER, n.ZTITLE1, n.ZMODIFICATIONDATE1, n.ZISPASSWORDPROTECTED, \(markedDeleted), \
            \(folderType), \(folderName), d.ZDATA, f.Z_PK \
            FROM ZICCLOUDSYNCINGOBJECT n JOIN ZICNOTEDATA d ON d.Z_PK = n.ZNOTEDATA \
            LEFT JOIN ZICCLOUDSYNCINGOBJECT f ON f.Z_PK = n.ZFOLDER \
            WHERE n.ZNOTEDATA IS NOT NULL
            """

        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else { throw Self.failure(prepared, "query") }

        var result = AppleNotesResult()
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw Self.failure(step, "read") }
            if sqlite3_column_int64(statement, 3) != 0 {
                result.lockedSkipped += 1
                continue
            }
            if sqlite3_column_int64(statement, 4) != 0 || sqlite3_column_int64(statement, 5) == 1
                || Self.text(statement, 6) == "Recently Deleted" {
                result.deletedSkipped += 1
                continue
            }
            // No folder row: Vexi cannot tell it is not in Recently Deleted, so it is not read.
            if sqlite3_column_type(statement, 8) == SQLITE_NULL {
                result.noFolder += 1
                continue
            }
            let id = Self.text(statement, 0)
            if id.isEmpty {
                result.noIdentifier += 1
                continue
            }
            var blob = Data()
            if let bytes = sqlite3_column_blob(statement, 7) {
                blob = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 7)))
            }
            let text: String
            do {
                text = try Self.noteText(fromBlob: blob)
            } catch is EmptyText {
                result.emptyText += 1
                continue
            } catch {
                result.badData += 1
                continue
            }
            result.notes.append(AppleNote(id: id, title: Self.text(statement, 1), text: text,
                                          modified: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 2))))
        }
        return result
    }

    // MARK: SQLite helpers

    private static func failure(_ code: Int32, _ what: String) -> Error {
        if code == SQLITE_AUTH { return AppleNotesError.noAccess }
        if code == SQLITE_NOTADB { return AppleNotesError.formatChanged }
        if code == SQLITE_BUSY || code == SQLITE_LOCKED { return Busy() }
        return AppleNotesError.unreadable("\(what) failed (\(code))")
    }

    // The column names of a table. A table that is not there throws `.formatChanged`.
    private static func columns(_ db: OpaquePointer?, _ table: String) throws -> Set<String> {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else { throw failure(prepared, "schema") }
        var names: Set<String> = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw failure(step, "schema") }
            names.insert(text(statement, 1))
        }
        if names.isEmpty { throw AppleNotesError.formatChanged }
        return names
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    // MARK: Note text

    private struct BadBlob: Error {}
    private struct EmptyText: Error {}

    // The note's text: gunzip, then the protobuf path 2 (document) -> 3 (note) -> 2 (note_text).
    // The attachment placeholder U+FFFC is removed. Empty text throws EmptyText.
    static func noteText(fromBlob blob: Data) throws -> String {
        let proto = try gunzip(blob)
        guard let document = try field(2, in: proto, proto.startIndex..<proto.endIndex),
              let note = try field(3, in: proto, document),
              let textRange = try field(2, in: proto, note),
              let text = String(bytes: proto[textRange], encoding: .utf8)
        else { throw BadBlob() }
        let cleaned = text.replacingOccurrences(of: "\u{FFFC}", with: "")
        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw EmptyText() }
        return cleaned
    }

    // The first length-delimited field with this number inside `range`, or nil. Varint, 64-bit,
    // length-delimited and 32-bit fields are walked; any other wire type, a bad varint or a
    // length that runs past the end throws, so the walk never reads out of bounds.
    private static func field(_ number: UInt64, in bytes: Data, _ range: Range<Int>) throws -> Range<Int>? {
        var position = range.lowerBound
        func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 70, by: 7) {
                guard position < range.upperBound else { throw BadBlob() }
                let byte = bytes[position]
                position += 1
                if shift < 64 { value |= UInt64(byte & 0x7F) << UInt64(shift) }
                if byte & 0x80 == 0 { return value }
            }
            throw BadBlob()
        }
        while position < range.upperBound {
            let tag = try varint()
            var skip = 0
            switch tag & 7 {
            case 0: _ = try varint()
            case 1: skip = 8
            case 5: skip = 4
            case 2:
                let length = try varint()
                guard length <= UInt64(range.upperBound - position) else { throw BadBlob() }
                let found = position..<position + Int(length)
                if tag >> 3 == number { return found }
                skip = Int(length)
            default: throw BadBlob()
            }
            guard skip <= range.upperBound - position else { throw BadBlob() }
            position += skip
        }
        return nil
    }

    // Gzip is a header, raw deflate and an 8-byte trailer. COMPRESSION_ZLIB wants only the
    // raw deflate, so the header (with its optional parts) is skipped by hand.
    static func gunzip(_ blob: Data) throws -> Data {
        let bytes = [UInt8](blob)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { throw BadBlob() }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 {
            guard start + 2 <= bytes.count else { throw BadBlob() }
            start += 2 + Int(bytes[start]) + Int(bytes[start + 1]) << 8
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {
            guard let end = bytes[min(start, bytes.count)...].firstIndex(of: 0) else { throw BadBlob() }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        let end = bytes.count - 8
        guard start < end else { throw BadBlob() }
        return try inflate(Array(bytes[start..<end]))
    }

    private static func inflate(_ input: [UInt8]) throws -> Data {
        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { scratch.deallocate() }
        var stream = compression_stream(dst_ptr: scratch, dst_size: 0, src_ptr: UnsafePointer(scratch), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw BadBlob()
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        let chunk = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        return try input.withUnsafeBufferPointer { source in
            stream.src_ptr = source.baseAddress ?? UnsafePointer(scratch)
            stream.src_size = source.count
            while true {
                let status = buffer.withUnsafeMutableBufferPointer { destination -> compression_status in
                    stream.dst_ptr = destination.baseAddress!
                    stream.dst_size = chunk
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunk - stream.dst_size
                output.append(contentsOf: buffer[0..<produced])
                if output.count > maxUnzipped { throw BadBlob() }
                switch status {
                case COMPRESSION_STATUS_END: return output
                // Truncated input: no progress is possible, so stop rather than loop.
                case COMPRESSION_STATUS_OK where produced > 0 || stream.src_size > 0: continue
                default: throw BadBlob()
                }
            }
        }
    }
}

// A made-up set of notes for the UI and unit tests (launch argument), so no test reads the
// real file.
struct FakeAppleNotesSource: AppleNotesSource {
    static let launchArgument = "--vexi-fake-apple-notes"

    var result: AppleNotesResult

    init(result: AppleNotesResult = FakeAppleNotesSource.sample) {
        self.result = result
    }

    func readNotes() throws -> AppleNotesResult { result }

    // The fake when the launch argument is there, else the real file.
    static func source(arguments: [String] = ProcessInfo.processInfo.arguments) -> any AppleNotesSource {
        arguments.contains(launchArgument) ? FakeAppleNotesSource() : SQLiteAppleNotes()
    }

    static let sample = AppleNotesResult(
        notes: [
            AppleNote(id: "FAKE-NOTE-1", title: "Sourdough starter", text: "Feed the starter daily with equal flour and water.",
                      modified: Date(timeIntervalSinceReferenceDate: 783_000_000)),
            AppleNote(id: "FAKE-NOTE-2", title: "Boiler service", text: "Boiler service is due in March. Engineer is called Dave.",
                      modified: Date(timeIntervalSinceReferenceDate: 784_000_000)),
        ],
        lockedSkipped: 1, deletedSkipped: 1)
}
