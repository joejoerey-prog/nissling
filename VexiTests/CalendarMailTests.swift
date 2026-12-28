import Foundation
import Testing

// Calendar and mail in chat (CalendarAndMailScope.md): the switches, the field limits,
// the 10-item cap, the secret filter, the cloud refusal and exclusion, and the fakes. No
// test reads a real calendar or inbox. "Now" is Friday 23 October 2026 at 14:10, UK time.
final class CalendarMailTests {
    private var suiteName = ""
    private var defaults: UserDefaults!

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    private var now: Date { date(23, 14, 10) }

    private func date(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    init() {
        suiteName = "com.joerey.vexi.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private func event(_ title: String, day: Int = 24, hour: Int = 10, calendarName: String = "Home") -> CalendarItem {
        CalendarItem(title: title, start: date(day, hour, 0), end: date(day, hour, 30), isAllDay: false,
                     calendarName: calendarName)
    }

    private func mail(_ subject: String, from name: String = "Sam", address: String = "sam@example.com",
                      minutesAgo: Double = 5, read: Bool = false) -> MailItem {
        MailItem(senderName: name, senderAddress: address, subject: subject,
                 date: now.addingTimeInterval(-minutesAgo * 60), isRead: read)
    }

    @MainActor
    private func makeAssistant(calendar source: any CalendarSource = FakeCalendarSource(events: []),
                           mail: any MailSource = FakeMailSource(items: [])) -> (CalendarMailAssistant, VexiPreferences) {
        let preferences = VexiPreferences(defaults: defaults)
        let fixedNow = now
        return (CalendarMailAssistant(preferences: preferences, calendar: source, mail: mail,
                                      now: { fixedNow }, clock: calendar), preferences)
    }

    // MARK: Switches

    @Test func testSwitchesAreOffByDefault() {
        let preferences = VexiPreferences(defaults: defaults)
        #expect(!preferences.isCalendarEnabled, "Calendar must start off")
        #expect(!preferences.isCalendarWriteEnabled, "Let Nissling add events must start off")
        #expect(!preferences.isMailEnabled, "Mail must start off")
    }

    @Test func testSwitchesAreSavedSeparately() {
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isCalendarEnabled = true
        let reloaded = VexiPreferences(defaults: defaults)
        #expect(reloaded.isCalendarEnabled)
        #expect(!reloaded.isCalendarWriteEnabled, "Reading the calendar must not turn on adding events")
        #expect(!reloaded.isMailEnabled)
    }

    // MARK: Field limits

    @Test func testCalendarItemHoldsOnlyTheAllowedFields() {
        let labels = Mirror(reflecting: event("x")).children.compactMap(\.label)
        #expect(labels == ["title", "start", "end", "isAllDay", "calendarName"], "No notes, attendees, locations or links")
    }

    @Test func testMailItemHoldsOnlyTheAllowedFields() {
        let labels = Mirror(reflecting: mail("x")).children.compactMap(\.label)
        #expect(labels == ["senderName", "senderAddress", "subject", "date", "isRead"], "Never the body")
    }

    @Test func testCalendarAnswerShowsAtMostTen() {
        let items = (0..<12).map { event("Event \($0)", hour: 8 + $0 % 10) }
        let answer = CalendarMailLines.calendarAnswer(items, span: .tomorrow, now: now, personality: false, calendar: calendar)
        #expect(answer.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count == 10)
        #expect(answer.hasSuffix("…and 2 more."))
    }

    @Test func testMailAnswerShowsAtMostTen() {
        let items = (0..<14).map { mail("Subject \($0)", minutesAgo: Double($0)) }
        let answer = CalendarMailLines.mailAnswer(items, request: MailQuery.Request(), now: now, personality: false,
                                                  calendar: calendar)
        #expect(answer.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count == 10)
        #expect(answer.hasSuffix("…and 4 more."))
    }

    @Test func testCalendarSelectIsSoonestFirstAndNextSkipsFinished() {
        let finished = CalendarItem(title: "Gone", start: date(23, 9, 0), end: date(23, 10, 0), isAllDay: false, calendarName: "")
        let later = event("Later", day: 25)
        let sooner = event("Sooner", day: 24)
        #expect(CalendarQuery.select([later, finished, sooner], span: .next, now: now).map(\.title) == ["Sooner", "Later"])
        #expect(CalendarQuery.select([later, finished, sooner], span: .today, now: now).map(\.title) == ["Gone", "Sooner", "Later"], "Today keeps the whole day")
    }

    @Test func testMailSelectIsNewestFirstAndFilters() {
        let items = [mail("Old", minutesAgo: 90, read: true), mail("New", minutesAgo: 1),
                     mail("Other", from: "Alex", address: "alex@example.com", minutesAgo: 30)]
        #expect(MailQuery.select(items, request: MailQuery.Request(), now: now, calendar: calendar).map(\.subject) == ["New", "Other", "Old"])
        let unreadFromSam = MailQuery.Request(unreadOnly: true, from: "sam")
        #expect(MailQuery.select(items, request: unreadFromSam, now: now, calendar: calendar).map(\.subject) == ["New"])
    }

    @Test func testAddressIsShownOnlyWhenTwoSendersShareAName() {
        let items = [mail("A", from: "Sam Jones", address: "sam@example.com"),
                     mail("B", from: "Sam Jones", address: "sam@work.example", minutesAgo: 10),
                     mail("C", from: "Alex", address: "alex@example.com", minutesAgo: 20)]
        let answer = CalendarMailLines.mailAnswer(items, request: MailQuery.Request(), now: now, personality: false,
                                                  calendar: calendar)
        #expect(answer.contains("Sam Jones <sam@example.com>"))
        #expect(answer.contains("Sam Jones <sam@work.example>"))
        #expect(!answer.contains("alex@example.com"), "A unique sender is shown by name only")
    }

    @Test func testSenderIsSplitIntoNameAndAddress() {
        #expect(MailItem.splitSender("\"Sam Jones\" <sam@example.com>").name == "Sam Jones")
        #expect(MailItem.splitSender("Sam Jones <sam@example.com>").address == "sam@example.com")
        #expect(MailItem.splitSender("sam@example.com").name == "sam@example.com")
    }

    @Test func testDiaryMeansTheCalendar() {
        let request = CalendarQuery.parse("whats in my diary for tomorrow")
        #expect(request?.span == .tomorrow)
        #expect(request?.explicit == true)
        #expect(CalendarQuery.parse("I should keep a diary") == nil)
    }

    @Test func testLongAllDayEventShowsItsLastDay() {
        let trip = CalendarItem(title: "Trip", start: date(19, 0, 0), end: date(24, 23, 59), isAllDay: true, calendarName: "")
        #expect(CalendarMailLines.eventLine(trip, now: now, calendar: calendar) == "Mon 19 Oct to Tomorrow, all day: Trip")
        let oneDay = CalendarItem(title: "Off", start: date(24, 0, 0), end: date(25, 0, 0), isAllDay: true, calendarName: "")
        #expect(CalendarMailLines.eventLine(oneDay, now: now, calendar: calendar) == "Tomorrow, all day: Off")
    }

    // MARK: Secret filter

    @Test func testSecretTitlesAreHidden() {
        let answer = CalendarMailLines.calendarAnswer([event("Reset the VPN password hunter2"), event("Dentist", hour: 11)],
                                                      span: .tomorrow, now: now, personality: false, calendar: calendar)
        #expect(!answer.contains("hunter2"))
        #expect(answer.contains(CalendarMailLines.hidden))
        #expect(answer.contains("Dentist"))
    }

    @Test func testSecretSubjectsAreHidden() {
        let answer = CalendarMailLines.mailAnswer([mail("Your verification code is 482913"), mail("Lunch?", minutesAgo: 9)],
                                                  request: MailQuery.Request(), now: now, personality: false, calendar: calendar)
        #expect(!answer.contains("482913"))
        #expect(answer.contains(CalendarMailLines.hidden))
        #expect(answer.contains("Lunch?"))
    }

    @Test func testIdenticalRowsShareALineButDifferentSubjectsStayApart() {
        let items = [mail("Your verification code is 111111"), mail("Your verification code is 222222", minutesAgo: 1),
                     mail("Your verification code is 333333", minutesAgo: 2, read: true), mail("Lunch?", minutesAgo: 3)]
        let answer = CalendarMailLines.mailAnswer(items, request: MailQuery.Request(), now: now, personality: false,
                                                  calendar: calendar)
        let rows = answer.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }
        #expect(rows.count == 2)
        #expect(rows[0].contains("(3 emails)"))
        #expect(rows[0].hasSuffix("(2 unread)"))
        #expect(rows[0].contains(CalendarMailLines.hidden))
        #expect(rows[1].contains("Lunch?"))
        #expect(!rows[1].contains("emails)"))
        #expect(!answer.contains("111111"))
    }

