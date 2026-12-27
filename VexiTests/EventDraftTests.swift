import Foundation
import Testing

// Calendar writing: requests become drafts, nothing is saved without a "yes", each event
// needs its own yes, and the cloud never sees any of it. The fake calendar records saves.
// "Now" is Friday 23 October 2026 at 14:10, UK time.
final class EventDraftTests {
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

    private func parse(_ text: String) -> EventRequestParser.Outcome {
        EventRequestParser.parse(text, now: now, calendar: calendar)
    }

    private var draft: EventDraft {
        EventDraft(title: "Lunch with Sam", start: date(30, 13, 0))
    }

    private func reply(_ text: String) -> EventRequestParser.Reply {
        EventRequestParser.reply(to: text, draft: draft, now: now, calendar: calendar)
    }

    @MainActor
    private func makeAssistant(_ source: FakeCalendarSource, writeOn: Bool = true) -> (CalendarMailAssistant, VexiPreferences) {
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isCalendarWriteEnabled = writeOn
        let fixedNow = now
        return (CalendarMailAssistant(preferences: preferences, calendar: source, mail: FakeMailSource(items: []),
                                      now: { fixedNow }, clock: calendar), preferences)
    }

    // MARK: Reading requests

    @Test func testRequestBecomesADraftWithTheDefaults() {
        #expect(parse("add lunch with Sam on Friday at 1pm") == .parsed(.init(title: "Lunch with Sam", start: date(30, 13, 0))))
    }

    @Test func testRequestWithLengthAndCalendar() {
        #expect(parse("schedule dentist tomorrow at 9:30 for 30 minutes in my Work calendar") == .parsed(.init(title: "Dentist", start: date(24, 9, 30), duration: 1800, calendarName: "Work")))
    }

    @Test func testRequestWithADate() {
        #expect(parse("Add an event called Team sync on 3 November at 10am") == .parsed(.init(title: "Team sync", start: date(3, 10, 0, month: 11))))
    }

    @Test func testLocationAndNoteOnlyWhenGiven() {
        #expect(parse("add lunch tomorrow at 1pm location: The Crown note: bring cards") == .parsed(.init(title: "Lunch", start: date(24, 13, 0), location: "The Crown", note: "Bring cards")))
    }

    @Test func testNotARequest() {
        #expect(parse("add milk to the list") == .notRequest)
        #expect(parse("what's on tomorrow?") == .notRequest)
        #expect(parse("remind me at 3pm to call Sam") == .notRequest)
        #expect(parse("put the kettle on at 6pm") == .notRequest)
        #expect(parse("book a table for 7pm") == .notRequest)
    }

    @Test func testUnclearRequestsAreAskedAbout() {
        #expect(parse("add a meeting with Sam") == .unclear(EventRequestParser.askWhen))
        #expect(parse("add Sam's birthday on Saturday") == .unclear(EventRequestParser.askWhatTime))
    }

    @Test func testRefusedRequests() {
        #expect(parse("add login password hunter2 tomorrow at 9") == .refused(EventRequestParser.secret))
        #expect(parse("add standup today at 9am") == .refused(EventRequestParser.pastTime))
        #expect(parse("add marathon tomorrow at 9 for 30 hours") == .refused(EventRequestParser.badDuration))
    }

    // MARK: Replies to a draft

    @Test func testReplies() {
        #expect(reply("yes") == .confirm)
        #expect(reply("Yes please.") == .confirm)
        #expect(reply("save it") == .confirm)
        #expect(reply("no") == .cancel)
        #expect(reply("make it 3pm") == .change(.init(start: date(30, 15, 0))), "A clock alone keeps the draft's day")
        #expect(reply("for 2 hours") == .change(.init(duration: 7200)))
        #expect(reply("call it Brunch") == .change(.init(title: "Brunch")))
        #expect(reply("put it in my Work calendar") == .change(.init(calendarName: "Work")))
        #expect(reply("what's the weather?") == .other)
    }

    // MARK: Draft, confirm, save

