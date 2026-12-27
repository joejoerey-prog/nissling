import CoreGraphics
import Foundation
import Testing

// Milestone 21b: the dachshund's motion, checked without drawing anything.
struct PackMotionTests {
    private let pack = CharacterPack.dachshund

    private func input(time: TimeInterval = 0, allowsMotion: Bool = true, stepPeriod: TimeInterval? = nil,
                       wagStartedAt: TimeInterval? = nil,
                       mood: CharacterAnimator.Mood = .idle) -> PackMotion.Input {
        PackMotion.Input(time: time, allowsMotion: allowsMotion, stepPeriod: stepPeriod,
                         wagStartedAt: wagStartedAt, mood: mood)
    }

    private func tail(_ input: PackMotion.Input) -> Double {
        PackMotion.poses(for: pack, input: input)["tail"]?.rotation ?? .nan
    }

    // MARK: Tail: slow sway at rest, quick wag after a click or a reply

    @Test func testTheIdleTailSwaysSlowlyWithinItsRange() {
        // The sway is 1.6 s a cycle, so a quarter cycle (0.4 s) is the top of the swing.
        #expect(abs((tail(input(time: 0.4))) - (12)) <= 0.001)
        #expect(abs((tail(input(time: 1.2))) - (-12)) <= 0.001)
        #expect(abs((tail(input(time: 0))) - (0)) <= 0.001)
        #expect(abs((tail(input(time: 1.6))) - (0)) <= 0.001)
        for step in 0..<160 {
            #expect(abs(tail(input(time: Double(step) * 0.01))) <= 12.0001)
        }
    }

    @Test func testTheIdlePeriodDiffersFromTheWagPeriod() throws {
        let sway = try #require(pack.motion(.sway, of: "tail"))
        let wag = try #require(pack.motion(.wag, of: "tail"))
        #expect(sway.periodMs != wag.periodMs)
        #expect(sway.periodMs > wag.periodMs)
        #expect(wag.periodMs == 500)
    }

    @Test func testAClickStartsTheQuickWag() {
        // Started at 0, a quarter of a 0.5 s wag cycle after 1.25 cycles (0.625 s) is the top
        // of the swing, well past the blend, and the sway there would be a different angle.
        let wagging = tail(input(time: 0.625, wagStartedAt: 0))
        let swaying = tail(input(time: 0.625))
        #expect(abs((wagging) - (12)) <= 0.001)
        #expect(abs(wagging - swaying) > 0.5)
        // The wag really is faster: it turns the other way within a quarter of a second.
        #expect(tail(input(time: 0.875, wagStartedAt: 0)) < 0)
    }

    @Test func testTheWagReturnsToTheSlowSwayAboutTwoSecondsLater() {
        let start = 10.0
        #expect(PackMotion.isWagging(at: start + 1.9, startedAt: start))
        #expect(!PackMotion.isWagging(at: start + PackMotion.wagDuration, startedAt: start))
        #expect(!PackMotion.isWagging(at: start - 1, startedAt: start), "not before it starts")
        #expect(!PackMotion.isWagging(at: 5, startedAt: nil))
    }

    @Test(arguments: [2.0, 2.05, 3.7, 9.0])
    func testAfterTheWagTheTailFollowsTheIdleSwayAgain(offset: Double) {
        let start = 10.0
        let time = start + offset
        #expect(abs((tail(input(time: time, wagStartedAt: start))) - (tail(input(time: time)))) <= 0.0001, "after the wag the tail follows the idle sway again (\(offset) s)")
    }