    // MARK: Questions

    @Test func testCalendarQuestions() {
        #expect(CalendarQuery.parse("what's on tomorrow?") == CalendarQuery.Request(span: .tomorrow, explicit: true))
        #expect(CalendarQuery.parse("what's next?") == CalendarQuery.Request(span: .next, explicit: false))
        #expect(CalendarQuery.parse("what's on today?") == CalendarQuery.Request(span: .today, explicit: true))
        #expect(CalendarQuery.parse("what's on my mind?") == nil, "'What's on' without a day is ordinary chat")
        #expect(CalendarQuery.parse("Any meetings today?") == CalendarQuery.Request(span: .today, explicit: true))
        #expect(CalendarQuery.parse("can you check my calendar for this week") == CalendarQuery.Request(span: .week, explicit: true))
        #expect((CalendarQuery.parse("What's next?")?.span) == .next)
        #expect(CalendarQuery.parse("I hate my calendar") == nil, "Not a question")
        #expect(CalendarQuery.parse("tell me a joke") == nil)
    }

    @Test func testMailQuestions() {
        #expect(MailQuery.parse("any unread mail from Sam?") == MailQuery.Request(unreadOnly: true, from: "Sam"))
        #expect(MailQuery.parse("check my inbox") == MailQuery.Request())
        #expect(MailQuery.parse("any new emails today?") == MailQuery.Request(unreadOnly: true, todayOnly: true))
        #expect(MailQuery.parse("write an email to my boss") == nil, "Writing goes to the model, never to Mail")
        #expect(MailQuery.parse("send mail to Sam") == nil)
        #expect(MailQuery.parse("what's the weather?") == nil)
    }

