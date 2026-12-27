import Foundation
import Testing

// Milestone 20c F3, steps 2 and 3: the runner, the preferences and the export filter.
@MainActor
final class AskDailyRunnerTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()
    private var clock = Date()
    private var enabled = true
    private var memoryActive = true
    private var away = false
    private var canShow = true
    private var saved: String?
    private var shown: [String] = []
    private var names: [String] = []

    init() async throws {
        clock = time(29, 18, 0)
        enabled = true; memoryActive = true; away = false; canShow = true
        saved = nil; shown = []
    }

    isolated deinit {
        for n in names { UserDefaults().removePersistentDomain(forName: n) }
        names = []
    }

    private func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func runner() -> AskDailyRunner {
        AskDailyRunner(isEnabled: { self.enabled }, isMemoryActive: { self.memoryActive },
                       isAway: { self.away }, lastAsked: { self.saved }, setLastAsked: { self.saved = $0 },
                       show: { line in
                           self.shown.append(line)
                           return self.canShow
                       },
                       now: { self.clock }, calendar: calendar)
    }

    private func suite() -> (UserDefaults, String) {
        let name = "com.joerey.vexi.tests.askdaily.\(UUID().uuidString)"
        names.append(name)
        return (UserDefaults(suiteName: name)!, name)
    }

    // MARK: Runner

    @Test func testAsksOnceThenNotAgainTheSameDay() {
        let r = runner()
        #expect(r.tick())
        #expect(saved == "2026-11-29")
        clock = time(29, 18, 10)
        #expect(!r.tick())
        clock = time(29, 22, 0)
        #expect(!r.tick())
        #expect(shown == [AskDaily.line])
    }

    @Test func testAWholeSimulatedDayShowsOneBubble() {
        let r = runner()
        for minute in stride(from: 0, to: 24 * 60, by: 10) {
            clock = time(29, minute / 60, minute % 60)
            r.tick()
        }
        #expect(shown.count == 1)
    }

    @Test func testAReminderOrHiddenCompanionMeansNoRecordAndARetry() {
        let r = runner()
        canShow = false
        #expect(!r.tick())
        #expect(saved == nil, "the day is recorded only when the bubble really showed")
        canShow = true
        clock = time(29, 18, 10)
        #expect(r.tick())
        #expect(saved == "2026-11-29")
    }

    @Test func testAwayAt1800AsksAtTheNextWakeUpThatDay() {
        let r = runner()
        away = true
        #expect(!r.tick())
        #expect(shown.isEmpty, "no bubble is even attempted while away")
        away = false
        clock = time(29, 19, 30)
        #expect(r.tick())
    }

    @Test func testNeverAsksAfterMidnightForTheDayBefore() {
        let r = runner()
        saved = "2026-11-28"
        clock = time(30, 0, 5)
        #expect(!r.tick())
        clock = time(30, 17, 59)
        #expect(!r.tick())
        #expect(shown.isEmpty)
    }

    @Test func testSwitchOffOrNoMemoryFolderMeansNothingShows() {
        let r = runner()
        enabled = false
        #expect(!r.tick())
        enabled = true
        memoryActive = false
        #expect(!r.tick())
        #expect(shown.isEmpty)
    }

    @Test func testTheBubbleLineIsTheFixedLine() {
        _ = runner().tick()
        #expect(shown == ["Anything worth keeping from today?"])
    }

    // MARK: Preferences and export

    @Test func testOffByDefaultAndBothValuesPersist() {
        let (d, _) = suite()
        #expect(!VexiPreferences(defaults: d).isAskDailyEnabled)
        #expect(VexiPreferences(defaults: d).askDailyLastAsked == nil)
        VexiPreferences(defaults: d).isAskDailyEnabled = true
        VexiPreferences(defaults: d).askDailyLastAsked = "2026-11-29"
        #expect(d.bool(forKey: "askDaily.enabled"))
        #expect(VexiPreferences(defaults: d).askDailyLastAsked == "2026-11-29")
    }

    @Test func testTheSwitchIsExportedAndLastAskedIsNeverExportedOrImported() throws {
        let (a, an) = suite()
        let (b, _) = suite()
        #expect(!SettingsTransfer.isDenied("askDaily.enabled"))
        #expect(SettingsTransfer.isDenied("askDaily.lastAsked"))
        a.set(true, forKey: "askDaily.enabled")
        a.set("2026-11-29", forKey: "askDaily.lastAsked")
        let data = try SettingsTransfer.export(from: a, domainName: an)
        let exported = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        #expect((exported?["askDaily.enabled"]) != nil)
        #expect((exported?["askDaily.lastAsked"]) == nil, "the day last asked stays on this Mac")
        // An import that carries it anyway is ignored.
        let sneaky: [String: Any] = ["askDaily.enabled": true, "askDaily.lastAsked": "2026-11-29"]
        SettingsTransfer.apply(sneaky, to: b)
        #expect(VexiPreferences(defaults: b).isAskDailyEnabled)
        #expect(b.object(forKey: "askDaily.lastAsked") == nil)
    }
}
