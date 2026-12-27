import CoreGraphics
import Foundation

// Timing and on/off rules for Vexi's idle animation, kept free of UI code so they can
// be unit tested. The companion window applies them with Core Animation and SwiftUI.
enum CharacterAnimator {
    // A gentle vertical bob: up by the amplitude and back over one period.
    static let bobAmplitude: CGFloat = 2
    static let bobPeriod: TimeInterval = 4

    // The idle jelly wobble: the body gets this much wider and shorter, then back, over
    // one period, on top of the bob. It follows the bob's rules (Policy.bob).
    static let wobbleAmount: CGFloat = 0.036
    static let wobblePeriod: TimeInterval = 3

    // Dragging: the body leans and stretches with horizontal speed, both capped, and the
    // legs step faster as the drag speeds up. Also governed by Policy.bob.
    static let maxLeanDegrees: CGFloat = 10
    static let maxStretch: CGFloat = 0.18
    static let fullLeanSpeed: CGFloat = 1200   // points per second
    static let walkThreshold: CGFloat = 40     // slower than this, the legs stand still
    static let stepPeriods: ClosedRange<TimeInterval> = 0.18...0.5
    static let legSwingDegrees: CGFloat = 14
    // Letting go: a bouncy spring that wobbles a few times, then slowly settles.
    static let settleStiffness: CGFloat = 140
    static let settleDamping: CGFloat = 3

    struct Lean: Equatable {
        let degrees: CGFloat   // positive leans right
        let stretch: CGFloat   // extra width; height shrinks by the same share
    }

    static func lean(forHorizontalSpeed speed: CGFloat) -> Lean {
        guard speed.isFinite else { return Lean(degrees: 0, stretch: 0) }
        let share = max(-1, min(1, speed / fullLeanSpeed))
        return Lean(degrees: share * maxLeanDegrees, stretch: abs(share) * maxStretch)
    }

    // One full step (both legs) per period; nil means stand still.
    static func stepPeriod(forSpeed speed: CGFloat) -> TimeInterval? {
        guard speed.isFinite, speed >= walkThreshold else { return nil }
        let share = TimeInterval(min(1, (speed - walkThreshold) / (fullLeanSpeed - walkThreshold)))
        return stepPeriods.upperBound - share * (stepPeriods.upperBound - stepPeriods.lowerBound)
    }

    static let blinkDuration: TimeInterval = 0.12
    static let blinkInterval: ClosedRange<TimeInterval> = 3...7

    struct Policy: Equatable {
        let bob: Bool
        let blink: Bool
        // Milestone 3b: the talking mouth, the one-off reactions and the floating "z"
        // follow the bob's rules.
        var talk: Bool { bob }
        var react: Bool { bob }
        // Step 2: wandering, too.
        var wander: Bool { bob }
    }

    // Milestone 3b, step 2: now and then Vexi walks a short way left or right by itself,
    // staying on screen and near the home spot you last dragged it to.
    // Every ten minutes while idle (the user's tuning, 23 October 2026; was 4 to 10).
    static let wanderInterval: ClosedRange<TimeInterval> = 600...600
    // UI tests only (with --vexi-fast-wander), so a wander happens within seconds.
    static let testWanderInterval: ClosedRange<TimeInterval> = 2...3
    static let wanderDistance: ClosedRange<CGFloat> = 80...240
    static let maxWanderFromHome: CGFloat = 300
    static let wanderSpeed: CGFloat = 90  // points per second, a slow walk
    // A walk shorter than this isn't worth taking.
    static let shortestWander: CGFloat = 20

    static func nextWanderDelay<Generator: RandomNumberGenerator>(fast: Bool, using generator: inout Generator) -> TimeInterval {
        TimeInterval.random(in: fast ? testWanderInterval : wanderInterval, using: &generator)
    }

    // Vexi wanders only when it's idle: switch on, motion allowed, chat and bubble closed,
    // not being dragged and not sleepy.
    static func shouldWander(isEnabled: Bool, policy: Policy, isChatOpen: Bool, isBubbleShowing: Bool,
                             isDragging: Bool, isSleepy: Bool) -> Bool {
        isEnabled && policy.wander && !isChatOpen && !isBubbleShowing && !isDragging && !isSleepy
    }

    // Where a walk of the given distance ends, as the window's new left edge: the chosen
    // way first, the other way if that's blocked, kept within the screen (allowedX) and
    // within maxWanderFromHome of home. Nil when there's no room to walk.
    static func wanderTarget(currentX: CGFloat, homeX: CGFloat, distance: CGFloat, goRight: Bool,
                             allowedX: ClosedRange<CGFloat>) -> CGFloat? {
        guard currentX.isFinite, homeX.isFinite, distance.isFinite else { return nil }
        let lower = max(homeX - maxWanderFromHome, allowedX.lowerBound)
        let upper = min(homeX + maxWanderFromHome, allowedX.upperBound)
        guard lower <= upper else { return nil }
        for right in [goRight, !goRight] {
            let target = min(upper, max(lower, currentX + (right ? distance : -distance)))
            if abs(target - currentX) >= shortestWander { return target }
        }
        return nil
    }

    // Nothing animates while hidden or paused. Reduce Motion stops the bob, the large
    // motion, but keeps the brief blink.
    static func policy(isVisible: Bool, isPaused: Bool, reduceMotion: Bool) -> Policy {
        guard isVisible, !isPaused else { return Policy(bob: false, blink: false) }
        return Policy(bob: !reduceMotion, blink: true)
    }

