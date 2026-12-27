import CoreGraphics
import Foundation
import Observation

// Milestone 21b: how a pack look moves. PackMotion is pure: from the time and a small
// input it gives each layer's pose, so tests can check the motion without drawing.
// PackMotionState is what the window controller updates and PackCharacterView reads.
enum PackMotion {
    enum Facing: Equatable, Sendable { case right, left }

    // One layer's pose: a turn in degrees and a vertical scale, both about the layer's
    // pivot, and a shift in pack units (y points down).
    struct Pose: Equatable, Sendable {
        var rotation: Double = 0
        var scaleY: Double = 1
        var offset: CGSize = .zero
    }

    struct Input: Equatable, Sendable {
        var time: TimeInterval
        // False while hidden, paused or under Reduce Motion: every layer then rests.
        var allowsMotion: Bool
        // One full step of the walk, or nil when standing.
        var stepPeriod: TimeInterval?
        // The moment the current stride began, so a change of pace keeps the legs where they are.
        var stepOrigin: TimeInterval = 0
        // When the last click or new reply started a wag.
        var wagStartedAt: TimeInterval?
        var mood: CharacterAnimator.Mood
        // Picks this launch's random drift (see `drift`); tests pass a fixed one.
        var seed: UInt64 = 0
    }

    // A wag lasts about two seconds, then the tail goes back to its slow sway. The change
    // eases in and out over a quarter of a second so the tail does not jump.
    static let wagDuration: TimeInterval = 2
    static let wagBlend: TimeInterval = 0.25
    // A slower sideways speed than this (points per second) keeps the way the dog faces.
    static let faceThreshold: CGFloat = 8
    // Drift knots are about 1.6 s apart, each moved by up to 0.4 s either way, so two
    // neighbouring knots are 0.8 to 2.4 s apart.
    static let driftSpacing: TimeInterval = 1.6
    static let driftJitter: TimeInterval = 0.4

    // The one rule for the art flip: it is mirrored when the character faces the other
    // way from the way its drawing faces as made.
    static func isMirrored(facing: Facing, native: Facing) -> Bool { facing != native }

    static func facing(forVelocity dx: CGFloat, current: Facing) -> Facing {
        guard dx.isFinite, abs(dx) >= faceThreshold else { return current }
        return dx < 0 ? .left : .right
    }

    static func isWagging(at time: TimeInterval, startedAt: TimeInterval?) -> Bool {
        guard let startedAt else { return false }
        let elapsed = time - startedAt
        return elapsed >= 0 && elapsed < wagDuration
    }

    // 0 for the slow sway and 1 for the full wag, easing in and out at the ends.
    static func wagWeight(at time: TimeInterval, startedAt: TimeInterval?) -> Double {
        guard isWagging(at: time, startedAt: startedAt), let startedAt else { return 0 }
        let elapsed = time - startedAt
        let rampIn = min(1, elapsed / wagBlend)
        let rampOut = min(1, (wagDuration - elapsed) / wagBlend)
        return min(rampIn, rampOut)
    }

    // The motion's value at a time: it swings about the middle of its range.
    static func value(of motion: CharacterPack.Motion, at time: TimeInterval) -> Double {
        let middle = (motion.from + motion.to) / 2
        let half = (motion.to - motion.from) / 2
        guard motion.periodMs > 0 else { return middle }
        return middle + half * sin(2 * .pi * time / (motion.periodMs / 1000))
    }

    // MARK: Random drift

    // SplitMix64 finaliser, and FNV-1a of the id: both stable across launches (Swift's
    // Hasher is not, so it is never used here).
    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private static func fnv1a(_ text: String) -> UInt64 {
        text.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
    }

    // A number in 0..<1 for a knot of a layer; `salt` tells the time jitter from the target.
    private static func unit(seed: UInt64, id: String, knot: Int, salt: UInt64) -> Double {
        let key = mix(seed ^ fnv1a(id)) ^ mix(UInt64(bitPattern: Int64(knot)) &* 2 &+ salt)
        return Double(mix(key) >> 11) / Double(1 << 53)
    }

    // Where a knot falls in time and the value it aims for.
    private static func knot(seed: UInt64, id: String, index: Int, from: Double, to: Double) -> (time: TimeInterval, value: Double) {
        let jitter = (unit(seed: seed, id: id, knot: index, salt: 0) - 0.5) * 2 * driftJitter
        let value = from + (to - from) * unit(seed: seed, id: id, knot: index, salt: 1)
        return (Double(index) * driftSpacing + jitter, value)
    }

