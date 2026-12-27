import Foundation
import Testing

struct CharacterAnimatorTests {
    // A fixed-seed generator so blink delays are repeatable.
    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test func testVisibleAndRunningBobsAndBlinks() {
        #expect(CharacterAnimator.policy(isVisible: true, isPaused: false, reduceMotion: false) == .init(bob: true, blink: true))
    }

    @Test func testReduceMotionStopsBobButKeepsBlink() {
        #expect(CharacterAnimator.policy(isVisible: true, isPaused: false, reduceMotion: true) == .init(bob: false, blink: true))
    }

    @Test(arguments: [false, true])
    func testPausedStopsEverything(reduceMotion: Bool) {
        #expect(CharacterAnimator.policy(isVisible: true, isPaused: true, reduceMotion: reduceMotion) == .init(bob: false, blink: false))
    }

    @Test func testHiddenStopsEverything() {
        for paused in [false, true] {
            for reduceMotion in [false, true] {
                #expect(CharacterAnimator.policy(isVisible: false, isPaused: paused, reduceMotion: reduceMotion) == .init(bob: false, blink: false))
            }
        }
    }

    @Test func testBlinkDelaysStayWithinThreeToSevenSeconds() {
        var generator = SplitMix64(state: 42)
        let delays = (0..<1_000).map { _ in CharacterAnimator.nextBlinkDelay(using: &generator) }
        #expect(delays.allSatisfy { (3...7).contains($0) })
        #expect((delays.min() ?? 0) < 3.5, "Delays should spread across the range")
        #expect((delays.max() ?? 0) > 6.5, "Delays should spread across the range")
    }

    @Test func testMoodPriorities() {
        typealias A = CharacterAnimator
        #expect(A.mood(chatOpen: false, isTyping: false, isAwaitingReply: false, hasUnreadReply: false) == .idle)
        #expect(A.mood(chatOpen: true, isTyping: false, isAwaitingReply: false, hasUnreadReply: false) == .idle)
        #expect(A.mood(chatOpen: true, isTyping: true, isAwaitingReply: false, hasUnreadReply: false) == .listening)
        #expect(A.mood(chatOpen: true, isTyping: true, isAwaitingReply: true, hasUnreadReply: false) == .thinking)
        #expect(A.mood(chatOpen: false, isTyping: false, isAwaitingReply: true, hasUnreadReply: true) == .thinking)
        #expect(A.mood(chatOpen: false, isTyping: false, isAwaitingReply: false, hasUnreadReply: true) == .notification)
        #expect(A.mood(chatOpen: true, isTyping: false, isAwaitingReply: false, hasUnreadReply: true) == .idle)
    }

    @Test func testThinkingSlowsTheBob() {
        #expect(CharacterAnimator.bobPeriod(for: .thinking) == 6)
    }

    @Test(arguments: [CharacterAnimator.Mood.idle, .listening, .notification])
    func testOtherMoodsKeepTheDefaultBobPeriod(mood: CharacterAnimator.Mood) {
        #expect(CharacterAnimator.bobPeriod(for: mood) == CharacterAnimator.bobPeriod)
    }

    @Test func testIdleEyesKeepTheApprovedDrawing() {
        let unchanged = CharacterAnimator.EyeStyle(scale: 1, offset: .zero)
        #expect(CharacterAnimator.eyeStyle(for: .idle) == unchanged)
        #expect(CharacterAnimator.eyeStyle(for: .notification) == unchanged)
        #expect(CharacterAnimator.eyeStyle(for: .listening).scale > 1)
        let thinking = CharacterAnimator.eyeStyle(for: .thinking)
        #expect(thinking.offset.height < 0, "Thinking eyes glance up")
        #expect(thinking.offset.width != 0, "Thinking eyes glance aside")
    }