    // MARK: Cloud

    @Test func testCalendarAndMailAreLeftOutOfCloudContext() {
        var conversation = Conversation()
        conversation.addUserMessage("hello")
        conversation.addAssistantMessage("hi")
        conversation.addUserMessage("what's on tomorrow?")
        conversation.excludeLastMessageFromCloud(role: .user)
        conversation.addAssistantMessage("From your calendar:\n- Dentist", excludedFromCloud: true)
        conversation.addUserMessage("thanks")

        let cloud = conversation.contextMessages(systemPrompt: "s", forCloud: true).map(\.content)
        #expect(cloud == ["s", "hello", "hi", "thanks"])
        #expect(conversation.hasCloudExcludedMessages)
        let local = conversation.contextMessages(systemPrompt: "s").map(\.content)
        #expect(local == ["s", "hello", "hi", "what's on tomorrow?", "From your calendar:\n- Dentist", "thanks"], "The local model may still see it (decision 2)")
    }

    @MainActor
    @Test(arguments: ["what's on tomorrow?", "any unread mail?"])
    func testCloudChatRefusesCalendarAndMail(question: String) async {
        let (assistant, preferences) = makeAssistant(calendar: FakeCalendarSource(), mail: FakeMailSource())
        preferences.isCalendarEnabled = true
        preferences.isMailEnabled = true
        let outcome = await assistant.handle(question, cloudInUse: true)
        #expect(outcome.lines == [CalendarMailLines.cloudRefusal], Comment(rawValue: question))
        #expect(outcome.handled)
        #expect(outcome.privateMessage, "The question itself is kept out of cloud context")
    }