    static func nextBlinkDelay<Generator: RandomNumberGenerator>(using generator: inout Generator) -> TimeInterval {
        TimeInterval.random(in: blinkInterval, using: &generator)
    }

    // What Vexi is doing in the conversation, shown through its eyes.
    enum Mood: Equatable, Sendable {
        case idle, listening, thinking, notification
        // Milestone 3b: nobody has clicked, dragged or chatted to Vexi for a while.
        case sleepy
    }

    // Sleepy only replaces idle: any conversation mood wins.
    static func displayedMood(conversation: Mood, isSleepy: Bool) -> Mood {
        isSleepy && conversation == .idle ? .sleepy : conversation
    }

    // Vexi gets sleepy after 20 minutes without a click, a drag or a chat, but not while
    // the chat or a bubble is showing; then it checks again a minute later.
    static let sleepyDelay: TimeInterval = 20 * 60
    static let sleepyRecheck: TimeInterval = 60

    static func shouldGetSleepy(idleFor: TimeInterval, isChatOpen: Bool, isBubbleShowing: Bool) -> Bool {
        idleFor >= sleepyDelay && !isChatOpen && !isBubbleShowing
    }

    // The talking mouth: it opens and closes a few times while a bubble line appears.
    // Each value is the mouth's height scale, from its top edge.
    static let talkDuration: TimeInterval = 1.5
    static let talkScales: [CGFloat] = [1, 1.7, 0.9, 1.6, 1, 1.5, 0.95, 1.4, 1]

    // One-off reactions, each under a second: a squash-and-hop before a jab, a happy
    // bounce when a reply lands with the chat closed, a jiggle on a click, and a stretch
    // when Vexi wakes up.
    enum Reaction: Equatable, Sendable {
        case hop, bounce, jiggle, wake
    }

    struct Pose: Equatable {
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var lift: CGFloat = 0  // points up
    }

    struct ReactionMotion: Equatable {
        let duration: TimeInterval
        // Evenly spaced poses, starting and ending at rest.
        let poses: [Pose]
    }

    static func motion(for reaction: Reaction) -> ReactionMotion {
        switch reaction {
        case .hop:
            ReactionMotion(duration: 0.6, poses: [
                Pose(), Pose(scaleX: 1.08, scaleY: 0.9), Pose(scaleX: 0.95, scaleY: 1.08, lift: 10),
                Pose(scaleX: 0.98, scaleY: 1.03, lift: 4), Pose(scaleX: 1.05, scaleY: 0.95), Pose(),
            ])
        case .bounce:
            ReactionMotion(duration: 0.7, poses: [
                Pose(), Pose(lift: 6), Pose(scaleX: 1.03, scaleY: 0.97), Pose(lift: 3), Pose(),
            ])
        case .jiggle:
            ReactionMotion(duration: 0.5, poses: [
                Pose(), Pose(scaleX: 1.07, scaleY: 0.94), Pose(scaleX: 0.96, scaleY: 1.04),
                Pose(scaleX: 1.03, scaleY: 0.98), Pose(),
            ])
        case .wake:
            ReactionMotion(duration: 0.8, poses: [
                Pose(), Pose(scaleX: 0.95, scaleY: 1.07, lift: 2), Pose(scaleX: 1.04, scaleY: 0.97), Pose(),
            ])
        }
    }

    // The floating "z z Z" while sleepy: three letters, each bigger than the last,
    // climbing up and to the right off Vexi's head one after another, then fading, then
    // a pause before the next round. Made bigger and bolder on 23 October 2026.
    static let snoozeFloat: TimeInterval = 2.6
    static let snoozeCycle: TimeInterval = 6
    static let snoozeStagger: TimeInterval = 0.7
    static let snoozeRise: CGFloat = 26
    static let snoozeSizes: [CGFloat] = [17, 22, 28]

    // Thinking wins while a reply is awaited; an unread reply shows only while the chat
    // is closed; listening means the chat is open and something is typed.
    static func mood(chatOpen: Bool, isTyping: Bool, isAwaitingReply: Bool, hasUnreadReply: Bool) -> Mood {
        if isAwaitingReply { return .thinking }
        if hasUnreadReply, !chatOpen { return .notification }
        if chatOpen, isTyping { return .listening }
        return .idle
    }

    // Thinking and sleepy slow the bob; every other mood keeps the Milestone 3 period.
    static func bobPeriod(for mood: Mood) -> TimeInterval {
        switch mood {
        case .thinking: 6
        case .sleepy: 8
        case .idle, .listening, .notification: bobPeriod
        }
    }

    struct EyeStyle: Equatable {
        let scale: CGFloat
        let offset: CGSize  // SwiftUI points; negative height is up
        // How open the eyes are; below 1 they're half shut.
        var openness: CGFloat = 1
    }

    // Small, static changes to the eyes; idle leaves the approved drawing untouched.
    static func eyeStyle(for mood: Mood) -> EyeStyle {
        switch mood {
        case .listening: EyeStyle(scale: 1.1, offset: .zero)
        case .thinking: EyeStyle(scale: 1, offset: CGSize(width: 4, height: -4))
        case .sleepy: EyeStyle(scale: 1, offset: CGSize(width: 0, height: 3), openness: 0.4)
        case .idle, .notification: EyeStyle(scale: 1, offset: .zero)
        }
    }
}