    @Test func testMotionStaysGentle() {
        #expect(CharacterAnimator.bobAmplitude == 2)
        #expect(CharacterAnimator.bobPeriod == 4)
        #expect(abs((CharacterAnimator.blinkDuration) - (0.12)) <= 0.0001)
        #expect(CharacterAnimator.blinkDuration < CharacterAnimator.blinkInterval.lowerBound)
    }

    // Jelly body and walking legs (21 October 2026).
    @Test func testIdleWobbleStaysSmallAndSlow() {
        #expect(CharacterAnimator.wobbleAmount <= 0.05)
        #expect(CharacterAnimator.wobblePeriod >= 2)
    }

    @Test func testLeanFollowsDirectionAndIsCapped() {
        #expect(CharacterAnimator.lean(forHorizontalSpeed: 0) == CharacterAnimator.Lean(degrees: 0, stretch: 0))
        let right = CharacterAnimator.lean(forHorizontalSpeed: 600)
        let left = CharacterAnimator.lean(forHorizontalSpeed: -600)
        #expect(right.degrees > 0)
        #expect(left.degrees == -right.degrees)
        #expect(left.stretch == right.stretch)
        let fast = CharacterAnimator.lean(forHorizontalSpeed: 50_000)
        #expect(fast.degrees == CharacterAnimator.maxLeanDegrees)
        #expect(fast.stretch == CharacterAnimator.maxStretch)
        #expect(CharacterAnimator.maxStretch <= 0.25)
        #expect(CharacterAnimator.lean(forHorizontalSpeed: .nan) == CharacterAnimator.Lean(degrees: 0, stretch: 0))
    }

    @Test func testLegsStandStillWhenSlowAndStepFasterWhenQuick() throws {
        #expect(CharacterAnimator.stepPeriod(forSpeed: 0) == nil)
        #expect(CharacterAnimator.stepPeriod(forSpeed: CharacterAnimator.walkThreshold - 1) == nil)
        #expect(CharacterAnimator.stepPeriod(forSpeed: .infinity) == nil)
        let slow = try #require(CharacterAnimator.stepPeriod(forSpeed: CharacterAnimator.walkThreshold))
        let quick = try #require(CharacterAnimator.stepPeriod(forSpeed: 900))
        let fastest = try #require(CharacterAnimator.stepPeriod(forSpeed: 20_000))
        #expect(slow == CharacterAnimator.stepPeriods.upperBound)
        #expect(quick < slow)
        #expect(fastest == CharacterAnimator.stepPeriods.lowerBound)
    }

    // Milestone 3b, step 1: talking mouth, reactions and sleepy.
    @Test func testTalkAndReactionsFollowTheBobRules() {
        for paused in [false, true] {
            for reduceMotion in [false, true] {
                for visible in [false, true] {
                    let policy = CharacterAnimator.policy(isVisible: visible, isPaused: paused, reduceMotion: reduceMotion)
                    #expect(policy.talk == policy.bob)
                    #expect(policy.react == policy.bob)
                }
            }
        }
        #expect(!CharacterAnimator.policy(isVisible: true, isPaused: false, reduceMotion: true).talk)
        #expect(CharacterAnimator.policy(isVisible: true, isPaused: false, reduceMotion: false).react)
    }

    @Test func testTalkIsShortAndEndsAtRest() {
        #expect(abs((CharacterAnimator.talkDuration) - (1.5)) <= 0.0001)
        #expect(CharacterAnimator.talkScales.first == 1)
        #expect(CharacterAnimator.talkScales.last == 1)
        #expect((CharacterAnimator.talkScales.max() ?? 0) > 1, "The mouth opens")
        #expect((CharacterAnimator.talkScales.max() ?? 0) <= 2)
    }

