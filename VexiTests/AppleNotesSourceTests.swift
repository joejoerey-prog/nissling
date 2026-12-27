import Foundation
import SQLite3
import Testing

final class AppleNotesSourceTests {
    private var root: URL!
    private var path: String { root.appending(path: "NoteStore.sqlite").path }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "AppleNotesSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Blob builders

    private func varint(_ value: Int) -> [UInt8] {
        var rest = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(rest & 0x7F)
            rest >>= 7
            if rest != 0 { byte |= 0x80 }
            out.append(byte)
        } while rest != 0
        return out
    }

    private func field(_ number: Int, _ payload: [UInt8]) -> [UInt8] {
        varint(number << 3 | 2) + varint(payload.count) + payload
    }

    // document (2) -> note (3) -> note_text (2)
    private func proto(_ text: String) -> [UInt8] {
        field(2, field(3, field(2, Array(text.utf8))))
    }

    // A gzip file around one stored (uncompressed) deflate block. `name` adds the optional
    // file name field, `extra` the optional extra field.
    private func storedGzip(_ payload: [UInt8], name: Bool = false, extra: Bool = false) -> Data {
        var out: [UInt8] = [0x1F, 0x8B, 8, (name ? 8 : 0) | (extra ? 4 : 0), 0, 0, 0, 0, 0, 3]
        if extra { out += [3, 0, 1, 2, 3] }
        if name { out += Array("note.txt".utf8) + [0] }
        let length = payload.count
        out += [1, UInt8(length & 0xFF), UInt8(length >> 8), UInt8(~length & 0xFF), UInt8((~length >> 8) & 0xFF)]
        out += payload
        out += [UInt8](repeating: 0, count: 8)
        return Data(out)
    }

    private func realGzip(_ payload: [UInt8]) throws -> Data {
        let input = root.appending(path: "input-\(UUID().uuidString).bin")
        try Data(payload).write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", input.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    // MARK: Database builder

    private final class Store {
        var db: OpaquePointer?
        init(_ path: String) {
            sqlite3_open(path, &db)
        }
        deinit { sqlite3_close(db) }
        func run(_ sql: String) {
            #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, Comment(rawValue: sql))
        }
        func addData(_ pk: Int, _ blob: Data) {
            var statement: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT INTO ZICNOTEDATA (Z_PK, ZDATA) VALUES (?, ?)", -1, &statement, nil)
            sqlite3_bind_int(statement, 1, Int32(pk))
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            #expect(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
        }
    }

    private func makeStore(withNotesTable: Bool = true) -> Store {
        let store = Store(path)
        store.run("""
            CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER TEXT, ZTITLE1 TEXT, ZTITLE2 TEXT, \
            ZNOTEDATA INTEGER, ZFOLDER INTEGER, ZFOLDERTYPE INTEGER, ZMODIFICATIONDATE1 REAL, \
            ZISPASSWORDPROTECTED INTEGER, ZMARKEDFORDELETION INTEGER)
            """)
        if withNotesTable { store.run("CREATE TABLE ZICNOTEDATA (Z_PK INTEGER PRIMARY KEY, ZDATA BLOB)") }
        store.run("INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2, ZFOLDERTYPE) VALUES (1, 'Notes', 0)")
        store.run("INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2, ZFOLDERTYPE) VALUES (2, 'Recently Deleted', 1)")
        store.run("INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2, ZFOLDERTYPE) VALUES (3, 'Recently Deleted', 0)")
        return store
    }

    // Row pk `pk` points at note data `pk`.
    private func addNote(_ store: Store, _ pk: Int, id: String? = nil, title: String = "Title", blob: Data,
                         folder: Int = 1, modified: Double = 1000, locked: Int = 0, deleted: Int = 0) {
        store.addData(pk, blob)
        store.run("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZIDENTIFIER, ZTITLE1, ZNOTEDATA, ZFOLDER, ZMODIFICATIONDATE1, \
            ZISPASSWORDPROTECTED, ZMARKEDFORDELETION) \
            VALUES (\(pk + 100), '\(id ?? "ID-\(pk)")', '\(title)', \(pk), \(folder), \(modified), \(locked), \(deleted))
            """)
    }

    private func read() throws -> AppleNotesResult {
        try SQLiteAppleNotes(path: path).readNotes()
    }

    // MARK: Tests

    @Test func testNormalNote() throws {
        let store = makeStore()
        addNote(store, 1, id: "ABC-1", title: "Shopping", blob: storedGzip(proto("Milk and eggs")))
        let result = try read()
        #expect(result.notes == [AppleNote(id: "ABC-1", title: "Shopping", text: "Milk and eggs",
                                                modified: Date(timeIntervalSinceReferenceDate: 1000))])
        #expect(result.notesRead == 1)
        let ok1 = [result.lockedSkipped, result.deletedSkipped, result.unreadableSkipped] == [0, 0, 0]
        #expect(ok1)
    }

    @Test func testRealGzipWithFileNameField() throws {
        let store = makeStore()
        let text = String(repeating: "Boiler service is due in March. ", count: 400)
        addNote(store, 1, blob: try realGzip(proto(text)))
        #expect((try read().notes.first?.text) == text)
    }

    @Test func testOptionalGzipFieldsAreSkipped() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("with fields"), name: true, extra: true))
        #expect((try read().notes.first?.text) == "with fields")
    }

    @Test func testLockedNoteSkippedAndCounted() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("secret")), locked: 1)
        let result = try read()
        #expect(result.notes.isEmpty)
        #expect(result.lockedSkipped == 1)
    }

    @Test func testRecentlyDeletedFolderTypeSkipped() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("gone")), folder: 2)
        let result = try read()
        #expect(result.notes.isEmpty)
        #expect(result.deletedSkipped == 1)
    }

    @Test func testRecentlyDeletedFolderNameSkipped() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("gone")), folder: 3)
        #expect(try read().deletedSkipped == 1)
    }

    @Test func testMarkedForDeletionSkipped() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("gone")), deleted: 1)
        let result = try read()
        #expect(result.notes.isEmpty)
        #expect(result.deletedSkipped == 1)
    }

    @Test func testCorruptGzipIsUnreadable() throws {
        let store = makeStore()
        addNote(store, 1, blob: Data("not gzip at all, just words".utf8))
        var broken = storedGzip(proto("hello world"))
        broken[12] = 0xFF // the stored block's length no longer matches
        addNote(store, 2, blob: broken)
        addNote(store, 3, blob: Data())
        addNote(store, 4, blob: storedGzip(proto("fine")))
        let result = try read()
        #expect(result.notes.map(\.text) == ["fine"])
        #expect(result.unreadableSkipped == 3)
        let ok1 = [result.badData, result.emptyText, result.noFolder, result.noIdentifier] == [3, 0, 0, 0]
        #expect(ok1)
    }

    @Test func testTruncatedDeflateIsUnreadable() throws {
        let store = makeStore()
        let whole = try realGzip(Array(proto(String(repeating: "abc def ", count: 500))))
        addNote(store, 1, blob: whole.prefix(whole.count / 2) + Data(count: 8))
        #expect(try read().badData == 1)
    }

    @Test func testTruncatedProtobufIsUnreadable() throws {
        let store = makeStore()
        let whole = proto("some long note text here")
        addNote(store, 1, blob: storedGzip(Array(whole.dropLast(5))))
        addNote(store, 2, blob: storedGzip([0x12]))
        addNote(store, 3, blob: storedGzip([0x12, 0xFF, 0xFF, 0xFF]))
        addNote(store, 4, blob: storedGzip([0x13, 0x01])) // a group wire type
        let result = try read()
        #expect(result.notes.isEmpty)
        #expect(result.badData == 4)
        #expect(result.unreadableSkipped == 4)
    }

    @Test func testUnknownFieldsAreSkipped() throws {
        let store = makeStore()
        // A varint field (1), a fixed64 (4) and a fixed32 (5) around the real fields.
        let note = [0x28, 0x96, 0x01] + field(3, Array("meta".utf8)) + field(2, Array("kept".utf8))
        let doc = [0x08, 0x05] + [0x21] + [UInt8](repeating: 1, count: 8) + [0x2D, 1, 2, 3, 4] + field(3, note)
        addNote(store, 1, blob: storedGzip(field(2, doc)))
        #expect((try read().notes.first?.text) == "kept")
    }

    @Test func testEmptyTextIsUnreadable() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("\u{FFFC}\u{FFFC}\n ")))
        addNote(store, 2, blob: storedGzip(proto("")))
        let result = try read()
        #expect(result.notes.isEmpty)
        #expect(result.emptyText == 2)
        #expect(result.unreadableSkipped == 2)
    }

    @Test func testAttachmentPlaceholderRemoved() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("before\u{FFFC}after\u{FFFC}")))
        #expect((try read().notes.first?.text) == "beforeafter")
    }

    @Test func testModifiedDateIsSecondsFrom2001() throws {
        let store = makeStore()
        // 1 January 2026 00:00 UTC is 788 918 400 seconds after 1 January 2001.
        addNote(store, 1, blob: storedGzip(proto("dated")), modified: 788_918_400)
        #expect((try read().notes.first?.modified) == Date(timeIntervalSince1970: 1_767_225_600))
    }

    @Test func testMissingNoteDataTableThrowsFormatChanged() {
        _ = makeStore(withNotesTable: false)
        #expect { try read() } throws: { ($0 as? AppleNotesError) == .formatChanged }
    }

    @Test func testMissingRequiredColumnThrowsFormatChanged() {
        let store = Store(path)
        store.run("CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER TEXT)")
        store.run("CREATE TABLE ZICNOTEDATA (Z_PK INTEGER PRIMARY KEY, ZDATA BLOB)")
        #expect { try read() } throws: { ($0 as? AppleNotesError) == .formatChanged }
    }

    // A table with the required columns minus `drop`, plus the optional deletion flag when asked.
    private func makeSchema(dropping drop: Set<String> = [], deletionFlag: Bool = true) -> Store {
        let store = Store(path)
        let columns = ["Z_PK INTEGER PRIMARY KEY", "ZIDENTIFIER TEXT", "ZTITLE1 TEXT", "ZTITLE2 TEXT", "ZNOTEDATA INTEGER",
                       "ZFOLDER INTEGER", "ZFOLDERTYPE INTEGER", "ZMODIFICATIONDATE1 REAL", "ZISPASSWORDPROTECTED INTEGER"]
            + (deletionFlag ? ["ZMARKEDFORDELETION INTEGER"] : [])
        let kept = columns.filter { column in !drop.contains(String(column.split(separator: " ")[0])) }
        store.run("CREATE TABLE ZICCLOUDSYNCINGOBJECT (\(kept.joined(separator: ", ")))")
        store.run("CREATE TABLE ZICNOTEDATA (Z_PK INTEGER PRIMARY KEY, ZDATA BLOB)")
        return store
    }

    @Test func testMarkedForDeletionColumnIsOptional() throws {
        let store = makeSchema(deletionFlag: false)
        store.addData(1, storedGzip(proto("still here")))
        store.run("INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2, ZFOLDERTYPE) VALUES (1, 'Notes', 0)")
        store.run("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZIDENTIFIER, ZTITLE1, ZNOTEDATA, ZFOLDER, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED) \
            VALUES (2, 'X', 'T', 1, 1, 5, 0)
            """)
        #expect(try read().notes.map(\.text) == ["still here"])
    }

    @Test func testMissingFolderColumnThrowsFormatChanged() {
        _ = makeSchema(dropping: ["ZFOLDER"])
        #expect { try read() } throws: { ($0 as? AppleNotesError) == .formatChanged }
    }

    @Test func testMissingBothFolderIdentifiersThrowsFormatChanged() {
        _ = makeSchema(dropping: ["ZFOLDERTYPE", "ZTITLE2"])
        #expect { try read() } throws: { ($0 as? AppleNotesError) == .formatChanged }
    }

    @Test(arguments: ["ZFOLDERTYPE", "ZTITLE2"])
    func testOneFolderIdentifierIsEnough(dropped: String) throws {
        try? FileManager.default.removeItem(atPath: path)
        let store = makeSchema(dropping: [dropped])
        store.addData(1, storedGzip(proto("kept")))
        store.run("INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK) VALUES (1)")
        store.run("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZIDENTIFIER, ZNOTEDATA, ZFOLDER, ZISPASSWORDPROTECTED) VALUES (2, 'X', 1, 1, 0)
            """)
        #expect(try read().notes.map(\.text) == ["kept"], Comment(rawValue: dropped))
    }

    @Test func testNoteWithoutFolderRowIsUnreadableNotRead() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("orphan")), folder: 99)
        addNote(store, 2, blob: storedGzip(proto("fine")))
        let result = try read()
        #expect(result.notes.map(\.text) == ["fine"])
        #expect(result.noFolder == 1)
        #expect(result.unreadableSkipped == 1)
    }

    @Test func testNoteWithoutIdentifierIsCounted() throws {
        let store = makeStore()
        addNote(store, 1, id: "", blob: storedGzip(proto("no id")))
        addNote(store, 2, blob: storedGzip(proto("fine")))
        let result = try read()
        #expect(result.notes.map(\.text) == ["fine"])
        #expect(result.noIdentifier == 1)
        #expect(result.unreadableSkipped == 1)
    }

    @Test func testBusyFileIsReadFromACopyThatIsDeleted() throws {
        let store = makeStore()
        addNote(store, 1, blob: storedGzip(proto("busy but readable")))
        let holder = Store(path)
        holder.run("BEGIN EXCLUSIVE") // readers now get SQLITE_BUSY
        let temp = root.appending(path: "temp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let result = try SQLiteAppleNotes(path: path, tempRoot: temp).readNotes()
        #expect(result.notes.map(\.text) == ["busy but readable"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.path) == [], "The copy is deleted")
        holder.run("ROLLBACK")
        _ = store
    }

    @Test func testMissingFileThrowsMissing() {
        #expect { try SQLiteAppleNotes(path: root.appending(path: "none.sqlite").path).readNotes() } throws: { ($0 as? AppleNotesError) == .missing }
    }

    @Test func testNotADatabaseThrowsFormatChanged() throws {
        try Data("this is not a database, only text".utf8).write(to: URL(fileURLWithPath: path))
        #expect { try read() } throws: { ($0 as? AppleNotesError) == .formatChanged }
    }

    @Test func testFakeSourceReturnsItsResult() throws {
        let fake = FakeAppleNotesSource()
        #expect(try fake.readNotes() == FakeAppleNotesSource.sample)
        #expect(FakeAppleNotesSource.sample.notesRead == 2)
    }
}
