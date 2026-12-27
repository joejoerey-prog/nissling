import Foundation
import Testing

// Milestone 6: the diary's storage, retention and deletion (in an in-memory SQLite
// database), the history-question rules, and the History switch.
struct HistoryTests {
    private var london: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        london.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private func entry(_ app: String, _ title: String?, _ start: Date, minutes: Double,
                       kind: HistoryEntry.Kind = .app) -> HistoryEntry {
        HistoryEntry(appName: app, title: title, start: start, end: start.addingTimeInterval(minutes * 60), kind: kind)
    }

    // MARK: Store

    @Test func testStoreKeepsEntriesInOrderAndFindsThemByTime() throws {
        let store = try HistoryStore(fileURL: nil)
        try store.add(entry("Xcode", "Vexi.xcodeproj", date(22, 15), minutes: 20))
        try store.add(entry("Safari", "BBC News", date(22, 9), minutes: 10))
        try store.add(entry("Mail", nil, date(21, 14), minutes: 5))
        #expect(store.count == 3)
        let today = store.entries(in: DateInterval(start: date(22, 0), end: date(23, 0)))
        #expect(today.map(\.appName) == ["Safari", "Xcode"], "Oldest first, only the day asked for")
        let around3 = store.entries(in: DateInterval(start: date(22, 15, 10), end: date(22, 15, 15)))
        #expect(around3.map(\.appName) == ["Xcode"], "An entry overlapping the interval counts")
    }

    @Test func testDeletedTitlesAreNotLeftInTheDatabaseFile() throws {
        let marker = "VEXI-SECRET-MARKER-12345"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        func fileHasMarker() throws -> Bool {
            try Data(contentsOf: file).range(of: Data(marker.utf8)) != nil
        }
        do {
            let store = try HistoryStore(fileURL: file)
            let single = entry("Safari", marker, date(22, 9), minutes: 10)
            try store.add(single)
            try store.add(entry("Mail", "keep me", date(22, 10), minutes: 5))
            #expect(try fileHasMarker(), "The marker is written to the file")
            try store.delete(single.id)
            #expect(!(try fileHasMarker()), "A single delete zeroes the row")
            try store.add(entry("Safari", marker, date(22, 11), minutes: 10))
            try store.deleteAll()
            #expect(!(try fileHasMarker()), "Delete all leaves nothing behind")
        }
        #expect(!(try fileHasMarker()))
    }

    @Test func testSearchMatchesAppsAndTitlesButNeverExcludedOrAway() throws {
        let store = try HistoryStore(fileURL: nil)
        try store.add(entry("Xcode", "Vexi.xcodeproj", date(22, 15), minutes: 20))
        try store.add(entry("Safari", "BBC News – Home", date(22, 9), minutes: 10))
        try store.add(entry("1Password", "Big Bank", date(22, 10), minutes: 3, kind: .excluded))
        try store.add(entry("x", "y", date(22, 12), minutes: 30, kind: .away))
        #expect(store.search("vexi").map(\.appName) == ["Xcode"])
        #expect(store.search("bbc news").map(\.appName) == ["Safari"])
        #expect(store.search("saf").map(\.appName) == ["Safari"], "Word beginnings match")
        #expect(store.search("bank").isEmpty, "Excluded entries keep no name or title to find")
        #expect(store.search("password").isEmpty)
        #expect(store.search("  ").isEmpty)
    }

    @Test func testExcludedAndAwayEntriesKeepNoNameOrTitle() throws {
        let store = try HistoryStore(fileURL: nil)
        try store.add(entry("1Password", "Big Bank", date(22, 10), minutes: 3, kind: .excluded))
        try store.add(entry("Anything", "Secret", date(22, 11), minutes: 3, kind: .away))
        let stored = store.entries(in: DateInterval(start: date(22, 0), end: date(23, 0)))
        #expect(stored.map(\.appName) == [ActivityLog.excludedName, ActivityLog.awayName])
        #expect(stored.map(\.title) == [nil, nil])
    }