    @Test func testReactionsAreUnderASecondSmallAndStartAndEndAtRest() {
        for reaction in [CharacterAnimator.Reaction.hop, .bounce, .jiggle, .wake] {
            let motion = CharacterAnimator.motion(for: reaction)
            #expect(motion.duration < 1, "\(reaction)")
            #expect(motion.poses.first == CharacterAnimator.Pose(), "\(reaction)")
            #expect(motion.poses.last == CharacterAnimator.Pose(), "\(reaction)")
            for pose in motion.poses {
                #expect(abs(pose.scaleX - 1) <= 0.1, "\(reaction)")
                #expect(abs(pose.scaleY - 1) <= 0.1, "\(reaction)")
                #expect(pose.lift <= 12, "\(reaction)")
                #expect(pose.lift >= 0, "\(reaction)")
            }
        }
        #expect(CharacterAnimator.motion(for: .hop).poses.contains { $0.lift > 0 }, "A hop leaves the ground")
        #expect(CharacterAnimator.motion(for: .hop).poses.contains { $0.scaleY < 1 }, "A hop squashes first")
    }

    @Test func testSleepyAfterTwentyQuietMinutesOnly() {
        typealias A = CharacterAnimator
        #expect(A.sleepyDelay == 20 * 60)
        #expect(!A.shouldGetSleepy(idleFor: 19 * 60, isChatOpen: false, isBubbleShowing: false))
        #expect(A.shouldGetSleepy(idleFor: 20 * 60, isChatOpen: false, isBubbleShowing: false))
        #expect(!A.shouldGetSleepy(idleFor: 60 * 60, isChatOpen: true, isBubbleShowing: false))
        #expect(!A.shouldGetSleepy(idleFor: 60 * 60, isChatOpen: false, isBubbleShowing: true))
    }

    @Test func testSleepyOnlyReplacesIdle() {
        typealias A = CharacterAnimator
        #expect(A.displayedMood(conversation: .idle, isSleepy: true) == .sleepy)
        #expect(A.displayedMood(conversation: .idle, isSleepy: false) == .idle)
    }

    @Test(arguments: [CharacterAnimator.Mood.listening, .thinking, .notification])
    func testSleepyLeavesOtherMoodsAlone(mood: CharacterAnimator.Mood) {
        #expect(CharacterAnimator.displayedMood(conversation: mood, isSleepy: true) == mood)
    }

    @Test func testSleepyEyesAreHalfShutAndTheBobSlows() {
        let sleepy = CharacterAnimator.eyeStyle(for: .sleepy)
        #expect(sleepy.openness < 1)
        #expect(sleepy.openness > 0.1, "Half shut, not shut")
        #expect(CharacterAnimator.bobPeriod(for: .sleepy) == 8)
        #expect(CharacterAnimator.eyeStyle(for: .idle).openness == 1)
    }

    @Test func testSnoozeFloatsSlowlyWithAGap() {
        #expect(CharacterAnimator.snoozeFloat < CharacterAnimator.snoozeCycle)
        #expect(CharacterAnimator.snoozeFloat >= 2)
        #expect(CharacterAnimator.snoozeRise <= 30)
    }

    // 23 October 2026: bigger, bolder letters, one after another.
    @Test func testSnoozeLettersGrowAndAllFitInOneCycle() {
        let sizes = CharacterAnimator.snoozeSizes
        #expect(sizes.count == 3)
        #expect(sizes == sizes.sorted(), "Each letter is bigger than the last")
        #expect((sizes.last ?? 0) >= 24, "The biggest letter is prominent")
        let lastEnds = CharacterAnimator.snoozeStagger * Double(sizes.count - 1) + CharacterAnimator.snoozeFloat
        #expect(lastEnds < CharacterAnimator.snoozeCycle, "A pause before the next round")
    }

