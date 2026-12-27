import Foundation
import Testing

@MainActor
struct KeepAwakeTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    // Tuesday 27 October 2026, 10:00.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 10))! }

    private func at(day: Int = 27, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private func parse(_ text: String) -> KeepAwakeQuery.Request? {
        KeepAwakeQuery.parse(text, now: now, calendar: calendar)
    }

    @Test func testDurations() {
        #expect(parse("keep my Mac awake for 2 hours") == .start(until: at(12), capped: false))
        #expect(parse("Please keep the mac awake for 90 minutes.") == .start(until: at(11, 30), capped: false))
        #expect(parse("can you keep me awake for an hour and a half?") == .start(until: at(11, 30), capped: false))
        #expect(parse("keep my mac awake for an hour") == .start(until: at(11), capped: false))
    }

    @Test func testUntilTimes() {
        #expect(parse("keep my mac awake until 6pm") == .start(until: at(18), capped: false))
        #expect(parse("keep my mac awake until 18:00") == .start(until: at(18), capped: false))
        #expect(parse("keep my mac awake until half past four") == .start(until: at(16, 30), capped: false))
    }

    @Test func testUntilTimeThatPassedIsTomorrow() {
        let late = at(22)
        #expect(KeepAwakeQuery.parse("keep my mac awake until 6am", now: late, calendar: calendar) == .start(until: at(day: 28, 6), capped: false))
        // A passed time more than 12 hours away is capped.
        #expect(parse("keep my mac awake until 8am") == .start(until: at(22), capped: true))
    }

    @Test func testCapAtTwelveHours() {
        #expect(parse("keep my mac awake for 20 hours") == .start(until: at(22), capped: true))
        #expect(parse("keep my mac awake for 12 hours") == .start(until: at(22), capped: false))
    }

    @Test func testStopStatusUnclear() {
        #expect(parse("stop keeping my mac awake") == .stop)
        #expect(parse("let my mac sleep") == .stop)
        #expect(parse("you can let it sleep") == .stop)
        #expect(parse("are you keeping my mac awake?") == .status)
        #expect(parse("keep my mac awake") == .unclear)
        #expect(parse("keep my mac awake for a bit") == .unclear)
    }

    @Test func testPlainChatIsNil() {
        #expect(parse("I need to stay awake") == nil)
        #expect(parse("keep going") == nil)
        #expect(parse("remind me to sleep at 10pm") == nil)
    }

    @Test func testLines() {
        let started = KeepAwakeLines.started(until: at(18), capped: true, calendar: calendar)
        #expect(started.hasPrefix("Keeping your Mac awake until 18:00. (Capped at 12 hours.)"))
        #expect(started.hasSuffix(KeepAwakeLines.lidNote))
        #expect(KeepAwakeLines.status(until: at(18), calendar: calendar) == "Yes, I'm keeping your Mac awake until 18:00.")
    }

    @Test func testHoldReplaceStop() {
        let fake = FakePowerAssertion()
        let keep = KeepAwake(assertion: fake)
        keep.start(until: now.addingTimeInterval(3600))
        #expect(fake.active.count == 1)
        keep.start(until: now.addingTimeInterval(7200))
        #expect(fake.active.count == 1)
        #expect(fake.totalHolds == 2)
        var ended = false
        keep.onEnded = { ended = true }
        keep.stop()
        #expect(fake.active.isEmpty)
        #expect(keep.until == nil)
        #expect(!ended)
    }

    @Test(.timeLimit(.minutes(1)))
    func testTimeOutReleasesAndFiresOnEnded() async {
        let fake = FakePowerAssertion()
        let keep = KeepAwake(assertion: fake)
        await withCheckedContinuation { (ended: CheckedContinuation<Void, Never>) in
            keep.onEnded = { ended.resume() }
            keep.start(until: Date().addingTimeInterval(0.2))
            #expect(fake.active.count == 1)
        }
        #expect(fake.active.isEmpty)
        #expect(keep.until == nil)
    }

    @Test func testTypoAndShortSpellings() {
        #expect(parse("keep my mac awake for 1 minuet") == .start(until: now.addingTimeInterval(60), capped: false))
        #expect(parse("keep my mac awake for 10 mins") == .start(until: at(10, 10), capped: false))
        #expect(parse("keep my mac awake for 2 hrs") == .start(until: at(12), capped: false))
    }

    @Test func testParseAnswer() {
        func answer(_ text: String) -> KeepAwakeQuery.Request? {
            KeepAwakeQuery.parseAnswer(text, now: now, calendar: calendar)
        }
        #expect(answer("5 minutes") == .start(until: at(10, 5), capped: false))
        #expect(answer("5 minuets") == .start(until: at(10, 5), capped: false))
        #expect(answer("for an hour") == .start(until: at(11), capped: false))
        #expect(answer("an hour and a half") == .start(until: at(11, 30), capped: false))
        #expect(answer("until 6pm") == .start(until: at(18), capped: false))
        #expect(answer("till 18:00") == .start(until: at(18), capped: false))
        #expect(answer("2 hrs") == .start(until: at(12), capped: false))
        #expect(answer("20 hours") == .start(until: at(22), capped: true))
    }

    @Test(arguments: ["thanks", "never mind", "what time is it"])
    func testUnrelatedAnswersAreNotRequests(text: String) {
        #expect(KeepAwakeQuery.parseAnswer(text, now: now, calendar: calendar) == nil, Comment(rawValue: text))
    }
}
