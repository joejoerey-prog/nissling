import Foundation
import Testing

// Milestone 12a stage 2: Safari day notes. Everything runs in a throwaway folder with a fake Bin.
final class SafariArchiveTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()
    private var root: URL!
    private var archive: SafariArchive!

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SafariArchiveTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        archive = SafariArchive(folder: root.appending(path: "Safari"))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // 27 October 2026 (after the clocks went back), local time.
    private func at(_ hour: Int, _ minute: Int, day: Int = 27) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private func visit(_ title: String, _ url: String, _ time: Date) -> SafariVisit {
        SafariVisit(url: url, title: title, host: SQLiteSafariHistory.host(of: url), time: time)
    }

    private func row(_ title: String, _ host: String, _ time: Date) -> SafariArchiveRow {
        SafariArchiveRow(time: time, title: title, host: host)
    }

    private var sampleRows: [SafariArchiveRow] {
        [row("Tariffs explained - BBC News", "www.bbc.co.uk", at(9, 12)),
         row("Swift concurrency", "developer.apple.com", at(14, 30))]
    }

    @Test func testMarkdownParseRoundTripWithEscaping() {
        let rows = [row("A | B [C] #tag <x>", "a|b.example.com", at(9, 12)), row("Back\\slash", "x.com", at(10, 0))]
        let text = SafariArchive.markdown(day: at(12, 0), rows: rows, calendar: calendar)
        #expect(text.contains("source: Vexi Safari history"))
        #expect(text.contains("# Tuesday 27 October 2026"))
        #expect(SafariArchive.parse(text, calendar: calendar) == rows)
    }

    @Test func testRowsDropExcludedSecretsAndRepeatsKeepingEarliest() {
        let visits = [
            visit("Bank", "https://www.mybank.com/home", at(8, 0)),
            visit("Key page", "https://example.com/a?token=abcdef1234567890abcdef1234567890", at(8, 5)),
            visit("My password is hunter2 secret", "https://example.com/b", at(8, 6)),
            visit("Later", "https://news.example.com/x", at(11, 0)),
            visit("Tariffs", "https://www.bbc.co.uk/news/1", at(10, 0)),
            visit("tariffs", "https://www.bbc.co.uk/news/2", at(9, 0)),
            visit("Tariffs", "https://other.example.org/", at(9, 30)),
        ]
        let rows = SafariArchive.rows(for: visits, excludedDomains: ["mybank.com"])
        #expect(rows.map(\.title) == ["tariffs", "Tariffs", "Later"])
        #expect(rows.map(\.host) == ["bbc.co.uk", "other.example.org", "news.example.com"])
        #expect(rows.map(\.time) == rows.map(\.time).sorted())
    }

    @Test func testWriteCreatesNoteAndVerifies() throws {
        #expect(!archive.hasNote(for: at(12, 0), calendar: calendar))
        #expect(try archive.write(day: at(12, 0), rows: sampleRows, calendar: calendar) == .written)
        #expect(archive.hasNote(for: at(12, 0), calendar: calendar))
        #expect(archive.noteNames() == ["2026-10-27.md"])
        let text = try String(contentsOf: archive.noteURL(forDayKey: "2026-10-27"), encoding: .utf8)
        #expect(SafariArchive.parse(text, calendar: calendar) == sampleRows)
        #expect(!FileManager.default.fileExists(atPath: archive.folder.appending(path: ".2026-10-27.md.tmp").path))
    }

    @Test func testSecondWriteLeavesNoteUnchanged() throws {
        try archive.write(day: at(12, 0), rows: sampleRows, calendar: calendar)
        let url = archive.noteURL(forDayKey: "2026-10-27")
        let before = try String(contentsOf: url, encoding: .utf8)
        #expect(try archive.write(day: at(12, 0), rows: [row("Other", "other.com", at(1, 0))], calendar: calendar) == .alreadyThere)
        #expect(try String(contentsOf: url, encoding: .utf8) == before)
    }

    @Test func testExistingEmptyNoteThrows() throws {
        try FileManager.default.createDirectory(at: archive.folder, withIntermediateDirectories: true)
        let url = archive.noteURL(forDayKey: "2026-10-27")
        try "nothing here".write(to: url, atomically: true, encoding: .utf8)
        #expect { try archive.write(day: at(12, 0), rows: sampleRows, calendar: calendar) } throws: { ($0 as? HistoryArchive.ArchiveError) == .existingNoteIsEmpty("2026-10-27.md") }
        #expect(try String(contentsOf: url, encoding: .utf8) == "nothing here")
    }

    @Test func testEmptyRowsThrowAndCreateNothing() {
        #expect { try archive.write(day: at(12, 0), rows: [], calendar: calendar) } throws: { ($0 as? HistoryArchive.ArchiveError) == .cannotWrite }
        #expect(!FileManager.default.fileExists(atPath: archive.folder.path))
    }

    @Test func testRowsInIntervalOnlyInside() throws {
        try archive.write(day: at(12, 0), rows: sampleRows, calendar: calendar)
        try archive.write(day: at(12, 0, day: 28), rows: [row("Next day", "n.com", at(9, 0, day: 28))], calendar: calendar)
        let morning = DateInterval(start: at(9, 0), end: at(12, 0))
        #expect(archive.rows(in: morning, calendar: calendar).map(\.title) == ["Tariffs explained - BBC News"])
        let both = DateInterval(start: at(0, 0), end: at(23, 59, day: 28))
        #expect(archive.rows(in: both, calendar: calendar).map(\.title) == ["Tariffs explained - BBC News", "Swift concurrency", "Next day"])
        #expect(archive.rows(in: DateInterval(start: at(0, 0, day: 29), end: at(23, 0, day: 29)), calendar: calendar).isEmpty)
    }

    @Test func testSearchNeedsEveryWordIgnoringCaseAndAccents() throws {
        try archive.write(day: at(12, 0), rows: [row("Café Guide", "food.example.com", at(9, 0)),
                                                  row("Cafe Table", "other.com", at(10, 0))], calendar: calendar)
        #expect(archive.search(["CAFE", "guide"], in: nil, calendar: calendar).map(\.title) == ["Café Guide"])
        #expect(archive.search(["cafe"], in: nil, calendar: calendar).count == 2)
        #expect(archive.search(["cafe", "food"], in: nil, calendar: calendar).count == 1)
        #expect(archive.search(["cafe", "nothing"], in: nil, calendar: calendar).isEmpty)
        #expect(archive.search(["cafe"], in: DateInterval(start: at(0, 0, day: 1), end: at(0, 0, day: 2)), calendar: calendar).isEmpty)
    }

    @Test func testTrashAllMovesOnlyDayNotes() throws {
        try archive.write(day: at(12, 0), rows: sampleRows, calendar: calendar)
        try archive.write(day: at(12, 0, day: 28), rows: sampleRows, calendar: calendar)
        let other = archive.folder.appending(path: "notes.md")
        try "mine".write(to: other, atomically: true, encoding: .utf8)
        var moved: [String] = []
        archive.moveToBin = { moved.append($0.lastPathComponent) }
        try archive.trashAll()
        #expect(moved == ["2026-10-27.md", "2026-10-28.md"])
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func testNoteNamesIgnoreNonDateFiles() throws {
        try FileManager.default.createDirectory(at: archive.folder, withIntermediateDirectories: true)
        for name in ["2026-10-27.md", "notes.md", "2026-10-27.txt", ".2026-10-26.md.tmp", "2026-1-2.md"] {
            try "x".write(to: archive.folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        #expect(archive.noteNames() == ["2026-10-27.md"])
    }
}
