import Foundation
import Testing

struct ActivityLogTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func testRecordsAppsAndIgnoresRepeats() {
        var log = ActivityLog()
        log.record(appName: "TextEdit", bundleID: "com.apple.TextEdit", isExcluded: false, at: start)
        log.record(appName: "TextEdit", bundleID: "com.apple.TextEdit", isExcluded: false, at: start + 5)
        log.record(appName: "Xcode", bundleID: "com.apple.dt.Xcode", isExcluded: false, at: start + 10)
        #expect(log.entries.map(\.appName) == ["TextEdit", "Xcode"])
        #expect((log.entries.first?.start) == start, "A repeat must not restart the entry")
    }

    @Test func testExcludedAppIsRecordedWithoutNameOrBundleID() {
        var log = ActivityLog()
        log.record(appName: "1Password", bundleID: "com.1password.1password", isExcluded: true, at: start)
        let entry = log.entries.first
        #expect((entry?.appName) == ActivityLog.excludedName)
        #expect((entry?.bundleID) == nil)
        #expect((entry?.isExcluded) == true)
        #expect(!log.entries.contains { $0.appName.contains("1Password") })
    }

    @Test func testTrimDropsEntriesThatEndedOverThirtyMinutesAgo() {
        var log = ActivityLog()
        log.record(appName: "A", bundleID: "a", isExcluded: false, at: start)
        log.record(appName: "B", bundleID: "b", isExcluded: false, at: start + 60)
        log.record(appName: "C", bundleID: "c", isExcluded: false, at: start + 60 * 40)
        #expect(log.entries.map(\.appName) == ["B", "C"], "A ended 39 minutes ago; B ended just now")
        log.trim(now: start + 60 * 500)
        #expect(log.entries.map(\.appName) == ["C"], "The app still in front always stays")
    }

    @Test func testTrimKeepsAnEntryThatEndedWithinThirtyMinutes() {
        var log = ActivityLog()
        log.record(appName: "A", bundleID: "a", isExcluded: false, at: start)
        log.record(appName: "B", bundleID: "b", isExcluded: false, at: start + 60 * 10)
        log.trim(now: start + 60 * 35)
        #expect(log.entries.map(\.appName) == ["A", "B"])
    }

    @Test func testDurationRunsToTheNextEntryOrNow() {
        var log = ActivityLog()
        log.record(appName: "A", bundleID: "a", isExcluded: false, at: start)
        log.record(appName: "B", bundleID: "b", isExcluded: false, at: start + 90)
        #expect(log.duration(of: log.entries[0], now: start + 500) == 90)
        #expect(log.duration(of: log.entries[1], now: start + 500) == 410)
    }

    @Test func testRemoveAndClear() {
        var log = ActivityLog()
        log.record(appName: "A", bundleID: "a", isExcluded: false, at: start)
        log.record(appName: "B", bundleID: "b", isExcluded: false, at: start + 1)
        log.remove(log.entries[0].id)
        #expect(log.entries.map(\.appName) == ["B"])
        log.clear()
        #expect(log.entries.isEmpty)
    }

    // Window titles (5b).
    @Test func testTitleChangeInSameAppIsANewEntry() {
        var log = ActivityLog()
        log.record(appName: "Safari", bundleID: "com.apple.Safari", title: "News", isExcluded: false, at: start)
        log.record(appName: "Safari", bundleID: "com.apple.Safari", title: "News", isExcluded: false, at: start + 5)
        log.record(appName: "Safari", bundleID: "com.apple.Safari", title: "Weather", isExcluded: false, at: start + 10)
        #expect(log.entries.map(\.title) == ["News", "Weather"])
    }

    @Test func testExcludedEntryKeepsNoTitle() {
        var log = ActivityLog()
        log.record(appName: "Safari", bundleID: "com.apple.Safari", title: "Big Bank – Sign in", isExcluded: true, at: start)
        #expect((log.entries.first?.title) == nil)
        #expect((log.entries.first?.appName) == ActivityLog.excludedName)
    }

    @Test func testTitlesAreCleaned() {
        #expect(ActivityLog.cleanTitle("   ") == nil)
        #expect(ActivityLog.cleanTitle("  Notes.txt ") == "Notes.txt")
        #expect(ActivityLog.cleanTitle("password: hunter2") == ActivityLog.hiddenTitle)
        #expect(ActivityLog.cleanTitle("Card 4242 4242 4242 4242") == ActivityLog.hiddenTitle)
        let long = ActivityLog.cleanTitle(String(repeating: "a", count: 300))
        #expect((long?.count) == ActivityLog.maxTitleLength)
        #expect((long?.hasSuffix("…")) == true)
    }

    @Test func testMovingOntoSomethingExcludedIsReportedOnce() {
        var log = ActivityLog()
        let first = log.record(appName: "1Password", bundleID: "p", isExcluded: true, at: start)
        #expect(first, "First entry excluded")
        let second = log.record(appName: "Passwords", bundleID: "q", isExcluded: true, at: start + 1)
        #expect(!second, "Still on something excluded")
        let third = log.record(appName: "TextEdit", bundleID: "t", isExcluded: false, at: start + 2)
        #expect(!third)
        let fourth = log.record(appName: "Safari", bundleID: "s", title: "Big Bank", isExcluded: true, at: start + 3)
        #expect(fourth)
    }

    // The diagnostics log in Settings.
    @Test func testDiagnosticsExplainDecisionsWithoutTitles() {
        var diagnostics = AwarenessDiagnostics()
        diagnostics.front(app: "Safari", bundleID: "com.apple.Safari", title: .read(characters: 12),
                          reason: .titleWord("monzo"), at: start)
        diagnostics.front(app: "Safari", bundleID: "com.apple.Safari", title: .read(characters: 12),
                          reason: .titleWord("monzo"), at: start + 5)
        diagnostics.front(app: "1Password", bundleID: "com.1password.1password", title: .notAllowed,
                          reason: .app, at: start + 10)
        #expect(diagnostics.lines.count == 2, "A repeat of the same front window adds no line")
        #expect(diagnostics.lines[0].text == "Front: Safari (com.apple.Safari). Titles: read (12 characters). Excluded: the title contains your word \u{201C}monzo\u{201D}.")
        #expect(diagnostics.lines[1].text == "Front: an excluded app. Titles: not read, Screen Recording isn't allowed. Excluded: the app is on the excluded list.")
        #expect(!diagnostics.lines[1].text.contains("1Password"), "An excluded app's name is never logged")
    }

    @Test func testDiagnosticsKeepTheLatestHundredLines() {
        var diagnostics = AwarenessDiagnostics()
        for index in 0..<150 { diagnostics.add("Line \(index)", at: start + Double(index)) }
        #expect(diagnostics.lines.count == AwarenessDiagnostics.maxLines)
        #expect((diagnostics.lines.first?.text) == "Line 50")
        diagnostics.clear()
        #expect(diagnostics.lines.isEmpty)
    }
}