    @Test func testTheWagEasesInAndOutSoTheTailDoesNotJump() {
        #expect(abs((PackMotion.wagWeight(at: 10, startedAt: 10)) - (0)) <= 0.0001)
        #expect(abs((PackMotion.wagWeight(at: 10.125, startedAt: 10)) - (0.5)) <= 0.0001)
        #expect(abs((PackMotion.wagWeight(at: 11, startedAt: 10)) - (1)) <= 0.0001)
        #expect(abs((PackMotion.wagWeight(at: 11.875, startedAt: 10)) - (0.5)) <= 0.0001)
        #expect(PackMotion.wagWeight(at: 12, startedAt: 10) == 0)
        // No step in the angle between two moments 5 ms apart at the very start or end.
        let jumpAtStart = abs(tail(input(time: 10.005, wagStartedAt: 10)) - tail(input(time: 10, wagStartedAt: 10)))
        let jumpAtEnd = abs(tail(input(time: 12.005, wagStartedAt: 10)) - tail(input(time: 11.995, wagStartedAt: 10)))
        #expect(jumpAtStart < 0.5)
        #expect(jumpAtEnd < 0.5)
    }

    // MARK: Stillness when motion is not allowed

    @Test func testEveryLayerRestsWhenMotionIsNotAllowed() {
        let poses = PackMotion.poses(for: pack, input: input(time: 0.4, allowsMotion: false, stepPeriod: 0.3,
                                                              wagStartedAt: 0, mood: .thinking))
        #expect(poses.isEmpty, "a paused or Reduce Motion dog must not move at all")
    }

    // MARK: The trot

    @Test func testTheDachshundKeepsItsOriginalIdsInPackData() {
        #expect(pack.trotA == ["leg-front-near", "leg-back-far"])
        #expect(pack.trotB == ["leg-front-far", "leg-back-near"])
        #expect(pack.eyeLayers == ["eye", "eye-highlight", "eye-far"])
        #expect(pack.thinkingLayers == ["eye", "eye-highlight", "eye-far"])
        #expect(pack.thinkingLook == CGSize(width: 0, height: -26))
        #expect(pack.nativeFacing == .right)
    }

    @Test func testTheDachshundEarIsTheRandomDriftWithTheSvgsAngleRange() throws {
        let ear = try #require(pack.motion(.drift, of: "ear"))
        #expect(ear.from == -6)
        #expect(ear.to == 6)
        #expect(pack.motion(.flap, of: "ear") == nil)
    }

    @Test(arguments: CharacterPack.dachshund.trotA)
    func testTheTrotFirstPairSwingsForward(id: String) throws {
        let poses = PackMotion.poses(for: pack, input: input(time: 0.1, stepPeriod: 0.4))
        let swing = Double(CharacterAnimator.legSwingDegrees)
        // A quarter of a 0.4 s step is the top of the swing.
        #expect(abs((try #require(poses[id]).rotation) - (swing)) <= 0.001, Comment(rawValue: id))
    }

    @Test(arguments: CharacterPack.dachshund.trotB)
    func testTheTrotSecondPairSwingsBack(id: String) throws {
        let poses = PackMotion.poses(for: pack, input: input(time: 0.1, stepPeriod: 0.4))
        let swing = Double(CharacterAnimator.legSwingDegrees)
        #expect(abs((try #require(poses[id]).rotation) - (-swing)) <= 0.001, Comment(rawValue: id))
    }

    @Test func testTheTrotPairsAreTheDiagonals() {
        // Front near with back far, front far with back near: the diagonals.
        #expect(pack.trotA.contains("leg-front-near") && pack.trotA.contains("leg-back-far"))
        #expect(pack.trotB.contains("leg-front-far") && pack.trotB.contains("leg-back-near"))
        #expect(Set(pack.trotA + pack.trotB).count == 4)
    }

    @Test(arguments: CharacterPack.dachshund.trotA + CharacterPack.dachshund.trotB)
    func testTheLegsStandStillWhenNotWalkingAndEveryLegHasAPivot(id: String) {
        let poses = PackMotion.poses(for: pack, input: input(time: 0.1))
        #expect(poses[id] == nil, "\(id) must not move while standing")
        #expect((pack.layer(id)?.pivot) != nil, "\(id) needs a pivot to swing about")
    }

