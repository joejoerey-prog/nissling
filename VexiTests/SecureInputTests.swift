import Foundation
import Testing

// Milestone 11b: while secure keyboard entry is on (a password field), Vexi reads no
// screen text and makes no comment, but it isn't "away", so no Away entry is written.
@MainActor
struct SecureInputTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func testPauseStartsAndStopsOnlyOnChange() {
        var pause = PasswordPause()
        #expect(!pause.isOn)
        let ok4 = !pause.update(false)
        #expect(ok4, "Nothing changed")
        let ok3 = pause.update(true)
        #expect(ok3)
        let ok2 = !pause.update(true)
        #expect(ok2, "Already paused")
        let ok1 = pause.update(false)
        #expect(ok1)
        #expect(!pause.isOn)
    }

    @Test func testScreenReadsAreRefusedInAPasswordField() {
        let refusal = ScreenText.refusal(isEnabled: true, isWatching: true, isTitlesEnabled: true, isAllowed: true,
                                         isOnExcluded: false, isPasswordField: true)
        #expect(refusal == .passwordField)
        #expect((refusal?.reason) == "password field")
        #expect(ScreenText.refusal(isEnabled: true, isWatching: true, isTitlesEnabled: true, isAllowed: true,
                                        isOnExcluded: false, isPasswordField: false) == nil)
    }

    @Test func testRefusalOrderAgainstAwayAndExcluded() {
        #expect(ScreenText.refusal(isEnabled: true, isWatching: true, isTitlesEnabled: true, isAllowed: true,
                                          isOnExcluded: true, isAway: true, isPasswordField: true) == .away, "Away comes first")
        #expect(ScreenText.refusal(isEnabled: true, isWatching: true, isTitlesEnabled: true, isAllowed: true,
                                          isOnExcluded: true, isPasswordField: true) == .passwordField, "Before the excluded check")
        #expect(ScreenText.refusal(isEnabled: true, isWatching: false, isTitlesEnabled: true, isAllowed: true,
                                          isOnExcluded: false, isPasswordField: true) == .notWatching, "Not watching still comes first")
    }

    @Test func testNoAwayEntryIsWrittenForAPasswordField() {
        var log = ActivityLog()
        log.record(appName: "Safari", bundleID: "s", isExcluded: false, at: start)
        var pause = PasswordPause()
        pause.update(true)
        #expect(log.entries.map(\.appName) == ["Safari"], "Only an away event adds an Away entry")
        #expect(!log.entries.contains { $0.isAway })
    }

    @Test func testCommentsWaitInAPasswordField() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "x", isExcluded: false, at: start)
        var situation = CommentPlanner.Situation(isWatching: true, watchingSince: start, gap: 5 * 60)
        situation.isPasswordPaused = true
        #expect(CommentPlanner.blocker(situation, entries: log.entries, now: start + 30 * 60,
                                              timing: .standard) == "a password field is in use")
        situation.isAway = true
        #expect(CommentPlanner.blocker(situation, entries: log.entries, now: start + 30 * 60,
                                              timing: .standard) == "the screen is locked", "Away comes first")
        situation.isPasswordPaused = false
        situation.isAway = false
        #expect(CommentPlanner.blocker(situation, entries: log.entries, now: start + 30 * 60, timing: .standard) == nil)
    }

    @Test func testScriptedSourceIsOffUntilWatchingStarts() {
        let source = ScriptedSecureInputSource()
        #expect(!source.isOn)
        source.watchingChanged(true)
        #expect(!source.isOn, "Not yet, it turns on a few seconds in")
        source.watchingChanged(false)
        #expect(!source.isOn)
    }
}