    // A gentle random value between `from` and `to`, with no period: pure and stateless, so
    // the same seed, layer and time always give the same number. It eases (smoothstep)
    // between random targets that sit at random times, so it never jumps.
    static func drift(seed: UInt64, id: String, from: Double, to: Double, at time: TimeInterval) -> Double {
        guard time.isFinite else { return (from + to) / 2 }
        let k = Int((time / driftSpacing).rounded(.down))
        var a = knot(seed: seed, id: id, index: k, from: from, to: to)
        var b = knot(seed: seed, id: id, index: k + 1, from: from, to: to)
        if time < a.time {
            b = a
            a = knot(seed: seed, id: id, index: k - 1, from: from, to: to)
        } else if time >= b.time {
            a = b
            b = knot(seed: seed, id: id, index: k + 2, from: from, to: to)
        }
        let u = min(1, max(0, (time - a.time) / (b.time - a.time)))
        return a.value + (b.value - a.value) * (u * u * (3 - 2 * u))
    }

    static func poses(for pack: CharacterPack, input: Input) -> [String: Pose] {
        var poses: [String: Pose] = [:]
        guard input.allowsMotion else { return poses }

        // The tail: the slow sway, blended into the quick wag after a click or a reply.
        if let sway = pack.motion(.sway, of: "tail") {
            var rotation = value(of: sway, at: input.time)
            if let wag = pack.motion(.wag, of: "tail") {
                let weight = wagWeight(at: input.time, startedAt: input.wagStartedAt)
                rotation = rotation * (1 - weight) + value(of: wag, at: input.time) * weight
            }
            poses["tail"] = Pose(rotation: rotation)
        }
        // The calm idle motions: nod, ear flap or drift, and breathing.
        for kind in [CharacterPack.Motion.Kind.nod, .tilt, .flap, .drift, .breathe] {
            for layer in pack.layers {
                guard let motion = layer.motions.first(where: { $0.kind == kind }) else { continue }
                let current = kind == .drift
                    ? drift(seed: input.seed, id: layer.id, from: motion.from, to: motion.to, at: input.time)
                    : value(of: motion, at: input.time)
                poses[layer.id] = motion.property == .rotate ? Pose(rotation: current) : Pose(scaleY: current)
            }
        }
        // The trot.
        if let period = input.stepPeriod, period > 0 {
            let swing = Double(CharacterAnimator.legSwingDegrees) * sin(2 * .pi * (input.time - input.stepOrigin) / period)
            for id in pack.trotA { poses[id] = Pose(rotation: swing) }
            for id in pack.trotB { poses[id] = Pose(rotation: -swing) }
        }
        // Looking up while thinking.
        if input.mood == .thinking {
            for id in pack.thinkingLayers { poses[id] = Pose(offset: pack.thinkingLook) }
        }
        return poses
    }
}

// What the window controller tells the dachshund: whether it may move, how fast it is
// stepping, which way it faces, and when the last wag began.
@MainActor
@Observable
final class PackMotionState {
    var allowsMotion = true
    private(set) var stepPeriod: TimeInterval?
    private(set) var stepOrigin: TimeInterval = 0
    var facing: PackMotion.Facing
    var wagStartedAt: TimeInterval?
    // The way the pack's drawing faces as made, and this launch's drift seed.
    let nativeFacing: PackMotion.Facing
    let seed: UInt64

    init(nativeFacing: PackMotion.Facing = .right, seed: UInt64 = .random(in: .min ... .max)) {
        self.nativeFacing = nativeFacing
        self.seed = seed
        facing = nativeFacing
    }

    nonisolated static func now() -> TimeInterval { Date().timeIntervalSinceReferenceDate }

    // A click or a new reply.
    func wag(at time: TimeInterval = PackMotionState.now()) {
        guard allowsMotion else { return }
        wagStartedAt = time
    }

    // Starting to walk begins at the standing pose; a change of pace carries on from where the
    // legs are, so no leg snaps to a new angle.
    func setStep(period: TimeInterval?, at time: TimeInterval = PackMotionState.now()) {
        if let old = stepPeriod, old > 0, let new = period, new > 0 {
            stepOrigin = time - (time - stepOrigin) / old * new
        } else if period != nil {
            stepOrigin = time
        }
        stepPeriod = period
    }

    // True when the dog turned round, so the click area needs to follow it.
    @discardableResult
    func face(forVelocity dx: CGFloat) -> Bool {
        let before = facing
        facing = PackMotion.facing(forVelocity: dx, current: facing)
        return facing != before
    }

    // True when the art is flipped: it faces the other way from its native facing.
    var isMirrored: Bool { PackMotion.isMirrored(facing: facing, native: nativeFacing) }

    // A point on the panel as the unflipped drawing sees it: the art is mirrored about the
    // panel's middle when the character faces away from its native facing, so a click is
    // mirrored back.
    func mirrored(_ point: CGPoint, in bounds: CGRect) -> CGPoint {
        isMirrored ? CGPoint(x: 2 * bounds.midX - point.x, y: point.y) : point
    }
}