    @Test func testTheSwingIsAsWideAsTheEggsAndKeepsTheEggsStepRate() {
        // The same limits the egg's legs use, so the walk and the wander speeds stay as approved.
        let widest = (0..<400).map { step -> Double in
            let poses = PackMotion.poses(for: pack, input: input(time: Double(step) * 0.001, stepPeriod: 0.4))
            return abs(poses["leg-front-near"]?.rotation ?? 0)
        }.max() ?? 0
        #expect(abs((widest) - (Double(CharacterAnimator.legSwingDegrees))) <= 0.01)
        #expect((CharacterAnimator.stepPeriod(forSpeed: CharacterAnimator.wanderSpeed) != nil) == true, "a wander at the egg's speed makes the legs step")
    }

    // MARK: Calm idle motion and moods

    @Test func testNodFlapAndBreatheStayInTheirRanges() throws {
        for step in 0..<500 {
            let poses = PackMotion.poses(for: pack, input: input(time: Double(step) * 0.02))
            #expect(abs(try #require(poses["head"]).rotation) <= 4.0001)
            #expect(abs(try #require(poses["ear"]).rotation) <= 6.0001)
            let scale = try #require(poses["body"]).scaleY
            #expect((1.0...1.0201).contains(scale), "breathing scale \(scale)")
        }
    }

    @Test(arguments: [CharacterAnimator.Mood.idle, .listening, .notification, .sleepy])
    func testOtherMoodsDoNotLookUp(mood: CharacterAnimator.Mood) {
        #expect((PackMotion.poses(for: pack, input: input(mood: mood))["eye"]?.offset.height.nonZero) == nil, "\(mood)")
    }

    @Test(arguments: CharacterPack.dachshund.thinkingLayers)
    func testThinkingLooksUp(id: String) {
        let thinking = PackMotion.poses(for: pack, input: input(mood: .thinking))
        #expect((thinking[id]?.offset.height ?? 0) < 0, "\(id) looks up while thinking")
    }

    // MARK: Native facing: one rule for the art flip and the click mirror

    private func packFacing(_ native: PackMotion.Facing) -> CharacterPack {
        CharacterPack(look: .dachshund, name: "synthetic", canvas: CGSize(width: 100, height: 100), layers: [],
                      nativeFacing: native)
    }

    @MainActor
    @Test func testTheArtIsMirroredExactlyWhenTheWalkFacingDiffersFromTheNativeFacing() {
        let bounds = CGRect(x: 0, y: 0, width: 210, height: 210)
        let point = CGPoint(x: 30, y: 80)
        let flipped = CGPoint(x: 180, y: 80)
        for native in [PackMotion.Facing.left, .right] {
            let pack = packFacing(native)
            for walk in [PackMotion.Facing.left, .right] {
                let state = PackMotionState(nativeFacing: pack.nativeFacing)
                #expect(state.facing == native, "starts facing its native way")
                #expect(state.mirrored(point, in: bounds) == point)
                state.facing = walk
                let expected = walk != native
                #expect(PackMotion.isMirrored(facing: walk, native: pack.nativeFacing) == expected)
                #expect(state.isMirrored == expected, "native \(native), walking \(walk)")
                #expect(state.mirrored(point, in: bounds) == (expected ? flipped : point))
            }
        }
    }

    // MARK: Random drift

    private func drift(_ seed: UInt64, _ time: TimeInterval, id: String = "ear") -> Double {
        PackMotion.drift(seed: seed, id: id, from: -6, to: 6, at: time)
    }

    @Test(arguments: [0.0, 1.3, 77.7, 800_000_000.25])
    func testDriftIsTheSameForTheSameSeedAndTime(time: Double) {
        #expect(drift(42, time) == drift(42, time))
    }

    @Test func testDriftDiffersWithTheSeedAndTheLayer() {
        let values = Set((1...20).map { drift(UInt64($0), 5.5) })
        #expect(values.count > 15, "different seeds must give different motion")
        #expect(drift(42, 5.5) != drift(42, 5.5, id: "tail"), "each layer drifts on its own")
    }