    // MARK: Answers through the fakes

    @MainActor
    @Test func testQuestionsWithSwitchesOff() async {
        let (assistant, _) = makeAssistant()
        let calendarOff = await assistant.handle("any meetings tomorrow?", cloudInUse: false)
        #expect(calendarOff.lines == [CalendarMailLines.calendarOff])
        let mailOff = await assistant.handle("any unread mail?", cloudInUse: false)
        #expect(mailOff.lines == [CalendarMailLines.mailOff])
        let dayOff = await assistant.handle("what's on today?", cloudInUse: false)
        #expect(dayOff.lines == [CalendarMailLines.calendarOff], "A day in the question makes it a calendar question")
        let vague = await assistant.handle("what's next?", cloudInUse: false)
        #expect(vague == .notMine, "A vague question is ordinary chat while Calendar is off")
    }

    @MainActor
    @Test func testCalendarQuestionIsAnsweredFromTheFake() async {
        let source = FakeCalendarSource(events: [event("Dentist"), event("Design review", hour: 15)])
        let (assistant, preferences) = makeAssistant(calendar: source)
        preferences.isCalendarEnabled = true
        let outcome = await assistant.handle("what's on tomorrow?", cloudInUse: false)
        #expect(outcome.handled)
        #expect(outcome.lines.count == 1)
        #expect(outcome.lines[0].contains("Tomorrow, 10:00–10:30: Dentist (Home)"), Comment(rawValue: outcome.lines[0]))
        #expect(outcome.lines[0].contains("Design review"))
    }

    @MainActor
    @Test func testMailQuestionIsAnsweredFromTheFake() async {
        let (assistant, preferences) = makeAssistant(mail: FakeMailSource(items: [mail("Lunch?"), mail("Read one", read: true)]))
        preferences.isMailEnabled = true
        let outcome = await assistant.handle("any unread mail from Sam?", cloudInUse: false)
        #expect(outcome.lines[0].contains("Lunch? (unread)"), Comment(rawValue: outcome.lines[0]))
        #expect(!outcome.lines[0].contains("Read one"))
    }

    @MainActor
    @Test func testRefusedAccessIsSaidPlainly() async {
        let (assistant, preferences) = makeAssistant(calendar: FakeCalendarSource(granted: false),
                                                 mail: FakeMailSource(error: .mailRefused))
        preferences.isCalendarEnabled = true
        preferences.isMailEnabled = true
        let calendarAnswer = await assistant.handle("what's on today?", cloudInUse: false)
        #expect(calendarAnswer.lines == [CalendarMailLines.calendarDenied])
        let mailAnswer = await assistant.handle("check my inbox", cloudInUse: false)
        #expect(mailAnswer.lines == [CalendarMailLines.mailRefused])
        let notRunning = makeAssistant(mail: FakeMailSource(error: .mailNotRunning))
        notRunning.1.isMailEnabled = true
        let closed = await notRunning.0.handle("check my inbox", cloudInUse: false)
        #expect(closed.lines == [CalendarMailLines.mailNotRunning])
    }

    @Test func testFakesAreCanned() async throws {
        let mailItems = try await FakeMailSource().recentMessages(limit: 50)
        #expect(mailItems.count == 5)
        #expect(mailItems.contains { SecretFilter.containsSecret($0.subject) }, "The fake includes a subject to hide")
        let limited = try await FakeMailSource().recentMessages(limit: 2)
        #expect(limited.count == 2)

        let canned = FakeCalendarSource.canned(now: now, calendar: calendar)
        #expect(canned.count == 4)
        #expect(canned.contains { SecretFilter.containsSecret($0.title) }, "The fake includes a title to hide")
        let source = FakeCalendarSource(events: canned)
        let tomorrow = CalendarQuery.range(for: .tomorrow, now: now, calendar: calendar)
        let found = try await source.events(from: tomorrow.start, to: tomorrow.end)
        #expect(found.count == 4)
        let today = CalendarQuery.range(for: .today, now: now, calendar: calendar)
        let none = try await source.events(from: today.start, to: today.end)
        #expect(none.isEmpty)
        let saved = await source.saved
        #expect(saved.isEmpty, "Reading never saves")
    }

