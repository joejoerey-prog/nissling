import Foundation
import SQLite3
import Testing

// Made-up Mail folders only. Nothing here touches the real ~/Library/Mail.
final class MailFileSourceTests {
    private var root: URL!

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "MailFileSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixture

    private var versionFolder: URL { root.appending(path: "V10") }

    private func run(_ db: OpaquePointer?, _ sql: String) {
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, Comment(rawValue: sql))
    }

    // Mailboxes: 1 ordinary inbox, 2 Gmail All Mail, 3 Gmail inbox (label target), 4 Sent.
    // Senders: 1 "Sam Jones" <sam@example.com>, 2 bare address.
    private func makeIndex(brokenLabels: Bool = false, _ rows: [(id: Int, mailbox: Int, date: Int, read: Int, deleted: Int, subject: String)]) throws {
        try FileManager.default.createDirectory(at: versionFolder.appending(path: "MailData"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(versionFolder.appending(path: "MailData/Envelope Index").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        run(db, """
            CREATE TABLE messages (ROWID INTEGER PRIMARY KEY, sender INTEGER, subject INTEGER, date_received INTEGER, mailbox INTEGER, read INTEGER, deleted INTEGER, flags INTEGER);
            CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY, subject TEXT);
            CREATE TABLE addresses (ROWID INTEGER PRIMARY KEY, address TEXT, comment TEXT);
            CREATE TABLE mailboxes (ROWID INTEGER PRIMARY KEY, url TEXT);
            CREATE TABLE labels (\(brokenLabels ? "message INTEGER" : "message_id INTEGER"), mailbox_id INTEGER);
            INSERT INTO mailboxes VALUES (1, 'imap://x/INBOX'), (2, 'imap://g/%5BGmail%5D/All%20Mail'), (3, 'imap://g/INBOX'), (4, 'imap://x/Sent');
            INSERT INTO addresses VALUES (1, 'sam@example.com', 'Sam Jones'), (2, 'bare@example.com', '');
            """)
        for row in rows {
            run(db, "INSERT INTO subjects VALUES (\(row.id), 'Subject \(row.subject)')")
            run(db, "INSERT INTO messages VALUES (\(row.id), \(row.id % 2 == 0 ? 2 : 1), \(row.id), \(row.date), \(row.mailbox), \(row.read), \(row.deleted), 0)")
        }
    }

    private func addLabel(_ message: Int, _ mailbox: Int) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(versionFolder.appending(path: "MailData/Envelope Index").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        run(db, "INSERT INTO labels VALUES (\(message), \(mailbox))")
    }

    private func writeEmlx(_ name: String, _ message: String, countOverride: Int? = nil) throws {
        let folder = versionFolder.appending(path: "ABC.mbox/Data/1/2/Messages")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.emlx(message, countOverride: countOverride).write(to: folder.appending(path: name))
    }

    private static func emlx(_ message: String, countOverride: Int? = nil) -> Data {
        var data = Data("\(countOverride ?? message.utf8.count)\n".utf8)
        data.append(Data(message.utf8))
        data.append(Data("\n<?xml version=\"1.0\"?><plist></plist>".utf8))
        return data
    }

    private func subjects(_ headers: [MailFileHeader]) -> [String] {
        headers.map(\.item.subject)
    }

    // MARK: Database

    @Test func testOrdinaryInboxAndSenderNames() throws {
        try makeIndex([(1, 1, 100, 0, 0, "a"), (2, 1, 200, 1, 0, "b")])
        let found = try MailFileSource(root: root).recentHeaders(limit: 10)
        #expect(subjects(found) == ["Subject b", "Subject a"], "Newest first, read ones included")
        #expect(found[1].item.senderName == "Sam Jones")
        #expect(found[1].item.senderAddress == "sam@example.com")
        #expect(found[0].item.senderName == "bare@example.com", "No display name falls back to the address")
        #expect(found[0].item.date == Date(timeIntervalSince1970: 200))
        #expect(found[0].item.isRead)
        #expect(!found[1].item.isRead)
    }

    @Test func testGmailLabelInbox() throws {
        try makeIndex([(1, 2, 100, 0, 0, "labelled"), (2, 2, 200, 0, 0, "archived")])
        try addLabel(1, 3)
        let found = try MailFileSource(root: root).recentHeaders(limit: 10)
        #expect(subjects(found) == ["Subject labelled"], "Only the label to an inbox counts")
    }

    @Test func testDeletedAndNonInboxSkipped() throws {
        try makeIndex([(1, 1, 100, 0, 1, "deleted"), (2, 4, 200, 0, 0, "sent"), (3, 1, 300, 0, 0, "kept")])
        #expect(subjects(try MailFileSource(root: root).recentHeaders(limit: 10)) == ["Subject kept"])
    }

    @Test func testUnreadSkipsRead() throws {
        try makeIndex([(1, 1, 100, 1, 0, "read"), (2, 1, 200, 0, 0, "unread")])
        let found = try MailFileSource(root: root).unread(limit: 10)
        #expect(found.map(\.header.item.subject) == ["Subject unread"])
    }

    @Test func testDistinctWhenInboxAndLabel() throws {
        try makeIndex([(1, 1, 100, 0, 0, "both")])
        try addLabel(1, 3)
        try addLabel(1, 1)
        #expect(try MailFileSource(root: root).recentHeaders(limit: 10).count == 1)
    }

    @Test func testLimit() throws {
        try makeIndex([(1, 1, 100, 0, 0, "a"), (2, 1, 200, 0, 0, "b"), (3, 1, 300, 0, 0, "c")])
        #expect(subjects(try MailFileSource(root: root).recentHeaders(limit: 2)) == ["Subject c", "Subject b"])
        #expect(try MailFileSource(root: root).recentHeaders(limit: 0) == [])
    }

    @Test func testHighestVersionFolderWins() throws {
        try makeIndex([(1, 1, 100, 0, 0, "old")])
        try FileManager.default.moveItem(at: versionFolder, to: root.appending(path: "V2"))
        try makeIndex([(1, 1, 100, 0, 0, "new")])
        #expect(subjects(try MailFileSource(root: root).recentHeaders(limit: 5)) == ["Subject new"])
    }

    @Test func testChangedSchemaThrows() throws {
        try makeIndex(brokenLabels: true, [(1, 1, 100, 0, 0, "a")])
        #expect { try MailFileSource(root: root).recentHeaders(limit: 5) } throws: { error in (error as? MailFileError) == .changedFormat("labels.message_id") }
    }

    @Test func testMissingFolder() {
        let source = MailFileSource(root: root.appending(path: "nowhere"))
        #expect { try source.recentHeaders(limit: 5) } throws: { ($0 as? MailFileError) == .missing }
        #expect(source.lastSynced() == nil)
    }

    @Test func testNoVersionFolderOrNoIndexIsMissing() throws {
        #expect { try MailFileSource(root: root).recentHeaders(limit: 5) } throws: { ($0 as? MailFileError) == .missing }
        try FileManager.default.createDirectory(at: versionFolder, withIntermediateDirectories: true)
        #expect { try MailFileSource(root: root).recentHeaders(limit: 5) } throws: { ($0 as? MailFileError) == .missing }
    }

    @Test func testGarbageDatabaseIsUnreadableNotACrash() throws {
        try FileManager.default.createDirectory(at: versionFolder.appending(path: "MailData"), withIntermediateDirectories: true)
        try Data("this is not sqlite at all, just text".utf8).write(to: versionFolder.appending(path: "MailData/Envelope Index"))
        #expect { try MailFileSource(root: root).recentHeaders(limit: 5) } throws: { error in
            guard case .unreadable = error as? MailFileError else { return false }
            return true
        }
    }

    @Test func testLastSyncedIsNewerOfFileAndWal() throws {
        try makeIndex([(1, 1, 100, 0, 0, "a")])
        let database = versionFolder.appending(path: "MailData/Envelope Index")
        let wal = versionFolder.appending(path: "MailData/Envelope Index-wal")
        try Data().write(to: wal)
        let old = Date(timeIntervalSince1970: 1_000_000), recent = Date(timeIntervalSince1970: 2_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: database.path)
        try FileManager.default.setAttributes([.modificationDate: recent], ofItemAtPath: wal.path)
        #expect(MailFileSource(root: root).lastSynced() == recent)
    }

    // MARK: Message files

    @Test func testUnreadTextFromEmlxAndPartial() throws {
        try makeIndex([(1, 1, 100, 0, 0, "full"), (2, 1, 200, 0, 0, "partial")])
        try writeEmlx("1.emlx", "From: a@b.c\nSubject: x\n\nHello full\n")
        try writeEmlx("2.partial.emlx", "From: a@b.c\nSubject: y\n\nHello partial\n")
        let found = try MailFileSource(root: root).unread(limit: 10)
        #expect(found.map(\.body) == ["Hello partial", "Hello full"])
    }

    @Test func testMissingFileKeepsMessage() throws {
        try makeIndex([(1, 1, 100, 0, 0, "nofile")])
        let found = try MailFileSource(root: root).unread(limit: 10)
        #expect(found.count == 1)
        #expect(found[0].body == "")
        #expect(!found[0].isBulk)
    }

    @Test func testBadFileKeepsMessage() throws {
        try makeIndex([(1, 1, 100, 0, 0, "bad")])
        try writeEmlx("1.emlx", "garbage")
        try Data([0xFF, 0x00, 0x13]).write(to: versionFolder.appending(path: "ABC.mbox/Data/1/2/Messages/1.emlx"))
        let found = try MailFileSource(root: root).unread(limit: 10)
        #expect(found.map(\.body) == [""])
    }

    @Test func testBulkFlagReachesMessage() throws {
        try makeIndex([(1, 1, 100, 0, 0, "news")])
        try writeEmlx("1.emlx", "From: a@b.c\nList-Unsubscribe: <mailto:u@b.c>\n\nSale\n")
        #expect(try MailFileSource(root: root).unread(limit: 5)[0].isBulk)
    }

    // MARK: EmlxReader

    private func parse(_ message: String, countOverride: Int? = nil) -> EmlxReader.Parsed {
        EmlxReader.parse(Self.emlx(message, countOverride: countOverride))
    }

    @Test func testEmlxPlain() {
        let parsed = parse("From: a@b.c\nSubject: hi\nContent-Type: text/plain; charset=utf-8\n\nCafé crème ☕\nSecond line\n")
        #expect(parsed.body == "Café crème ☕\nSecond line")
        #expect(!parsed.isBulk)
    }

    @Test func testEmlxCRLFAndFoldedHeaders() {
        let parsed = parse("From: a@b.c\r\nContent-Type: text/plain;\r\n charset=utf-8\r\nList-Unsubscribe:\r\n <mailto:u@b.c>\r\n\r\nLine one\r\nLine two\r\n")
        #expect(parsed.body == "Line one\nLine two")
        #expect(parsed.isBulk)
    }

    @Test func testEmlxMessageIDLosesBracketsAndSpaces() {
        #expect(parse("From: a@b.c\nMessage-ID: <abc.123@mail.example.com>\n\nHi\n").messageID == "abc.123@mail.example.com")
        #expect(parse("From: a@b.c\nmessage-id:   xyz@b.c  \n\nHi\n").messageID == "xyz@b.c")
        #expect(parse("From: a@b.c\n\nHi\n").messageID == "")
    }

    @Test func testEmlxFoldedMessageID() {
        let parsed = parse("From: a@b.c\r\nMessage-ID:\r\n <folded.1@mail.example.com>\r\nSubject: x\r\n\r\nHi\r\n")
        #expect(parsed.messageID == "folded.1@mail.example.com")
        #expect(parsed.body == "Hi")
    }

    @Test func testMessageIDReachesMessage() throws {
        try makeIndex([(1, 1, 100, 0, 0, "id")])
        try writeEmlx("1.emlx", "From: a@b.c\nMessage-ID: <id.1@b.c>\n\nHello\n")
        #expect(try MailFileSource(root: root).unread(limit: 5)[0].messageID == "id.1@b.c")
    }

    @Test func testEmlxMultipartPrefersPlain() {
        let parsed = parse("""
            Content-Type: multipart/alternative; boundary="BB"

            --BB
            Content-Type: text/plain; charset=utf-8

            Plain wins
            --BB
            Content-Type: text/html; charset=utf-8

            <p>HTML loses</p>
            --BB--
            """)
        #expect(parsed.body == "Plain wins")
    }

    @Test func testEmlxNestedMultipart() {
        let parsed = parse("""
            Content-Type: multipart/mixed; boundary="OUT"

            --OUT
            Content-Type: multipart/related; boundary="IN"

            --IN
            Content-Type: multipart/alternative; boundary="DEEP"

            --DEEP
            Content-Type: text/plain

            Deep text
            --DEEP--
            --IN--
            --OUT--
            """)
        #expect(parsed.body == "Deep text")
    }

    @Test func testEmlxDepthLimit() {
        var message = "Content-Type: multipart/mixed; boundary=\"B0\"\n\n--B0\n"
        for level in 1...6 {
            message += "Content-Type: multipart/mixed; boundary=\"B\(level)\"\n\n--B\(level)\n"
        }
        message += "Content-Type: text/plain\n\nToo deep\n"
        for level in stride(from: 6, through: 0, by: -1) { message += "--B\(level)--\n" }
        #expect(parse(message).body == "")
    }

    @Test func testEmlxBase64() {
        let encoded = Data("Héllo base64 ✓".utf8).base64EncodedString(options: .lineLength64Characters)
        let parsed = parse("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: base64\n\n\(encoded)\n")
        #expect(parsed.body == "Héllo base64 ✓")
    }

    @Test func testEmlxQuotedPrintable() {
        let parsed = parse("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: quoted-printable\n\nCaf=C3=A9 and a soft =\nbreak\n")
        #expect(parsed.body == "Café and a soft break")
    }

    @Test func testEmlxLatin1Charset() {
        let parsed = parse("Content-Type: text/plain; charset=iso-8859-1\nContent-Transfer-Encoding: quoted-printable\n\nCaf=E9\n")
        #expect(parsed.body == "Café")
    }

    @Test func testEmlxInvalidUTF8FallsBackToLatin1() throws {
        let message = Data("From: a@b.c\n\nCaf".utf8) + Data([0xE9])
        let data = Data("\(message.count)\n".utf8) + message
        #expect(EmlxReader.parse(data).body == "Café")
    }

    @Test func testEmlxHTMLOnlyStripped() {
        let parsed = parse("Content-Type: text/html; charset=utf-8\n\n<html><head><style>p{color:red}</style></head><body><p>Hello&nbsp;<b>world</b> &amp; co</p><script>evil()</script></body></html>\n")
        #expect(parsed.body == "Hello world & co")
    }

    @Test func testEmlxAttachmentSkipped() {
        let parsed = parse("""
            Content-Type: multipart/mixed; boundary="M"

            --M
            Content-Type: text/plain

            The note
            --M
            Content-Type: text/plain; name="secret.txt"
            Content-Disposition: attachment; filename="secret.txt"

            ATTACHED TEXT
            --M--
            """)
        #expect(parsed.body == "The note")
    }

    @Test func testEmlxGarbageIsEmpty() {
        #expect(EmlxReader.parse(Data()) == EmlxReader.empty)
        #expect(EmlxReader.parse(Data([0xFF, 0xFE, 0x00, 0x0A, 0x01])) == EmlxReader.empty)
        #expect(EmlxReader.parse(Data("not a count\nFrom: x\n\nbody".utf8)) == EmlxReader.empty)
        #expect(EmlxReader.parse(Data("-5\nFrom: x\n\nbody".utf8)) == EmlxReader.empty)
        #expect(parse("Content-Type: multipart/mixed\n\nno boundary").body == "")
    }

    @Test func testEmlxPartialFileCountTooBig() {
        let parsed = parse("From: a@b.c\n\nCut short", countOverride: 5000)
        #expect(parsed.body.hasPrefix("Cut short"))
    }

    @Test func testEmlxInputCapped() {
        var data = Data("999999999\nFrom: a@b.c\n\n".utf8)
        data.append(Data(repeating: 0x61, count: EmlxReader.maxInputBytes + 1000))
        #expect(EmlxReader.parse(data).body.utf8.count <= EmlxReader.maxInputBytes)
    }
}