    // Milestone 3b, step 2: wander.
    @Test func testWanderWaitsTenMinutes() {
        var generator = SplitMix64(state: 7)
        let delays = (0..<1_000).map { _ in CharacterAnimator.nextWanderDelay(fast: false, using: &generator) }
        #expect(delays.allSatisfy { $0 == 600 })
        #expect((0..<100).map { _ in CharacterAnimator.nextWanderDelay(fast: true, using: &generator) }
            .allSatisfy { $0 <= 3 }, "The UI-test timing is seconds")
    }

    @Test func testWanderOnlyWhenIdleAndAllowed() {
        typealias A = CharacterAnimator
        let moving = A.policy(isVisible: true, isPaused: false, reduceMotion: false)
        #expect(A.shouldWander(isEnabled: true, policy: moving, isChatOpen: false, isBubbleShowing: false,
                                     isDragging: false, isSleepy: false))
        #expect(!A.shouldWander(isEnabled: false, policy: moving, isChatOpen: false, isBubbleShowing: false,
                                      isDragging: false, isSleepy: false))
        #expect(!A.shouldWander(isEnabled: true, policy: moving, isChatOpen: true, isBubbleShowing: false,
                                      isDragging: false, isSleepy: false))
        #expect(!A.shouldWander(isEnabled: true, policy: moving, isChatOpen: false, isBubbleShowing: true,
                                      isDragging: false, isSleepy: false))
        #expect(!A.shouldWander(isEnabled: true, policy: moving, isChatOpen: false, isBubbleShowing: false,
                                      isDragging: true, isSleepy: false))
        #expect(!A.shouldWander(isEnabled: true, policy: moving, isChatOpen: false, isBubbleShowing: false,
                                      isDragging: false, isSleepy: true))
    }

    @Test(arguments: [CharacterAnimator.policy(isVisible: true, isPaused: true, reduceMotion: false),
                      CharacterAnimator.policy(isVisible: true, isPaused: false, reduceMotion: true),
                      CharacterAnimator.policy(isVisible: false, isPaused: false, reduceMotion: false)])
    func testWanderNeedsAMovingPolicy(policy: CharacterAnimator.Policy) {
        #expect(!CharacterAnimator.shouldWander(isEnabled: true, policy: policy, isChatOpen: false, isBubbleShowing: false,
                                                isDragging: false, isSleepy: false))
    }

    @Test func testWanderGoesTheChosenWayWithinTheScreenAndNearHome() throws {
        typealias A = CharacterAnimator
        let screen: ClosedRange<CGFloat> = 0...1_500
        #expect(A.wanderTarget(currentX: 600, homeX: 600, distance: 150, goRight: true, allowedX: screen) == 750)
        #expect(A.wanderTarget(currentX: 600, homeX: 600, distance: 150, goRight: false, allowedX: screen) == 450)
        // Never more than 300 points from home.
        #expect(A.wanderTarget(currentX: 850, homeX: 600, distance: 200, goRight: true, allowedX: screen) == 900)
        // Blocked by the screen edge: it goes the other way.
        let fromEdge = try #require(A.wanderTarget(currentX: 1_495, homeX: 1_450, distance: 100, goRight: true,
                                                    allowedX: screen))
        #expect(fromEdge == 1_395)
        // Already 300 left of home, asked to go further left: it turns back.
        #expect(A.wanderTarget(currentX: 300, homeX: 600, distance: 100, goRight: false, allowedX: screen) == 400)
    }

    @Test func testNoWanderWithoutRoom() {
        typealias A = CharacterAnimator
        #expect(A.wanderTarget(currentX: 0, homeX: 0, distance: 100, goRight: true, allowedX: 0...10) == nil)
        #expect(A.wanderTarget(currentX: .nan, homeX: 0, distance: 100, goRight: true, allowedX: 0...1_000) == nil)
        #expect(A.wanderTarget(currentX: 0, homeX: 5_000, distance: 100, goRight: true, allowedX: 0...1_000) == nil, "Home far off this screen leaves no room")
    }

    @Test func testWanderStaysShortAndSlow() {
        #expect(CharacterAnimator.wanderDistance == 80...240)
        #expect(CharacterAnimator.maxWanderFromHome == 300)
        #expect(CharacterAnimator.wanderDistance.upperBound / CharacterAnimator.wanderSpeed <= 3)
        #expect(CharacterAnimator.wanderSpeed >= CharacterAnimator.walkThreshold, "Fast enough for the legs to walk")
    }
}
