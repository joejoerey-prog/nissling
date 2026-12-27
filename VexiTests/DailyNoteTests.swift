import Foundation
import Testing

final class DailyNoteTests {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private var root: URL!

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "DailyNoteTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func day(_ d: Int, _ m: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }

    private func event(_ title: String, _ date: Date, allDay: Bool = false) -> CalendarItem {
        CalendarItem(title: title, start: date, end: date.addingTimeInterval(3600), isAllDay: allDay, calendarName: "Home")
    }

    private func dailyFile(_ d: Date) -> URL { DailyNote.fileURL(for: d, vaultRoot: root, calendar: calendar) }

    @Test func testUKFileName() {
        #expect(DailyNote.fileName(for: day(7, 11), calendar: calendar) == "07-11-2026.md")
        #expect(dailyFile(day(7, 11)).path.hasSuffix("/Nissling/Daily/07-11-2026.md"))
    }

    @Test func testTextHasSectionsAndSortedEvents() {
        let text = DailyNote.text(day: day(7, 11),
                                  events: [event("Dentist", day(7, 11, 14, 30)), event("Standup", day(7, 11, 9, 5)),
                                           event("Birthday", day(7, 11), allDay: true)],
                                  noteLines: ["- 10:00 buy milk"], calendar: calendar)
        #expect(text.hasPrefix("# 07/11/2026"))
        #expect(text.contains("## Calendar"))
        #expect(text.contains("## Notes"))
        #expect(text.contains("- 09:05 Standup\n- 14:30 Dentist"))
        #expect(text.contains("- All day: Birthday"))
        #expect(text.contains("- 10:00 buy milk"))
    }

    @Test func testSameEventInTwoCalendarsListedOnce() {
        let home = CalendarItem(title: "Standup", start: day(7, 11, 9, 5), end: day(7, 11, 9, 35), isAllDay: false, calendarName: "Home")
        let work = CalendarItem(title: "Standup", start: day(7, 11, 9, 5), end: day(7, 11, 9, 35), isAllDay: false, calendarName: "Work")
        let text = DailyNote.text(day: day(7, 11), events: [home, work], noteLines: [], calendar: calendar)
        #expect((text.components(separatedBy: "- 09:05 Standup").count - 1) == 1)
    }

    @Test func testSameTitleDifferentStartBothKept() {
        let text = DailyNote.text(day: day(7, 11),
                                  events: [event("Standup", day(7, 11, 9, 5)), event("Standup", day(7, 11, 14, 30))],
                                  noteLines: [], calendar: calendar)
        #expect(text.contains("- 09:05 Standup\n- 14:30 Standup"))
    }

    @Test func testSameStartDifferentTitleBothKept() {
        let text = DailyNote.text(day: day(7, 11),
                                  events: [event("Cover morning", day(7, 11, 9)), event("Cover Morning shift", day(7, 11, 9))],
                                  noteLines: [], calendar: calendar)
        #expect(text.contains("- 09:00 Cover morning\n"))
        #expect(text.contains("- 09:00 Cover Morning shift\n"))
    }

    @Test func testTextIsDeterministic() {
        let events = [event("Dentist", day(7, 11, 14, 30)), event("Standup", day(7, 11, 9, 5)), event("Standup", day(7, 11, 9, 5))]
        let first = DailyNote.text(day: day(7, 11), events: events, noteLines: ["- 10:00 buy milk"], calendar: calendar)
        let second = DailyNote.text(day: day(7, 11), events: events, noteLines: ["- 10:00 buy milk"], calendar: calendar)
        #expect(first == second)
    }

    @Test func testInboxLinesOnlyThatDay() {
        let inbox = "# Inbox\n\n- 07/11/2026 10:00 today one\n- 06/11/2026 23:59 yesterday\n- 07/11/2026 18:20 today two\nloose line\n"
        #expect(DailyNote.inboxLines(inbox, on: day(7, 11), calendar: calendar) == ["- 10:00 today one", "- 18:20 today two"])
    }

    @Test func testInboxLinesShowOriginalTextWithoutTriagedMark() {
        let inbox = "- 07/11/2026 10:00 today one [triaged]\n- 07/11/2026 10:05 today two\n"
        #expect(DailyNote.inboxLines(inbox, on: day(7, 11), calendar: calendar) == ["- 10:00 today one", "- 10:05 today two"])
    }

    @Test func testSecretLinesDropped() {
        let inbox = "- 07/11/2026 10:00 my password is hunter2\n- 07/11/2026 10:01 fine line\n"
        let lines = DailyNote.inboxLines(inbox, on: day(7, 11), calendar: calendar)
        #expect(lines == ["- 10:01 fine line"])
        let text = DailyNote.text(day: day(7, 11), events: [event("password is hunter2", day(7, 11, 9))],
                                  noteLines: ["- 10:00 my password is hunter2"], calendar: calendar)
        #expect(!text.contains("hunter2"))
    }

    @Test func testEmptyDayWritesShortNote() {
        let text = DailyNote.text(day: day(7, 11), events: [], noteLines: [], calendar: calendar)
        #expect((text.components(separatedBy: "Nothing recorded.").count - 1) == 2)
        #expect(DailyNote.write(day: day(7, 11), vaultRoot: root, enabled: true, events: [], calendar: calendar) == .written)
        #expect(FileManager.default.fileExists(atPath: dailyFile(day(7, 11)).path))
    }

    @Test func testWriteReadsInboxAndEvents() throws {
        let folder = root.appending(path: "Nissling")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Inbox\n\n- 07/11/2026 10:00 call mum\n".write(to: folder.appending(path: "Inbox.md"), atomically: true, encoding: .utf8)
        #expect(DailyNote.write(day: day(7, 11), vaultRoot: root, enabled: true,
                                       events: [event("Standup", day(7, 11, 9))], calendar: calendar) == .written)
        let body = try String(contentsOf: dailyFile(day(7, 11)), encoding: .utf8)
        #expect(body.contains("- 09:00 Standup"))
        #expect(body.contains("- 10:00 call mum"))
    }

    @Test func testNeverOverwrites() throws {
        let file = dailyFile(day(7, 11))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "my own edits".write(to: file, atomically: true, encoding: .utf8)
        #expect(DailyNote.write(day: day(7, 11), vaultRoot: root, enabled: true, events: [event("X", day(7, 11, 9))],
                                       calendar: calendar) == .exists)
        #expect(try String(contentsOf: file, encoding: .utf8) == "my own edits")
    }

    @Test func testOffWritesNothing() {
        #expect(DailyNote.write(day: day(7, 11), vaultRoot: root, enabled: false, events: [], calendar: calendar) == .off)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Nissling").path))
    }

    @Test func testCalendarUnavailableReply() {
        #expect(DailyNote.reply(for: .calendarUnavailable) == "Calendar isn't available. Allow access or turn off the Calendar switch, then try again.")
    }

    @Test func testNoVault() {
        #expect(DailyNote.write(day: day(7, 11), vaultRoot: nil, enabled: true, events: [], calendar: calendar) == .noVault)
    }

    @Test func testSlashDailyParses() {
        #expect(SlashCommand.parse("/daily") == .daily)
        #expect(SlashCommand.parse("/DAILY ") == .daily)
    }
}
