import Foundation
import Testing

struct InboxTriageTests {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 10))! }

    private func plan(_ inbox: String, existing: Set<String> = []) -> [InboxTriage.Item] {
        InboxTriage.plan(inbox: inbox, existingNames: existing, now: now, calendar: calendar)
    }

    @Test func testReminderLineAndNoteLine() {
        let items = plan("""
            # Inbox

            - 07/11/2026 09:00 remind me at 3pm to call Sam
            - 07/11/2026 09:05 Buy more coffee beans, please! Today

            """)
        #expect(items.map(\.lineIndex) == [2, 3])
        #expect(items[0].action == .reminder(due: calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 15))!,
                                                  text: "call Sam"))
        #expect(items[1].action == .note(
            fileName: "07-11-2026-buy-more-coffee-beans-please.md",
            body: "# Buy more coffee beans, please!\n\nBuy more coffee beans, please! Today\n\nFrom Inbox.md, 07/11/2026 09:05.\n"))
    }

    @Test func testDoneHeaderAndBlankIgnored() {
        #expect(plan("# Inbox\n\n- 07/11/2026 09:00 old thing [triaged]\n   \nplain text\n").isEmpty)
    }

    @Test func testSecretLineSkippedAndNotMarked() {
        let inbox = "- 07/11/2026 09:00 my password is hunter2\n- 07/11/2026 09:01 fine note\n"
        let items = plan(inbox)
        #expect(items.map(\.lineIndex) == [1])
        let after = InboxTriage.marked(inbox: inbox, lineIndexes: Set(items.map(\.lineIndex)))
        #expect(after == "- 07/11/2026 09:00 my password is hunter2\n- 07/11/2026 09:01 fine note [triaged]\n")
    }

    @Test func testCapOf20() {
        let inbox = (1...25).map { "- 07/11/2026 09:00 item \($0)" }.joined(separator: "\n")
        let items = plan(inbox)
        #expect(items.count == InboxTriage.maxPerRun)
        #expect(items.map(\.lineIndex) == Array(0..<20))
        let after = InboxTriage.marked(inbox: inbox, lineIndexes: Set(items.map(\.lineIndex)))
        #expect(plan(after).map(\.lineIndex) == Array(20..<25))
    }

    @Test func testFileNameSanitisingAndClashNumbering() {
        let inbox = """
            - 07/11/2026 09:00 Hello, World! (a/b) c.d
            - 07/11/2026 09:01 hello world a/b c.d
            - 07/11/2026 09:02 HELLO world (a/b) c.d.
            - 07/11/2026 09:03 !!! ???
            - 07/11/2026 09:04 one two three four five six
            """
        let items = plan(inbox, existing: ["07-11-2026-hello-world-ab-cd.md"])
        let names = items.compactMap { item -> String? in
            if case .note(let name, _) = item.action { return name }
            return nil
        }
        #expect(names == ["07-11-2026-hello-world-ab-cd-2.md", "07-11-2026-hello-world-ab-cd-3.md",
                                "07-11-2026-hello-world-ab-cd-4.md", "07-11-2026-note.md", "07-11-2026-one-two-three-four-five.md"])
    }

    @Test func testMarkOnlyGivenIndexesNoDoubleMarkKeepsBytes() {
        let inbox = "# Inbox\n\n- 07/11/2026 09:00 a\n- 07/11/2026 09:01 b\n- 07/11/2026 09:02 c [triaged]"
        let once = InboxTriage.marked(inbox: inbox, lineIndexes: [3, 4])
        #expect(once == "# Inbox\n\n- 07/11/2026 09:00 a\n- 07/11/2026 09:01 b [triaged]\n- 07/11/2026 09:02 c [triaged]")
        #expect(InboxTriage.marked(inbox: once, lineIndexes: [3, 4]) == once)
        #expect(InboxTriage.marked(inbox: inbox + "\n", lineIndexes: []) == (inbox + "\n"))
    }

    @Test func testNilLimitHasNoCap() {
        let inbox = (1...25).map { "- 07/11/2026 09:00 item \($0)" }.joined(separator: "\n")
        #expect(InboxTriage.plan(inbox: inbox, now: now, calendar: calendar, limit: nil).count == 25)
    }

    @Test func testRelativeTimeCountsFromLineStamp() {
        let later = calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 9))!
        let items = InboxTriage.plan(inbox: "- 07/11/2026 09:00 remind me in 30 minutes to call Sam\n", now: later, calendar: calendar)
        #expect((items.first?.action) == .reminder(due: calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 9, minute: 30))!,
                                                      text: "call Sam"))
    }

    @Test func testCRLFFile() {
        let inbox = "# Inbox\r\n\r\n- 07/11/2026 09:01 an idea\r\n- 07/11/2026 09:02 another\r\n"
        let items = plan(inbox)
        #expect(items.map(\.lineIndex) == [2, 3])
        guard case .note(let name, let body) = items[0].action else { Issue.record("expected a note"); return }
        #expect(name == "07-11-2026-an-idea.md")
        #expect(!body.contains("\r"))
        let after = InboxTriage.marked(inbox: inbox, lineIndexes: [2, 3])
        #expect(after == "# Inbox\r\n\r\n- 07/11/2026 09:01 an idea [triaged]\r\n- 07/11/2026 09:02 another [triaged]\r\n")
        #expect(plan(after).isEmpty)
    }

    @Test func testHeadingDropsHashAndBracketsBodyKeepsText() {
        let items = plan("- 07/11/2026 09:00 note: #todo [[Project]] fix\n")
        #expect((items.first?.action) == .note(
            fileName: "07-11-2026-note-todo-project-fix.md",
            body: "# note: todo Project fix\n\nnote: #todo [[Project]] fix\n\nFrom Inbox.md, 07/11/2026 09:00.\n"))
    }

    @Test func testSecondRunCreatesNothing() {
        let inbox = "# Inbox\n\n- 07/11/2026 09:00 remind me at 3pm to call Sam\n- 07/11/2026 09:01 an idea\n- 07/11/2026 09:02 api key abc\n"
        let first = plan(inbox)
        #expect(first.count == 2)
        let after = InboxTriage.marked(inbox: inbox, lineIndexes: Set(first.map(\.lineIndex)))
        #expect(plan(after).isEmpty)
    }
}
