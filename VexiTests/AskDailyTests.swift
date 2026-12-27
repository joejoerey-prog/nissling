import Foundation
import Testing

// Milestone 20c F3, step 1: the pure "ask once a day" rule.
struct AskDailyTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    // 29/11/2026 and 30/11/2026 are winter days in London (UTC+0), so these are plain local times.
    private func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func ask(_ now: Date, last: String? = nil, away: Bool = false, enabled: Bool = true,
                     memory: Bool = true) -> Bool {
        AskDaily.shouldAsk(now: now, lastAskedDay: last, away: away, enabled: enabled,
                           memoryActive: memory, calendar: calendar)
    }

    @Test func testNoAskJustBefore1800() {
        #expect(!ask(time(29, 17, 59)))
    }

    @Test func testAsksAt1800() {
        #expect(ask(time(29, 18, 0)))
    }

    @Test func testNoSecondAskOnTheSameDay() {
        #expect(!ask(time(29, 18, 10), last: "2026-11-29"))
        #expect(!ask(time(29, 23, 59), last: "2026-11-29"))
    }

    @Test func testNoAskWhileAway() {
        #expect(!ask(time(29, 18, 0), away: true))
    }

    @Test func testNoAskWhenSwitchIsOff() {
        #expect(!ask(time(29, 19, 0), enabled: false))
    }

    @Test func testNoAskWhenMemoryIsNotActive() {
        #expect(!ask(time(29, 19, 0), memory: false))
    }

    @Test func testMissedAt1800AsksAtALaterWakeUpTheSameDay() {
        #expect(!ask(time(29, 18, 0), away: true))
        #expect(ask(time(29, 21, 0), away: false))
    }

    @Test func testNoAskAfterMidnightForTheDayBefore() {
        // Yesterday was missed. At 00:05 it is a new day and before 18:00, so nothing is asked.
        #expect(!ask(time(30, 0, 5), last: "2026-11-28"))
        #expect(!ask(time(30, 17, 59), last: "2026-11-28"))
        // The new day asks at 18:00 as usual.
        #expect(ask(time(30, 18, 0), last: "2026-11-28"))
    }

    @Test func testTheDayKeyChangesAtMidnight() {
        #expect(AskDaily.dayKey(time(29, 23, 59), calendar: calendar) == "2026-11-29")
        #expect(AskDaily.dayKey(time(30, 0, 0), calendar: calendar) == "2026-11-30")
    }

    @Test func testTheDayKeyUsesTheCalendarTimeZone() {
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let instant = time(29, 18, 0) // 18:00 in London is 03:00 the next day in Tokyo
        #expect(AskDaily.dayKey(instant, calendar: calendar) == "2026-11-29")
        #expect(AskDaily.dayKey(instant, calendar: tokyo) == "2026-11-30")
    }

    @Test func testAClickStartsAQuickNoteButKeepsAnUnsentDraft() {
        #expect(AskDaily.draftAfterClick(current: "") == "note: ")
        #expect(AskDaily.draftAfterClick(current: "half a thought") == "half a thought")
        #expect(AskDaily.draftAfterClick(current: "note: ") == "note: ")
    }

    // The ask code never reaches a model: neither client type appears in its sources.
    @Test(arguments: ["AskDaily.swift", "AskDailyRunner.swift"])
    func testTheAskSourcesNameNoModelClient(name: String) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appending(path: "Vexi/Memory/\(name)")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            try Test.cancel("source file not readable from the test bundle: \(name)")
        }
        #expect(!text.contains("ModelClient"), "\(name) must not name a model client")
        #expect(!text.contains("OpenRouter"), "\(name) must not name the cloud")
    }

    @Test func testTheBubbleLineAndTimeAreFixed() {
        #expect(AskDaily.line == "Anything worth keeping from today?")
        #expect(AskDaily.hour == 18)
    }
}