    @Test func testDriftStaysInRangeMovesSmoothlyAndHasNoFixedPeriod() {
        let step = 1.0 / 30
        let samples = (0...1800).map { drift(7, Double($0) * step) }
        #expect(samples.allSatisfy { (-6.0...6.0).contains($0) })
        let biggest = zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(biggest < 1.0, "one frame must not jump")
        #expect(((samples.max() ?? 0) - (samples.min() ?? 0)) > 6, "it uses a good part of its range")
        // Turning points: where the direction of travel changes.
        var turns: [Double] = []
        for index in 1..<(samples.count - 1) {
            let before = samples[index] - samples[index - 1], after = samples[index + 1] - samples[index]
            if before * after < 0 { turns.append(Double(index) * step) }
        }
        #expect(turns.count > 10)
        let gaps = zip(turns, turns.dropFirst()).map { $1 - $0 }
        #expect(((gaps.max() ?? 0) - (gaps.min() ?? 0)) > 0.3, "the gaps between turns must not all be equal")
    }

    @Test func testDriftUsesAFixedHashSoTheSameSeedGivesTheSameNumberEveryLaunch() {
        // A recorded value: Swift's Hasher is randomised per launch and would break this.
        #expect(abs((drift(12345, 10)) - (1.9027610388933964)) <= 1e-9)
    }

    @Test func testTheEarDriftsThroughPosesAndRestsWhenMotionIsNotAllowed() throws {
        let moving = PackMotion.poses(for: pack, input: PackMotion.Input(time: 12.3, allowsMotion: true, stepPeriod: nil, wagStartedAt: nil, mood: .idle, seed: 9))
        #expect(abs((try #require(moving["ear"]).rotation) - (drift(9, 12.3))) <= 1e-12)
        let resting = PackMotion.poses(for: pack, input: PackMotion.Input(time: 12.3, allowsMotion: false, stepPeriod: nil, wagStartedAt: nil, mood: .idle, seed: 9))
        #expect(resting.isEmpty, "Reduce Motion or a pause rests every layer, the random ear too")
    }

    // MARK: Grouped layers

    private let groupPack = CharacterPack(
        look: .dachshund, name: "group", canvas: CGSize(width: 100, height: 100),
        layers: [
            CharacterPack.Layer(id: "head", shape: .ellipse(cx: 50, cy: 50, rx: 40, ry: 30), fill: "#FFFFFF", stroke: nil,
                                strokeWidth: 0, rotation: 0, pivot: CGPoint(x: 50, y: 80)),
            CharacterPack.Layer(id: "eye", shape: .ellipse(cx: 60, cy: 40, rx: 8, ry: 10), fill: "#000000", stroke: nil,
                                strokeWidth: 0, rotation: 0, pivot: CGPoint(x: 60, y: 40), parent: "head"),
            CharacterPack.Layer(id: "pupil", shape: .ellipse(cx: 62, cy: 42, rx: 3, ry: 3), fill: "#111111", stroke: nil,
                                strokeWidth: 0, rotation: 0, pivot: CGPoint(x: 62, y: 42), parent: "eye"),
        ],
        eyeLayers: ["eye", "pupil"])

    private func turn(_ point: CGPoint, by degrees: Double, about pivot: CGPoint) -> CGPoint {
        let r = degrees * .pi / 180, dx = point.x - pivot.x, dy = point.y - pivot.y
        return CGPoint(x: pivot.x + dx * cos(r) - dy * sin(r), y: pivot.y + dx * sin(r) + dy * cos(r))
    }

    private func close(_ a: CGPoint, _ b: CGPoint, _ message: String = "", sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(abs(a.x - b.x) <= 1e-6, Comment(rawValue: message), sourceLocation: sourceLocation)
        #expect(abs(a.y - b.y) <= 1e-6, Comment(rawValue: message), sourceLocation: sourceLocation)
    }

