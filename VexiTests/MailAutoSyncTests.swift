import Foundation
import Testing

// Milestone 14f: the automatic mail fetch rules and attempts. Injected sleep, clock and fetch,
// so nothing waits and Mail is never touched.
@MainActor
final class MailAutoSyncTests {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var preferences: VexiPreferences!
    private var clock = Date(timeIntervalSince1970: 1_000_000)
    private var fetches = 0
    private var sleeps: [TimeInterval] = []

    init() async throws {
        suiteName = "com.joerey.vexi.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        preferences = VexiPreferences(defaults: defaults)
        preferences.isMailEnabled = true
        preferences.isAutoMailFetchEnabled = true
        fetches = 0
        sleeps = []
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private struct Boom: Error {}

    private func make(fails: Bool = false, away: @escaping () -> Bool = { false }, sleep: ((TimeInterval) async throws -> Void)? = nil) -> MailAutoSync {
        MailAutoSync(preferences: preferences, isAway: away, isManualSyncing: { false },
                     fetch: { [self] in
                         fetches += 1
                         if fails { throw Boom() }
                     },
                     sleep: sleep ?? { [self] in sleeps.append($0) },
                     now: { [self] in clock })
    }

    private func rule(enabled: Bool = true, mail: Bool = true, away: Bool = false, manual: Bool = false,
                      busy: Bool = false, last: Date? = nil, now: Date = Date(timeIntervalSince1970: 1_000_000)) -> Bool {
        MailAutoSync.shouldRun(enabled: enabled, mailEnabled: mail, away: away, manualSyncing: manual,
                               busy: busy, lastRun: last, now: now)
    }

    @Test func testShouldRunFalseForEachReason() {
        #expect(!rule(enabled: false))
        #expect(!rule(mail: false))
        #expect(!rule(away: true))
        #expect(!rule(manual: true))
        #expect(!rule(busy: true))
    }

    @Test func testShouldRunTrueWithNoLastRun() {
        #expect(rule())
    }

    @Test func testGapBoundary() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(rule(last: now.addingTimeInterval(-600), now: now))
        #expect(!rule(last: now.addingTimeInterval(-599), now: now))
    }

    @Test func testAttemptFetchesOnce() async {
        let sync = make()
        await sync.attempt()
        #expect(fetches == 1)
        #expect(sync.lastRun == clock)
        #expect(!sync.isBusy)
    }

    @Test func testSecondAttemptInsideGapDoesNotFetch() async {
        let sync = make()
        await sync.attempt()
        clock = clock.addingTimeInterval(599)
        await sync.attempt()
        #expect(fetches == 1)
        clock = clock.addingTimeInterval(1)
        await sync.attempt()
        #expect(fetches == 2)
    }

    @Test func testWakeWaitsTwentySecondsThenFetches() async {
        let sync = make()
        await sync.wake().value
        #expect(sleeps == [20])
        #expect(fetches == 1)
    }

    @Test func testNewWakeReplacesPendingOne() async {
        var calls = 0
        let sync = make(sleep: { [self] seconds in
            sleeps.append(seconds)
            calls += 1
            // The first wake hangs until the second one cancels it.
            if calls == 1 { try await Task.sleep(for: .seconds(3600)) }
        })
        let first = sync.wake()
        await Task.yield()
        let second = sync.wake()
        await first.value
        await second.value
        #expect(fetches == 1)
    }

    @Test func testLoopAsksForThirtyMinutes() async {
        var calls = 0
        let sync = make(sleep: { [self] seconds in
            sleeps.append(seconds)
            calls += 1
            if calls == 2 { throw Boom() }
        })
        await sync.runLoop()
        #expect(sleeps == [1800, 1800])
        #expect(fetches == 1)
    }

    @Test func testFetchErrorStillRecordsLastRun() async {
        let sync = make(fails: true)
        await sync.attempt()
        #expect(fetches == 1)
        #expect(sync.lastRun == clock)
        #expect(!sync.isBusy)
        await sync.attempt()
        #expect(fetches == 1)
    }

    @Test func testOffSwitchNeverFetches() async {
        preferences.isAutoMailFetchEnabled = false
        let sync = make()
        await sync.attempt()
        await sync.wake().value
        #expect(fetches == 0)
        #expect(sync.lastRun == nil)
    }

    @Test func testWakeWaitsOnWhileAwayThenFetches() async {
        var checks = 0
        let sync = make(away: { checks += 1; return checks <= 2 })
        await sync.wake().value
        #expect(sleeps == [20, 20, 20])
        #expect(fetches == 1)
    }

    @Test func testWakeGivesUpWhenAlwaysAway() async {
        let sync = make(away: { true })
        await sync.wake().value
        #expect(sleeps == Array(repeating: 20, count: 1 + MailAutoSync.maxWakeWaits))
        #expect(fetches == 0)
    }
}
