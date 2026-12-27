import Foundation
import Testing

final class QuickNoteTests {
    private var root: URL!
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    // Tuesday 27 October 2026, 09:05 UTC.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 9, minute: 5))!
    }
    private var inbox: URL { root.appending(path: "Nissling/Inbox.md") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "QuickNoteTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func save(_ text: String, vault: URL? = nil, useRoot: Bool = true) -> QuickNote.Outcome {
        QuickNote.save(text, vaultRoot: useRoot ? root : vault, now: now, calendar: calendar)
    }

    @Test func testParseBothPrefixesAndCase() {
        #expect(QuickNote.parse("note: buy milk") == "buy milk")
        #expect(QuickNote.parse("  Quick Note:  call Sam ") == "call Sam")
        #expect(QuickNote.parse("NOTE:x") == "x")
    }

    @Test func testParseWithoutColon() {
        #expect(QuickNote.parse("note test 3") == "test 3")
        #expect(QuickNote.parse("Quick note call Sam") == "call Sam")
        #expect(QuickNote.parse("note this down") == "this down")
        #expect(QuickNote.parse("note") == "")
    }

    @Test func testParseQuotesAndSpaceBeforeColon() {
        #expect(QuickNote.parse("\u{201C}note: test two\u{201D}") == "test two")
        #expect(QuickNote.parse("\"note: buy milk\"") == "buy milk")
        #expect(QuickNote.parse("note : test one") == "test one")
        #expect(QuickNote.parse("'quick  note : call Sam'") == "call Sam")
        #expect(QuickNote.parse("note: Sam said \"hi\"") == "Sam said \"hi\"", "Unquoted messages keep their own quotes")
    }

    @Test func testParseEmptyAndNonMatches() {
        #expect(QuickNote.parse("note:") == "")
        #expect(QuickNote.parse("quick note:   ") == "")
        #expect(QuickNote.parse("notes: hi") == nil)
        #expect(QuickNote.parse("noted, thanks") == nil)
        #expect(QuickNote.parse("notebook ideas") == nil)
        #expect(QuickNote.parse("hello note: x") == nil)
    }

    @Test func testCreatesFileWithHeaderAndLine() throws {
        #expect(save("buy milk") == .saved("buy milk"))
        #expect(try String(contentsOf: inbox, encoding: .utf8) == "# Inbox\n\n- 27/10/2026 09:05 buy milk\n")
    }

    @Test func testAppendsWithoutChangingEarlierContent() throws {
        _ = save("one")
        let first = try String(contentsOf: inbox, encoding: .utf8)
        _ = save("two")
        #expect(try String(contentsOf: inbox, encoding: .utf8) == (first + "- 27/10/2026 09:05 two\n"))
    }

    @Test func testFileWithoutTrailingNewline() throws {
        try FileManager.default.createDirectory(at: inbox.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("# Inbox\n\n- old".utf8).write(to: inbox)
        _ = save("new")
        #expect(try String(contentsOf: inbox, encoding: .utf8) == "# Inbox\n\n- old\n- 27/10/2026 09:05 new\n")
    }

    @Test func testNewlinesFlattened() throws {
        #expect(save("a\nb\r\nc") == .saved("a b  c"))
        #expect(try String(contentsOf: inbox, encoding: .utf8).hasSuffix("- 27/10/2026 09:05 a b  c\n"))
    }

    @Test func testSecretRefusedAndNothingWritten() {
        #expect(save("my password: hunter2hunter2") == .secret)
        #expect(!FileManager.default.fileExists(atPath: inbox.path))
    }

    @Test func testNoVaultAndEmpty() {
        #expect(save("hi", useRoot: false) == .noVault)
        #expect(save("   ") == .empty)
        #expect(!FileManager.default.fileExists(atPath: inbox.path))
    }

    @Test func testReplyLines() {
        #expect(QuickNote.reply(for: .saved("x")) == "Noted in Inbox.md: x")
        #expect(!QuickNote.reply(for: .failed).isEmpty)
    }
}