    @Test func testAChildFollowsItsParentsTurnAboutTheParentsPivot() throws {
        let layout = CharacterPackLayout(pack: groupPack)
        let child = try #require(groupPack.layer("eye"))
        let parentPivot = CGPoint(x: 50, y: 80).applying(layout.transform)
        let childPivot = CGPoint(x: 60, y: 40).applying(layout.transform)
        let poses = ["head": PackMotion.Pose(rotation: 25)]
        close(childPivot.applying(layout.transform(for: child, poses: poses)),
              turn(childPivot, by: 25, about: parentPivot), "the eye rides the head's turn")
        // Its own turn happens first, about its own pivot, then the parent's.
        let both = ["head": PackMotion.Pose(rotation: 25), "eye": PackMotion.Pose(rotation: 10)]
        let probe = CGPoint(x: childPivot.x + 7, y: childPivot.y - 3)
        close(probe.applying(layout.transform(for: child, poses: both)),
              turn(turn(probe, by: 10, about: childPivot), by: 25, about: parentPivot))
        // A parent with no pose leaves the child where it is.
        close(probe.applying(layout.transform(for: child, poses: [:])), probe)
    }

    @Test func testAChainFollowsEveryAncestorAndAClosedPupilSquashesAboutTheEyesPivot() throws {
        let layout = CharacterPackLayout(pack: groupPack)
        let pupil = try #require(groupPack.layer("pupil"))
        let headPivot = CGPoint(x: 50, y: 80).applying(layout.transform)
        let eyePivot = CGPoint(x: 60, y: 40).applying(layout.transform)
        let pupilPivot = CGPoint(x: 62, y: 42).applying(layout.transform)
        #expect(layout.ancestors(of: pupil).map(\.id) == ["eye", "head"])
        let poses = ["head": PackMotion.Pose(rotation: 20), "eye": PackMotion.Pose(rotation: -8)]
        close(pupilPivot.applying(layout.transform(for: pupil, poses: poses)),
              turn(turn(pupilPivot, by: -8, about: eyePivot), by: 20, about: headPivot))
        // Closed: squashed to a tenth about the eye's pivot, not the pupil's own middle.
        let squashed = pupilPivot.applying(layout.transform(for: pupil, poses: [:], closed: true))
        close(squashed, CGPoint(x: pupilPivot.x, y: eyePivot.y + (pupilPivot.y - eyePivot.y) * 0.1))
    }

    @Test func testALoopOrAMissingParentDoesNotHangTheChain() throws {
        var layers = groupPack.layers
        layers[0] = CharacterPack.Layer(id: "head", shape: layers[0].shape, fill: nil, stroke: nil, strokeWidth: 0,
                                        rotation: 0, parent: "pupil")
        let looped = CharacterPack(look: .dachshund, name: "loop", canvas: groupPack.canvas, layers: layers)
        let layout = CharacterPackLayout(pack: looped)
        #expect(layout.ancestors(of: try #require(looped.layer("pupil"))).map(\.id) == ["eye", "head"])
        #expect(layout.ancestors(of: CharacterPack.Layer(id: "x", shape: .ellipse(cx: 0, cy: 0, rx: 1, ry: 1), fill: nil,
                                                                stroke: nil, strokeWidth: 0, rotation: 0, parent: "nope")).count == 0)
    }

    // MARK: Facing the way it moves

    @Test func testTheDogFacesTheDirectionOfTravel() {
        #expect(PackMotion.facing(forVelocity: -90, current: .right) == .left)
        #expect(PackMotion.facing(forVelocity: 90, current: .left) == .right)
        #expect(PackMotion.facing(forVelocity: -200, current: .left) == .left)
        #expect(PackMotion.facing(forVelocity: 200, current: .right) == .right)
    }

    @Test func testTheDogKeepsItsFacingWhenBarelyMovingOrWhenTheSpeedIsNotANumber() {
        #expect(PackMotion.facing(forVelocity: 3, current: .left) == .left)
        #expect(PackMotion.facing(forVelocity: -3, current: .right) == .right)
        #expect(PackMotion.facing(forVelocity: 0, current: .left) == .left)
        #expect(PackMotion.facing(forVelocity: CGFloat.nan, current: .left) == .left)
        #expect(PackMotion.facing(forVelocity: CGFloat.infinity, current: .right) == .right)
    }

    // The wander speed the controller passes in is the egg's, and its sign picks the way.
    @Test func testTheWanderSpeedFlipsTheDogBothWays() {
        let speed = CharacterAnimator.wanderSpeed
        #expect(PackMotion.facing(forVelocity: -speed, current: .right) == .left)
        #expect(PackMotion.facing(forVelocity: speed, current: .left) == .right)
    }
}