    @MainActor
    @Test func testDraftThenYesSavesOnce() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)

        let drafted = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)
        #expect(drafted.handled)
        #expect(drafted.privateMessage)
        #expect(drafted.lines[0].lowercased().contains("not saved"), Comment(rawValue: drafted.lines[0]))
        #expect(drafted.lines[0].contains("Calendar: Home (your default"), Comment(rawValue: drafted.lines[0]))
        var saved = await source.saved
        #expect(saved.isEmpty, "The request alone must save nothing")
        #expect(assistant.pendingDraft != nil)

        let confirmed = await assistant.handleDraftReply("yes")
        #expect(confirmed.handled)
        #expect(confirmed.lines[0].hasPrefix("Saved:"), Comment(rawValue: confirmed.lines[0]))
        #expect(confirmed.lines[0].contains("in Home"))
        saved = await source.saved
        #expect(saved == [EventDraft(title: "Lunch with Sam", start: date(30, 13, 0))])
        #expect(assistant.pendingDraft == nil)

        // Each event needs its own yes: a second "yes" saves nothing more.
        let again = await assistant.handleDraftReply("yes")
        #expect(again == .notMine)
        saved = await source.saved
        #expect(saved.count == 1)
    }

    @MainActor
    @Test func testAnyOtherReplyDropsTheDraftAndSavesNothing() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)
        _ = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)

        let other = await assistant.handleDraftReply("what's the weather in Leeds?")
        #expect(!other.handled, "The message carries on to the rest of the chat")
        #expect(other.lines == [EventDraftLines.dropped])
        #expect(assistant.pendingDraft == nil)
        let late = await assistant.handleDraftReply("yes")
        #expect(late == .notMine)
        let saved = await source.saved
        #expect(saved.isEmpty)
    }

    @MainActor
    @Test func testNoCancelsTheDraft() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)
        _ = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)
        let cancelled = await assistant.handleDraftReply("no")
        #expect(cancelled.handled)
        #expect(cancelled.lines == [EventDraftLines.dropped])
        let saved = await source.saved
        #expect(saved.isEmpty)
    }

    @MainActor
    @Test func testChangeUpdatesTheDraftWithoutSaving() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)
        _ = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)

        let changed = await assistant.handleDraftReply("make it 3pm in my Work calendar")
        #expect(changed.handled)
        #expect(changed.lines[0].contains("15:00–16:00"), Comment(rawValue: changed.lines[0]))
        #expect(changed.lines[0].contains("Calendar: Work"), Comment(rawValue: changed.lines[0]))
        var saved = await source.saved
        #expect(saved.isEmpty, "A change is a new draft, not a save")

        _ = await assistant.handleDraftReply("yes")
        saved = await source.saved
        #expect((saved.first?.start) == date(30, 15, 0))
        #expect((saved.first?.calendar) == FakeCalendarSource.work)
    }

    @MainActor
    @Test func testWriteSwitchOffGivesTheFixedLine() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source, writeOn: false)
        let outcome = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)
        #expect(outcome.lines == [CalendarMailLines.addEventsOff])
        #expect(assistant.pendingDraft == nil)
    }

    @MainActor
    @Test func testSwitchingOffDropsAWaitingDraft() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, preferences) = makeAssistant(source)
        _ = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)
        preferences.isCalendarWriteEnabled = false
        let outcome = await assistant.handleDraftReply("yes")
        #expect(outcome.lines == [EventDraftLines.droppedSwitchOff])
        let saved = await source.saved
        #expect(saved.isEmpty)
    }

    @MainActor
    @Test func testCloudChatRefusesEventRequests() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)
        let outcome = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: true)
        #expect(outcome.lines == [CalendarMailLines.cloudRefusal])
        #expect(outcome.privateMessage)
        #expect(assistant.pendingDraft == nil)
    }

    @MainActor
    @Test func testUnknownCalendarIsNamedNotGuessed() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)
        let outcome = await assistant.handle("add lunch tomorrow at 1pm in my Gym calendar", cloudInUse: false)
        #expect(outcome.lines[0].contains("Gym"))
        #expect(outcome.lines[0].contains("Yours: Home, Work."), Comment(rawValue: outcome.lines[0]))
        #expect(assistant.pendingDraft == nil)
    }

    @MainActor
    @Test func testFailedSaveIsSaidPlainly() async {
        let source = FakeCalendarSource(events: [], saveError: .saveFailed("read-only"))
        let (assistant, _) = makeAssistant(source)
        _ = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)
        let outcome = await assistant.handleDraftReply("yes")
        #expect(outcome.lines == ["Calendar didn't save that (read-only). Nothing was added."])
        #expect(assistant.pendingDraft == nil)
    }

    @MainActor
    @Test func testClearingTheChatDropsTheDraft() async {
        let source = FakeCalendarSource(events: [])
        let (assistant, _) = makeAssistant(source)
        _ = await assistant.handle("add lunch with Sam on Friday at 1pm", cloudInUse: false)
        assistant.clear()
        let outcome = await assistant.handleDraftReply("yes")
        #expect(outcome == .notMine)
        let saved = await source.saved
        #expect(saved.isEmpty)
    }
}