    @Test func testActivityLogEntriesBecomeTheRightKind() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "com.apple.dt.Xcode", title: "Vexi.xcodeproj", isExcluded: false, at: date(22, 9))
        log.record(appName: "1Password", bundleID: "com.1password", title: "Vault", isExcluded: true, at: date(22, 9, 5))
        log.recordAway(at: date(22, 9, 10))
        let kinds = log.entries.map { HistoryEntry($0, end: $0.start.addingTimeInterval(60)).kind }
        #expect(kinds == [.app, .excluded, .away], "Away has no bundle id but is not excluded")
        #expect(HistoryEntry(log.entries[0], end: date(22, 9, 5)).title == "Vexi.xcodeproj")
    }

    @Test func testRetentionForgetTodayAndForgetEverything() throws {
        let store = try HistoryStore(fileURL: nil)
        try store.add(entry("Old", nil, date(10, 9), minutes: 5))
        try store.add(entry("Yesterday", nil, date(21, 9), minutes: 5))
        try store.add(entry("Today", nil, date(22, 9), minutes: 5))
        try store.deleteStarted(before: date(15, 0))
        #expect(store.count == 2, "Older than the retention limit is deleted")
        try store.deleteStarted(from: date(22, 0))
        #expect(store.search("today").count == 0, "Forget Today removes it from search too")
        #expect(store.count == 1)
        let only = try #require(store.entries(in: DateInterval(start: date(1, 0), end: date(30, 0))).first)
        try store.delete(only.id)
        #expect(store.count == 0)
        try store.add(entry("Again", nil, date(22, 9), minutes: 5))
        try store.deleteAll()
        #expect(store.count == 0)
        #expect(store.search("again").isEmpty)
    }

    @Test func testTheHistoryFileSurvivesReopening() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "VexiHistory-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try HistoryStore(fileURL: url).add(entry("Xcode", "Nissling", date(22, 9), minutes: 5))
        #expect(try HistoryStore(fileURL: url).count == 1)
    }

    // MARK: Questions

    @Test(arguments: ["What was I doing at 3pm?", "what did I work on yesterday", "How long was I in Xcode today?",
                        "how long did I spend in Mail", "where did my time go", "what have I been doing this morning"])
    func testHistoryQuestionsAreRecognised(message: String) {
        #expect(HistoryQuery.isQuestion(message), Comment(rawValue: message))
    }

    @Test(arguments: ["what is Swift", "what's on my screen", "remind me at 3pm", "hello"])
    func testOtherMessagesAreNotHistoryQuestions(message: String) {
        #expect(!HistoryQuery.isQuestion(message), Comment(rawValue: message))
    }

    @Test func testQuestionsMapToTheRightStretchOfTime() {
        let now = date(22, 17, 30)
        func interval(_ message: String) -> DateInterval {
            HistoryQuery.interval(for: message, now: now, calendar: london)
        }
        #expect(interval("what was I doing at 3pm") == DateInterval(start: date(22, 14, 30), end: date(22, 15, 30)))
        #expect(interval("what was I doing at 15:00") == DateInterval(start: date(22, 14, 30), end: date(22, 15, 30)))
        #expect(interval("what was I doing around 3") == DateInterval(start: date(22, 14, 30), end: date(22, 15, 30)), "A bare 1–7 is the afternoon")
        #expect(interval("what did I do yesterday morning") == DateInterval(start: date(21, 6), end: date(21, 12)))
        #expect(interval("what did I do yesterday") == DateInterval(start: date(21, 0), end: date(22, 0)))
        #expect(interval("what was I doing in the last hour") == DateInterval(start: date(22, 16, 30), end: now))
        #expect(interval("what was I doing this evening") == DateInterval(start: date(22, 18), end: date(22, 18)), "The future is clipped to now")
        #expect(interval("what have I been doing") == DateInterval(start: date(22, 0), end: now), "Default: today so far")
    }

    @Test func testClockTimes() {
        #expect(HistoryQuery.clockHour(in: "at 3pm").map { [$0.hour, $0.minute] } == [15, 0])
        #expect(HistoryQuery.clockHour(in: "3:30 pm").map { [$0.hour, $0.minute] } == [15, 30])
        #expect(HistoryQuery.clockHour(in: "12am").map { [$0.hour, $0.minute] } == [0, 0])
        #expect(HistoryQuery.clockHour(in: "at 9").map { [$0.hour, $0.minute] } == [9, 0])
        #expect(HistoryQuery.clockHour(in: "what did I do yesterday") == nil)
        #expect(HistoryQuery.clockHour(in: "spent 3 hours") == nil, "A bare number without at/around isn't a time")
    }

    @Test func testTotalsAreWorkedOutInCodeAndClippedToTheInterval() {
        let entries = [
            entry("Xcode", "A", date(22, 14), minutes: 60),
            entry("Mail", nil, date(22, 15), minutes: 30),
            entry("Xcode", "B", date(22, 15, 30), minutes: 20),
            entry("x", nil, date(22, 15, 50), minutes: 10, kind: .away),
        ]
        let totals = HistoryQuery.totals(entries, in: DateInterval(start: date(22, 14, 30), end: date(22, 16)))
        let expected: [HistoryQuery.Total] = [
            .init(appName: "Xcode", seconds: 50 * 60),
            .init(appName: "Mail", seconds: 30 * 60),
            .init(appName: ActivityLog.awayName, seconds: 10 * 60),
        ]
        #expect(totals == expected)
        #expect(HistoryQuery.minutes(50 * 60) == "50 min")
        #expect(HistoryQuery.minutes(125 * 60) == "2 h 5 min")
        #expect(HistoryQuery.minutes(20) == "under a minute")
    }

    @Test func testPromptSectionIsTruthful() {
        let interval = DateInterval(start: date(22, 14, 30), end: date(22, 15, 30))
        let empty = HistoryQuery.promptSection([], interval: interval, now: date(22, 17), calendar: london)
        #expect(empty.contains("nothing recorded"))
        #expect(empty.contains("don't guess"))
        let section = HistoryQuery.promptSection([entry("Xcode", "Vexi.xcodeproj", date(22, 14, 40), minutes: 30)],
                                                 interval: interval, now: date(22, 17), calendar: london)
        #expect(section.contains("14:40–15:10: Xcode, \u{201C}Vexi.xcodeproj\u{201D}"))
        #expect(section.contains("Totals:\n- Xcode: 30 min"))
        #expect(section.contains("Answer only from these"))
        #expect(HistoryQuery.cloudRefusal.contains("never goes to the cloud"))
    }

    @Test func testTodaySummaryForCommentsHasNoTitlesOrAwayTime() {
        let now = date(22, 17)
        let entries = [
            entry("Xcode", "Secret project", date(22, 9), minutes: 120),
            entry("x", nil, date(22, 12), minutes: 60, kind: .away),
            entry("Mail", nil, date(21, 9), minutes: 600),
        ]
        let summary = HistoryQuery.todaySummary(entries, now: now, calendar: london)
        #expect(summary == "- Xcode: 2 h 0 min")
        #expect(HistoryQuery.todaySummary([], now: now, calendar: london) == nil)
    }

    // MARK: The switch

    @MainActor
    @Test func testNothingIsRecordedWhileHistoryIsOff() throws {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = VexiPreferences(defaults: defaults)
        #expect(!preferences.isHistoryEnabled, "History is off until the user turns it on")
        #expect(preferences.historyRetentionDays == 7, "Kept for 7 days by default")

        let now = Date()
        let history = History(preferences: preferences, fileURL: nil, now: { now })
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "com.apple.dt.Xcode", title: "Nissling", isExcluded: false, at: now.addingTimeInterval(-120))
        history.record(log.entries[0], end: now.addingTimeInterval(-60))
        #expect(history.count == 0)
        #expect(history.todaySummary() == nil)

        history.isEnabled = true
        #expect(preferences.isHistoryEnabled)
        history.record(log.entries[0], end: now.addingTimeInterval(-60))
        #expect(history.count == 1)
        #expect((history.today.first?.appName) == "Xcode")
        history.forgetEverything()
        #expect(history.count == 0)
    }

    @MainActor
    @Test func testRetentionChoiceIsSavedAndInvalidValuesFallBack() throws {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(5, forKey: "history.retentionDays")
        let preferences = VexiPreferences(defaults: defaults)
        #expect(preferences.historyRetentionDays == 7, "Only 1, 7 or 30")
        let history = History(preferences: preferences, fileURL: nil)
        history.retentionDays = 30
        #expect(VexiPreferences(defaults: defaults).historyRetentionDays == 30)
    }
}