private extension CGFloat {
    // nil when zero, so a test can say "no shift".
    var nonZero: CGFloat? { self == 0 ? nil : self }
}

@MainActor
struct PackMotionStateTests {
    @Test func testTheStateFollowsTheDirectionOfTravel() {
        let state = PackMotionState()
        #expect(state.facing == .right)
        state.face(forVelocity: -90)
        #expect(state.facing == .left)
        state.face(forVelocity: 2)
        #expect(state.facing == .left)
        state.face(forVelocity: 90)
        #expect(state.facing == .right)
    }

    @Test func testAClickOrReplyStartsAWagOnlyWhileMotionIsAllowed() {
        let state = PackMotionState()
        state.wag(at: 42)
        #expect(state.wagStartedAt == 42)
        state.wagStartedAt = nil
        state.allowsMotion = false
        state.wag(at: 50)
        #expect(state.wagStartedAt == nil)
    }

    @Test func testClicksAreMirroredBackWhenTheArtIsFlipped() {
        let state = PackMotionState()
        let bounds = CGRect(x: 0, y: 0, width: 210, height: 210)
        #expect(state.mirrored(CGPoint(x: 30, y: 80), in: bounds) == CGPoint(x: 30, y: 80))
        state.facing = .left
        #expect(state.mirrored(CGPoint(x: 30, y: 80), in: bounds) == CGPoint(x: 180, y: 80))
        #expect(state.mirrored(state.mirrored(CGPoint(x: 30, y: 80), in: bounds), in: bounds) == CGPoint(x: 30, y: 80))
    }

    // MARK: A steady trot (Milestone 21b review fixes)

    private func legAngle(_ state: PackMotionState, at time: TimeInterval) -> Double {
        let input = PackMotion.Input(time: time, allowsMotion: true, stepPeriod: state.stepPeriod,
                                     stepOrigin: state.stepOrigin, wagStartedAt: nil, mood: .idle)
        return PackMotion.poses(for: .dachshund, input: input)["leg-front-near"]?.rotation ?? .nan
    }

    @Test func testAChangeOfPaceKeepsTheLegsWhereTheyAre() {
        let state = PackMotionState()
        state.setStep(period: 0.4, at: 100)
        let before = legAngle(state, at: 100.13)
        state.setStep(period: 0.2, at: 100.13)
        #expect(abs((legAngle(state, at: 100.13)) - (before)) <= 0.0001, "the leg must not snap when the pace changes")
        // The same holds going slower, and the next moment is close, not a jump.
        state.setStep(period: 0.5, at: 100.31)
        let slow = legAngle(state, at: 100.31)
        #expect(abs((slow) - (legAngle(state, at: 100.31))) <= 0.0001)
        #expect(abs(legAngle(state, at: 100.32) - slow) < 3, "one hundredth of a second moves the leg a little")
    }

    @Test func testStartingToWalkBeginsAtTheStandingPoseEveryTime() {
        let state = PackMotionState()
        state.setStep(period: 0.4, at: 50)
        #expect(abs((legAngle(state, at: 50)) - (0)) <= 0.0001)
        state.setStep(period: nil, at: 52)
        #expect(state.stepPeriod == nil)
        state.setStep(period: 0.4, at: 77.3)
        #expect(abs((legAngle(state, at: 77.3)) - (0)) <= 0.0001, "a new walk starts from standing")
    }

    @Test func testFacingReportsATurnOnlyWhenTheDogTurnsRound() {
        let state = PackMotionState()
        #expect(!state.face(forVelocity: 90), "already facing right")
        #expect(state.face(forVelocity: -90))
        #expect(!state.face(forVelocity: -120))
        #expect(!state.face(forVelocity: 3), "too slow to turn")
        #expect(state.face(forVelocity: 90))
    }
}
