import Foundation
import Testing

struct CommentPlannerTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let timing = CommentPlanner.Timing.standard

    private func entries(_ apps: [(String, TimeInterval)], excluded: Set<String> = []) -> [ActivityLog.Entry] {
        var log = ActivityLog()
        for (name, offset) in apps {
            log.record(appName: name, bundleID: name, isExcluded: excluded.contains(name), at: start + offset)
        }
        return log.entries
    }

    private func ready() -> CommentPlanner.Situation {
        CommentPlanner.Situation(isWatching: true, watchingSince: start, gap: 5 * 60)
    }

    @Test func testSteadyAppAfterTheGapAllowsAComment() {
        let seen = entries([("Xcode", 0)])
        #expect(CommentPlanner.blocker(ready(), entries: seen, now: start + 6 * 60, timing: timing) == nil)
    }

    @Test func testEachBlockingStateIsNamed() {
        let seen = entries([("Xcode", 0)])
        let now = start + 30 * 60
        var situation = ready()
        situation.isWatching = false
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "not watching")
        situation = ready(); situation.quietUntil = now + 60
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "quiet for now")
        situation = ready(); situation.isChatOpen = true
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "the chat is open")
        situation = ready(); situation.isReplyRunning = true
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "a chat reply is running")
        situation = ready(); situation.isOnExcluded = true
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "an excluded window is in front")
        situation = ready(); situation.isFullScreen = true
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "a full-screen app is in front")
        situation = ready(); situation.quietUntil = now - 1
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == nil, "Quiet has ended")
    }

    @Test func testGapAndSwitchRules() {
        var situation = ready()
        situation.lastComment = start + 20 * 60
        let steady = entries([("Xcode", 0)])
        #expect(CommentPlanner.blocker(situation, entries: steady, now: start + 22 * 60, timing: timing) == "too soon after the last comment")
        let switched = entries([("Xcode", 0), ("Safari", 9 * 60)])
        #expect(CommentPlanner.blocker(ready(), entries: switched, now: start + 10 * 60, timing: timing) == "just switched")
        #expect(CommentPlanner.blocker(ready(), entries: switched, now: start + 12 * 60, timing: timing) == "nothing settled yet")
        #expect(CommentPlanner.blocker(ready(), entries: [], now: start + 12 * 60, timing: timing) == "nothing seen yet")
    }

    @Test func testBackAndForthBetweenTwoAppsCounts() {
        let pattern = entries([("Xcode", 0), ("Safari", 60), ("Xcode", 120), ("Safari", 180),
                               ("Xcode", 240), ("Safari", 300)])
        let now = start + 7 * 60
        #expect(CommentPlanner.isBackAndForth(pattern, now: now, timing: timing))
        #expect(CommentPlanner.blocker(ready(), entries: pattern, now: now, timing: timing) == nil, "A clear back-and-forth pattern allows a comment before 5 steady minutes")
        let three = entries([("Xcode", 0), ("Safari", 60), ("Mail", 120), ("Xcode", 180),
                             ("Safari", 240), ("Mail", 300)])
        #expect(!CommentPlanner.isBackAndForth(three, now: now, timing: timing))
    }

    @Test func testFrequencyGaps() {
        #expect(CommentPlanner.Frequency.often.gap == 5 * 60)
        #expect(CommentPlanner.Frequency.rare.gap == 20 * 60)
    }

    @Test func testRequestStatesWhatVexiCanAndCantSee() {
        let messages = CommentPlanner.messages(kind: .jab, summary: "- Xcode: 12 min (in front now)",
                                               memories: ["Building an app called Nissling"],
                                               disliked: ["Stop slacking."], personalityEnabled: true)
        #expect(messages.map(\.role) == [.system, .user])
        #expect(messages[0].content.contains(CommentPlanner.requestMarker))
        #expect(messages[0].content.contains("You cannot see the screen"))
        #expect(messages[0].content.contains("Never invent faults"))
        #expect(messages[1].content.contains("a sarcastic, rude jab"))
        #expect(messages[1].content.contains("- Xcode: 12 min (in front now)"))
        #expect(messages[1].content.contains("- Building an app called Nissling"))
        #expect(messages[1].content.contains("- Stop slacking."))
        let suggestion = CommentPlanner.messages(kind: .suggestion, summary: "", memories: [], disliked: [],
                                                 personalityEnabled: false)
        #expect(suggestion[1].content.contains("concrete, practical suggestion"))
        #expect(!suggestion[1].content.contains("disliked"))
    }

    // Milestone 7b: a quarter of comments are suggestions, the rest jabs.
    @Test func testOneCommentInFourIsASuggestion() {
        #expect(CommentPlanner.Kind.pick(roll: 0) == .suggestion)
        #expect(CommentPlanner.Kind.pick(roll: 0.249) == .suggestion)
        #expect(CommentPlanner.Kind.pick(roll: 0.25) == .jab)
        #expect(CommentPlanner.Kind.pick(roll: 0.999) == .jab)
        let rolls = (0..<1000).map { Double($0) / 1000 }
        #expect(rolls.filter { CommentPlanner.Kind.pick(roll: $0) == .suggestion }.count == 250)
    }

    @Test(arguments: [true, false])
    func testASuggestionMustNameWhatItSawOrSayNothing(personality: Bool) {
        let text = CommentPlanner.instruction(for: .suggestion, personalityEnabled: personality)
        #expect(text.contains("specific thing"))
        #expect(text.contains("name that thing"))
        #expect(text.contains("return null rather than generic advice"))
    }

    @Test func testWithThePersonalityOffAJabIsAPlainObservation() {
        let plain = CommentPlanner.instruction(for: .jab, personalityEnabled: false).lowercased()
        #expect(!plain.contains("rude"))
        #expect(!plain.contains("sarcastic"))
        #expect(plain.contains("honest observation"))
        let messages = CommentPlanner.messages(kind: .jab, summary: "", memories: [], disliked: [], personalityEnabled: false)
        #expect(!messages[0].content.lowercased().contains("rude"))
    }

    @Test func testOnlyUsableCommentsAreShown() {
        #expect(CommentPlanner.parse(#"{"comment": "  Take a break.  "}"#) == "Take a break.")
        #expect(CommentPlanner.parse(#"{"comment": null}"#) == nil)
        #expect(CommentPlanner.parse(#"{"comment": "   "}"#) == nil)
        #expect(CommentPlanner.parse(#"{"comment": "\#(String(repeating: "a", count: 201))"}"#) == nil)
        #expect(CommentPlanner.parse(#"{"comment": "Your password is hunter2"}"#) == nil)
        #expect(CommentPlanner.parse("Take a break.") == nil)
    }

    @Test func testSummaryShowsAppsTitlesAndOnlyThatSomethingWasExcluded() {
        var log = ActivityLog()
        log.record(appName: "Xcode", bundleID: "x", title: "Vexi.xcodeproj", isExcluded: false, at: start)
        log.record(appName: "Safari", bundleID: "s", title: "Monzo", isExcluded: true, at: start + 10 * 60)
        log.record(appName: "Mail", bundleID: "m", isExcluded: false, at: start + 12 * 60)
        let summary = log.summary(now: start + 15 * 60)
        #expect(summary == """
        - Xcode, \u{201C}Vexi.xcodeproj\u{201D}: 10 min
        - An excluded app: 2 min
        - Mail: 3 min (in front now)
        """)
        #expect(!summary.contains("Monzo"))
    }

    // Milestone 7d: hopping between many windows also allows a comment (H1: 8 in 10 minutes).
    private func hopping(_ count: Int, every seconds: TimeInterval = 30, excluded: Set<String> = []) -> [ActivityLog.Entry] {
        entries((0..<count).map { ("App\($0)", TimeInterval($0) * seconds) }, excluded: excluded)
    }

    @Test func testEightDifferentWindowsInTenMinutesIsHopping() throws {
        let seen = hopping(8)
        let now = start + 7 * 30 + 20
        var situation = ready()
        situation.watchingSince = start - 10 * 60
        #expect(try CommentPlanner.decide(situation, entries: seen, now: now, timing: timing).get() == .hopping)
        let hops = try #require(CommentPlanner.hops(seen, now: now, timing: timing))
        #expect(hops == CommentPlanner.Hops(switches: 8, windows: 8, minutes: 10))
    }

    @Test func testSevenWindowsIsNotHopping() {
        var situation = ready()
        situation.watchingSince = start - 10 * 60
        let seen = hopping(7)
        let now = start + 6 * 30 + 20
        #expect(CommentPlanner.hops(seen, now: now, timing: timing) == nil)
        #expect(CommentPlanner.blocker(situation, entries: seen, now: now, timing: timing) == "just switched")
    }

    @Test func testExcludedWindowsDoNotCountTowardsHopping() {
        let seen = hopping(8, excluded: ["App3"])
        #expect(CommentPlanner.hops(seen, now: start + 7 * 30 + 20, timing: timing) == nil)
    }

    @Test func testHoppingWaitsFifteenSecondsOnTheCurrentWindow() {
        var situation = ready()
        situation.watchingSince = start - 10 * 60
        let seen = hopping(8)
        #expect(CommentPlanner.blocker(situation, entries: seen, now: start + 7 * 30 + 10, timing: timing) == "just switched")
        #expect(CommentPlanner.blocker(situation, entries: seen, now: start + 7 * 30 + 15, timing: timing) == nil)
    }

    @Test func testASteadyWindowInTheLastTenMinutesIsNotHopping() {
        // App0 stays 6 minutes, then seven quick ones: not hopping.
        var apps: [(String, TimeInterval)] = [("App0", 0)]
        for index in 1..<8 {
            let offset: TimeInterval = 6 * 60 + TimeInterval(index) * 20
            apps.append(("App\(index)", offset))
        }
        let seen = entries(apps)
        let now: Date = start + 6 * 60 + 7 * 20 + 20
        #expect(CommentPlanner.hops(seen, now: now, timing: timing) == nil)
    }

    @Test func testOldSwitchesFallOutOfTheWindow() {
        // Eight windows, but the first two started more than 10 minutes ago.
        let seen = hopping(8, every: 110)
        #expect(CommentPlanner.hops(seen, now: start + 7 * 110 + 20, timing: timing) == nil)
    }

    @Test func testTheOtherReasonsAreUnchanged() throws {
        var situation = ready()
        situation.watchingSince = start - 10 * 60
        #expect(try CommentPlanner.decide(situation, entries: entries([("Xcode", 0)]), now: start + 6 * 60,
                                                 timing: timing).get() == .settled)
        let flipping = entries((0..<6).map { ($0 % 2 == 0 ? "Xcode" : "Safari", TimeInterval($0) * 60) })
        #expect(try CommentPlanner.decide(situation, entries: flipping, now: start + 5 * 60 + 2 * 60,
                                                 timing: timing).get() == .backAndForth)
    }

    @Test func testTheHoppingLineIsTrueAndOnlySentWhenHopping() {
        let hops = CommentPlanner.Hops(switches: 14, windows: 9, minutes: 10)
        #expect(CommentPlanner.hoppingLine(hops) == "In the last 10 minutes the user switched 14 times between 9 different apps or pages.")
        let with = CommentPlanner.messages(kind: .jab, summary: "- Safari: 1 min", memories: [], disliked: [],
                                           personalityEnabled: true, hops: hops)
        #expect(with[1].content.contains("Hopping: In the last 10 minutes"))
        let without = CommentPlanner.messages(kind: .jab, summary: "- Safari: 1 min", memories: [], disliked: [],
                                              personalityEnabled: true)
        #expect(!without[1].content.contains("Hopping:"))
    }
}