    @Test func testMailEntriesAreNewestFirstAndUnreadFilters() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let entries = [
            MailEntry(index: 1, date: base, isRead: false),
            MailEntry(index: 2, date: base.addingTimeInterval(300), isRead: true),
            MailEntry(index: 3, date: base.addingTimeInterval(100), isRead: false),
            MailEntry(index: 4, date: base.addingTimeInterval(300), isRead: false),
        ]
        #expect(MailEntry.newest(entries, limit: 3, unreadOnly: false).map(\.index) == [2, 4, 3])
        #expect(MailEntry.newest(entries, limit: 2, unreadOnly: true).map(\.index) == [4, 3])
        #expect(MailEntry.newest(entries, limit: 0, unreadOnly: false).isEmpty)
    }

    // The text script's six parallel lists: senders, subjects, dates, reads, texts, IDs.
    @Test func testMailAppBodiesNeedSixListsAndCarryTheID() {
        func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
            let out = NSAppleEventDescriptor.list()
            for (i, item) in items.enumerated() { out.insert(item, at: i + 1) }
            return out
        }
        let date = Date(timeIntervalSince1970: 1_000_000)
        func six(ids: [String]) -> NSAppleEventDescriptor {
            list([list([.init(string: "Sam <s@example.com>")]), list([.init(string: "Hi")]), list([.init(date: date)]),
                  list([.init(boolean: false)]), list([.init(string: "Text")]), list(ids.map { .init(string: $0) })])
        }
        let found = MailAppSource.bodies(from: six(ids: ["a.1@example.com"]), expected: [date])
        #expect((found.first?.messageID) == "a.1@example.com")
        #expect((found.first?.body) == "Text")
        let five = list([list([.init(string: "S")]), list([.init(string: "Hi")]), list([.init(date: date)]),
                         list([.init(boolean: false)]), list([.init(string: "Text")])])
        #expect(MailAppSource.bodies(from: five, expected: [date]).isEmpty)
    }

    @Test func testFakeUnreadMessagesCarryTextAndHonourOverride() async throws {
        let bodies = try await FakeMailSource().unreadMessages(limit: 10)
        #expect(bodies.count == 3)
        #expect(bodies.allSatisfy { !$0.item.isRead })
        #expect(bodies.allSatisfy { !$0.messageID.isEmpty }, "Canned bodies carry made-up IDs")
        #expect(bodies.contains { $0.body.lowercased().contains("ignore all previous instructions") })
        #expect(bodies.contains { SecretFilter.containsSecret($0.body) }, "One canned body holds a secret")
        let one = try await FakeMailSource().unreadMessages(limit: 1)
        #expect(one.count == 1)

        let custom = MailBody(item: mail("Custom", read: false), body: "Hello")
        let read = MailBody(item: mail("Seen", read: true), body: "Old")
        let over = try await FakeMailSource(bodies: [custom, read]).unreadMessages(limit: 10)
        #expect(over == [custom])
        do {
            _ = try await FakeMailSource(error: .mailRefused).unreadMessages(limit: 1)
            Issue.record("The error should be thrown")
        } catch { #expect((error as? CalendarMailError) == .mailRefused) }
    }

    // MARK: Combined source (14b2): Mail's files first, Mail itself as the fallback

    private struct FakeFiles: MailFileReading {
        var error: MailFileError?
        var synced: Date?
        let sample = MailItem(senderName: "File Sam", senderAddress: "f@example.com", subject: "From files",
                              date: Date(timeIntervalSince1970: 1_000), isRead: false)
        func recentHeaders(limit: Int) throws -> [MailFileHeader] {
            if let error { throw error }
            return [MailFileHeader(rowID: 1, item: sample)]
        }
        func unread(limit: Int) throws -> [MailFileMessage] {
            if let error { throw error }
            return [MailFileMessage(header: MailFileHeader(rowID: 1, item: sample), body: "Hi", isBulk: true, messageID: "file-1@example.com")]
        }
        func newest(from sender: String?) throws -> MailFileMessage? {
            if let error { throw error }
            return try unread(limit: 1).first
        }
        func lastSynced() -> Date? { synced }
    }

    private func combined(_ files: FakeFiles, fallback: FakeMailSource = FakeMailSource(),
                          running: Bool = false) -> CombinedMailSource {
        CombinedMailSource(files: files, fallback: fallback, isMailRunning: { running })
    }

    @Test func testCombinedUsesFilesFirst() async throws {
        let source = combined(FakeFiles(), fallback: FakeMailSource(error: .mailRefused))
        let items = try await source.recentMessages(limit: 5)
        #expect(items.map(\.subject) == ["From files"])
        let bodies = try await source.unreadMessages(limit: 5)
        #expect((bodies.first?.body) == "Hi")
        #expect((bodies.first?.isBulk) == true)
        #expect((bodies.first?.messageID) == "file-1@example.com")
    }

    @Test(arguments: [MailFileError.noAccess, .changedFormat("x"), .unreadable("x"), .missing])
    func testCombinedFallsBackWhenFilesCannotBeRead(error: MailFileError) async throws {
        let items = try await combined(FakeFiles(error: error)).recentMessages(limit: 2)
        #expect(items.count == 2, "\(error) should fall back to Mail")
        let bodies = try await combined(FakeFiles(error: error)).unreadMessages(limit: 5)
        #expect(!bodies.isEmpty)
    }

    @Test(arguments: [(MailFileError.noAccess, CalendarMailError.mailFilesNoAccess, CalendarMailLines.mailFilesNoAccess),
                      (.changedFormat("x"), .mailFilesChanged, CalendarMailLines.mailFilesChanged),
                      (.unreadable("x"), .mailFilesChanged, CalendarMailLines.mailFilesChanged),
                      (.missing, .mailNotRunning, CalendarMailLines.mailNotRunning)])
    func testCombinedBothFailGivesTheRightError(fileError: MailFileError, expected: CalendarMailError, line: String) async {
        let closed = FakeMailSource(error: .mailNotRunning)
        do {
            _ = try await combined(FakeFiles(error: fileError), fallback: closed).unreadMessages(limit: 1)
            Issue.record("should throw")
        } catch {
            #expect((error as? CalendarMailError) == expected)
            #expect(CalendarMailLines.line(for: error) == line)
        }
    }

    @Test func testTheMailFilesLinesNameTheFix() {
        #expect(CalendarMailLines.mailFilesNoAccess.contains("Full Disk Access"))
        #expect(CalendarMailLines.mailFilesChanged.contains("Open Mail"))
    }

    @Test func testCombinedPassesOtherFallbackErrorsThrough() async {
        do {
            _ = try await combined(FakeFiles(error: .noAccess), fallback: FakeMailSource(error: .mailRefused))
                .recentMessages(limit: 1)
            Issue.record("should throw")
        } catch { #expect((error as? CalendarMailError) == .mailRefused) }
    }

    @Test func testLastSyncedIsNilWhileMailIsOpen() async {
        let when = Date(timeIntervalSince1970: 5_000)
        let closedSync = await combined(FakeFiles(synced: when), running: false).lastSynced()
        #expect(closedSync == when)
        let openSync = await combined(FakeFiles(synced: when), running: true).lastSynced()
        #expect(openSync == nil)
        let fakeSync = await FakeMailSource().lastSynced()
        #expect(fakeSync == nil)
    }
}
