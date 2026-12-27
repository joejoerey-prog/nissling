import Foundation
import Testing

// Milestone 5e (R1): being away (screen locked, Mac asleep) stops comments and screen
// reads, and time away is never counted towards an app or commented on.
struct AwayTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func testAwayWhileAnyCauseHolds() {
        var state = AwayState()
        #expect(!state.isAway)
        let ok6 = state.apply(.began(.displaySleep))
        #expect(ok6)
        let ok5 = !state.apply(.began(.sleep))
        #expect(ok5, "Already away")
        #expect(state.reason == "display asleep")
        let ok4 = !state.apply(.ended(.displaySleep))
        #expect(ok4)
        #expect(state.isAway, "Still asleep")
        let ok3 = state.apply(.ended(.sleep))
        #expect(ok3)
        #expect(!state.isAway)
        #expect(state.reason == nil)
    }

    @Test func testUnlockClearsEveryCause() {
        var state = AwayState()
        state.apply(.began(.screensaver))
        state.apply(.began(.locked))
        state.apply(.began(.displaySleep))
        #expect(state.reason == "screen locked")
        let ok2 = state.apply(.ended(.locked))
        #expect(ok2, "Unlocking means the user is back")
        #expect(!state.isAway)
    }

    @Test func testReturningToTheSessionClearsEveryCause() {
        var state = AwayState()
        state.apply(.began(.otherUser))
        state.apply(.began(.locked))
        let ok1 = state.apply(.ended(.otherUser))
        #expect(ok1)
        #expect(!state.isAway)
    }

    @Test func testAnEndWithoutABeginningChangesNothing() {
        var state = AwayState()
        let ok1 = !state.apply(.ended(.screensaver))
        #expect(ok1)
        #expect(!state.isAway)
    }

    @Test func testAwayIsRecordedOnceAndIsNotAnExcludedEntry() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start)
        log.recordAway(at: start + 10 * 60)
        log.recordAway(at: start + 11 * 60)
        #expect(log.entries.map(\.appName) == ["Xcode", ActivityLog.awayName])
        let away = log.entries.last
        #expect((away?.isAway) == true)
        #expect((away?.isExcluded) == false, "Away must not shut Nissling's eyes or count as excluded")
        #expect((away?.bundleID) == nil)
        #expect((away?.title) == nil)
    }

    @Test func testCommentSummaryLeavesOutTimeAway() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start)
        log.recordAway(at: start + 10 * 60)
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start + 70 * 60)
        let summary = log.summary(now: start + 75 * 60)
        #expect(!summary.contains("Away"), "Time away is never mentioned")
        #expect(!summary.contains("60 min"), "Time away doesn't count towards Xcode")
        #expect(summary.contains("Xcode: 5 min (in front now)"))
    }

    @Test func testCommentsWaitWhileAway() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start)
        var situation = CommentPlanner.Situation(isWatching: true, watchingSince: start, gap: 5 * 60)
        situation.isAway = true
        #expect(CommentPlanner.blocker(situation, entries: log.entries, now: start + 30 * 60,
                                              timing: .standard) == "the screen is locked")
        situation.isWatching = false
        #expect(CommentPlanner.blocker(situation, entries: log.entries, now: start + 30 * 60,
                                              timing: .standard) == "not watching", "Not watching still comes first")
    }

    @Test func testCommentsWaitAfterComingBackAsAfterASwitch() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start)
        log.recordAway(at: start + 10 * 60)
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start + 70 * 60)
        let situation = CommentPlanner.Situation(isWatching: true, watchingSince: start, gap: 5 * 60)
        #expect(CommentPlanner.blocker(situation, entries: log.entries, now: start + 71 * 60,
                                              timing: .standard) == "just switched")
    }

    @Test func testScreenReadsAreRefusedWhileAway() {
        let refusal = ScreenText.refusal(isEnabled: true, isWatching: true, isTitlesEnabled: true, isAllowed: true,
                                         isOnExcluded: false, isAway: true)
        #expect(refusal == .away)
        #expect((refusal?.reason) == "screen locked")
        #expect((refusal?.message) == "The screen's locked, so I'm not looking.")
        #expect(ScreenText.refusal(isEnabled: true, isWatching: true, isTitlesEnabled: true, isAllowed: true,
                                        isOnExcluded: false) == nil)
    }

    @Test func testLockScreenAndScreensaverAreNotApps() {
        #expect(AwayState.isSystemScreen("com.apple.loginwindow"))
        #expect(AwayState.isSystemScreen("com.apple.ScreenSaver.Engine"))
        #expect(!AwayState.isSystemScreen("com.apple.dt.Xcode"))
        #expect(!AwayState.isSystemScreen("com.apple.LoginWindow.fake"))
    }
}
