import Foundation
import Testing

// Milestone 7c: the reminder parser, the list and the fixed lines, on a fixed clock in UK
// time. "Now" is Friday 23 October 2026 at 14:10.
struct ReminderTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    private var now: Date { date(23, 14, 10) }

    private func date(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func parse(_ text: String) -> ReminderParser.Outcome {
        ReminderParser.parse(text, now: now, calendar: calendar)
    }

    private func assertSet(_ text: String, _ due: Date, _ body: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(parse(text) == .set(due: due, text: body), Comment(rawValue: text), sourceLocation: sourceLocation)
    }

    @Test func testDelays() {
        assertSet("remind me in 20 minutes to check the oven", now.addingTimeInterval(20 * 60), "check the oven")
        assertSet("Remind me in an hour to stretch", now.addingTimeInterval(3600), "stretch")
        assertSet("remind me in half an hour to ring Mum", now.addingTimeInterval(1800), "ring Mum")
        assertSet("remind me in an hour and a half to leave", now.addingTimeInterval(5400), "leave")
        assertSet("remind me in 2 and a half hours to eat", now.addingTimeInterval(9000), "eat")
        assertSet("remind me in 1 hour and 15 minutes to stop", now.addingTimeInterval(4500), "stop")
        assertSet("remind me in forty-five minutes to move", now.addingTimeInterval(2700), "move")
        assertSet("remind me in 2 days to pay the gas bill", now.addingTimeInterval(2 * 86_400), "pay the gas bill")
    }

    @Test func testClockTimesToday() {
        assertSet("remind me at 3pm to call Sam", date(23, 15, 0), "call Sam")
        assertSet("remind me at 15:30 to call Sam", date(23, 15, 30), "call Sam")
        assertSet("remind me at 4.45 pm to go", date(23, 16, 45), "go")
        assertSet("remind me at half past four to call Sam", date(23, 16, 30), "call Sam")
        assertSet("remind me at quarter to five to call Sam", date(23, 16, 45), "call Sam")
        assertSet("remind me at 3 to call Sam", date(23, 15, 0), "call Sam")
        assertSet("remind me at midnight to sleep", date(24, 0, 0), "sleep")
    }

    @Test func testAPastTimeRollsToTomorrow() {
        assertSet("remind me at 9am to start", date(24, 9, 0), "start")
        assertSet("remind me at noon to eat", date(24, 12, 0), "eat")
        assertSet("remind me at 14:00 to call Sam", date(24, 14, 0), "call Sam")
        assertSet("remind me at 2 to call Sam", date(24, 14, 0), "call Sam")
    }

    @Test func testDaysAndTheTimeAfterTheText() {
        assertSet("remind me tomorrow at 9 to send the report", date(24, 9, 0), "send the report")
        assertSet("remind me on Friday at 10am to pay rent", date(30, 10, 0), "pay rent")
        assertSet("remind me on monday at 2pm to book it", date(26, 14, 0), "book it")
        assertSet("remind me on Friday at 5pm to leave", date(23, 17, 0), "leave")
        assertSet("remind me on Saturday at 10am to shop", date(24, 10, 0), "shop")
        assertSet("remind me on Friday at 9am to leave", date(30, 9, 0), "leave")
        assertSet("remind me to call Sam at 3pm", date(23, 15, 0), "call Sam")
        assertSet("remind me to look at the draft in 10 minutes", now.addingTimeInterval(600), "look at the draft")
        assertSet("remind me to send it at 9 tomorrow", date(24, 9, 0), "send it")
        assertSet("Nissling, please remind me to water the plants in 2 hours.", now.addingTimeInterval(7200), "water the plants")
        assertSet("can you remind me at 6pm to cook please", date(23, 18, 0), "cook")
    }

    @Test func testUnreadableRequestsAreAskedNotGuessed() {
        #expect(parse("remind me to call Sam") == .unclear(ReminderParser.askWhen))
        #expect(parse("remind me in a bit to call Sam") == .unclear(ReminderParser.askWhen))
        #expect(parse("remind me at teatime to call Sam") == .unclear(ReminderParser.askWhen))
        #expect(parse("remind me tomorrow to call Sam") == .unclear(ReminderParser.askWhatTime))
        #expect(parse("remind me in 10 minutes") == .unclear(ReminderParser.askWhat))
    }

    @Test func testRefusals() {
        #expect(parse("remind me in 31 days to renew") == .refused(ReminderParser.tooFar))
        #expect(parse("remind me today at 9am to start") == .refused(ReminderParser.pastTime))
        #expect(parse("remind me in 5 minutes to log in with password: hunter22secret") == .refused(ReminderParser.secret))
        let long = String(repeating: "a", count: 201)
        #expect(parse("remind me in 5 minutes to \(long)") == .refused(ReminderParser.tooLong))
    }

    @Test func testTheRemindersListIsRecognised() {
        #expect(parse("What are my reminders?") == .list)
    }

    @Test(arguments: ["remind me what I did yesterday", "what did I do at 3pm?", "can you remind me how this works",
                     "hello", "I need to remember to call Sam"])
    func testMessagesThatMentionRemindingAreNotReminders(text: String) {
        #expect(parse(text) == .notReminder, Comment(rawValue: text))
    }

    @Test func testTimesAreSaidBackExactly() {
        #expect(ReminderParser.describe(date(23, 15, 30), now: now, calendar: calendar) == "15:30 today")
        #expect(ReminderParser.describe(date(24, 9, 0), now: now, calendar: calendar) == "09:00 tomorrow")
        #expect(ReminderParser.describe(date(31, 10, 0), now: now, calendar: calendar) == "10:00 on Saturday 31 October")
    }

    @Test func testTheListIsSoonestFirstWithALimit() {
        var list = ReminderList()
        let later = Reminder(id: UUID(), due: date(24, 9, 0), text: "later")
        let sooner = Reminder(id: UUID(), due: date(23, 15, 0), text: "sooner")
        let addedLater = list.add(later)
        #expect(addedLater)
        let addedSooner = list.add(sooner)
        #expect(addedSooner)
        #expect(list.upcoming.map(\.text) == ["sooner", "later"])
        #expect(list.firstDue(now: now) == nil)
        #expect((list.firstDue(now: date(23, 15, 0))?.text) == "sooner")
        list.snooze(sooner.id, until: date(24, 10, 0))
        #expect(list.upcoming.map(\.text) == ["later", "sooner"])
        list.remove(later.id)
        #expect(list.upcoming.map(\.text) == ["sooner"])
        list.removeAll()
        for index in 0..<ReminderList.maxCount {
            let added = list.add(Reminder(id: UUID(), due: now, text: "\(index)"))
            #expect(added)
        }
        let ok1 = !list.add(Reminder(id: UUID(), due: now, text: "one too many"))
        #expect(ok1)
    }

    @Test func testTheListSurvivesSavingAndLoading() throws {
        var list = ReminderList()
        list.add(Reminder(id: UUID(), due: date(24, 9, 0), text: "call Sam"))
        let decoded = try JSONDecoder().decode(ReminderList.self, from: JSONEncoder().encode(list))
        #expect(decoded == list)
    }

    @MainActor
    @Test func testTheStoreSavesToItsFileAndSnoozes() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "VexiReminderTests-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = Reminders(fileURL: file)
        let reminder = try #require(store.add(due: now.addingTimeInterval(60), text: "call Sam", now: now))
        #expect(Reminders(fileURL: file).upcoming == [reminder], "Reminders must survive a relaunch")
        store.snooze(reminder.id, now: now)
        #expect((store.upcoming.first?.due) == now.addingTimeInterval(Reminders.Timing.standard.snooze))
        store.done(reminder.id)
        #expect(Reminders(fileURL: file).upcoming.isEmpty)
    }

    @MainActor
    @Test func testADamagedFileIsMovedAsideAndNeverOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "VexiReminderTests-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "reminders.json")
        let damaged = Data("not json {".utf8)
        try damaged.write(to: file)

        let store = Reminders(fileURL: file)
        #expect(store.upcoming.isEmpty)
        #expect((try? Data(contentsOf: file)) != damaged, "The damaged bytes must leave the original path")
        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("reminders-damaged-") && $0.pathExtension == "json" }
        #expect(try copies.map { try Data(contentsOf: $0) } == [damaged], "The damaged bytes must be kept under a new name")

        let reminder = try #require(store.add(due: now.addingTimeInterval(60), text: "call Sam", now: now))
        #expect(Reminders(fileURL: file).upcoming == [reminder])
        #expect(try copies.map { try Data(contentsOf: $0) } == [damaged], "Adding a reminder must not destroy the damaged copy")
    }

    @MainActor
    @Test func testADueReminderIsOfferedAndMarkedLateWhenMissed() {
        let store = Reminders(fileURL: nil)
        var offered: [(String, Bool)] = []
        store.onDue = { reminder, late in offered.append((reminder.text, late)) }
        _ = store.add(due: now.addingTimeInterval(60), text: "call Sam", now: now)
        store.deliver(now: now)
        #expect(offered.isEmpty, "Nothing before it's due")
        store.deliver(now: now.addingTimeInterval(61))
        store.deliver(now: now.addingTimeInterval(60 + 121))
        #expect(offered.map(\.0) == ["call Sam", "call Sam"], "It stays due until Done or Snooze")
        #expect(offered.map(\.1) == [false, true])
    }

    @Test func testFixedLines() {
        #expect(ReminderLines.confirmation(text: "call Sam", when: "15:30 today", personality: false) == "Reminder set for 15:30 today: call Sam.")
        #expect(ReminderLines.confirmation(text: "call Sam", when: "15:30 today", personality: true)
            .hasPrefix("Fine. 15:30 today: call Sam."))
        #expect(ReminderLines.due(text: "call Sam", dueAt: now, late: false, personality: false, jab: 0) == "\u{23F0} call Sam")
        #expect(ReminderLines.due(text: "call Sam", dueAt: date(23, 15, 30), late: true, personality: true, jab: 2,
                                         calendar: calendar) == "\u{23F0} Missed at 15:30: call Sam")
        #expect(ReminderLines.due(text: "call Sam", dueAt: now, late: false, personality: true, jab: 1)
            .hasSuffix("call Sam"))
        #expect(ReminderLines.list([], now: now, personality: false) == "You have no reminders.")
    }
}
