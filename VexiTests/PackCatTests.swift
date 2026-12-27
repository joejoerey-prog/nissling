import AppKit
import SwiftUI
import Foundation
import Testing

// (Named "Pack..." so it runs after EggBaselineTests: pack renders run before it upset the egg glass.)
// Milestone 21c step B: the tuxedo cat uses the shared pack mechanism. These tests check its
// data, its motion, how it faces, and that it draws and reacts like the dachshund.
@MainActor
struct PackCatTests {
    private let cat = CharacterPack.cat

    private func input(time: TimeInterval = 0, allowsMotion: Bool = true, stepPeriod: TimeInterval? = nil,
                       mood: CharacterAnimator.Mood = .idle, seed: UInt64 = 5) -> PackMotion.Input {
        PackMotion.Input(time: time, allowsMotion: allowsMotion, stepPeriod: stepPeriod,
                         wagStartedAt: nil, mood: mood, seed: seed)
    }

    // MARK: Data

    @Test func testTheCatIsALookWithALabelAndFacesLeftAsDrawn() {
        #expect(CharacterPack.pack(for: .cat) == cat)
        #expect(CharacterLook.cat.displayName == "Cat")
        #expect(CharacterLook.cat.accessibilityLabel == "Nissling, a black and white cat companion")
        #expect(cat.nativeFacing == .left)
        #expect(cat.canvas == CGSize(width: 940, height: 885))
        let ids = cat.layers.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect((cat.layer("eye-left")?.fill) == "#C5C94F")
    }

    @Test(arguments: CharacterPack.cat.layers)
    func testEveryLayerParentExists(layer: CharacterPack.Layer) {
        let ids = Set(cat.layers.map(\.id))
        if let parent = layer.parent { #expect(ids.contains(parent), Comment(rawValue: layer.id)) }
    }

    @Test(arguments: CharacterPack.cat.eyeLayers + CharacterPack.cat.thinkingLayers + CharacterPack.cat.trotA + CharacterPack.cat.trotB)
    func testEveryEyeThinkingAndTrotLayerIsALayer(id: String) {
        let ids = Set(cat.layers.map(\.id))
        #expect(ids.contains(id), Comment(rawValue: id))
    }

    @Test func testTheCatsEyeAndPawLayersAreWiredToTheirParents() {
        #expect(cat.eyeLayers.count == 6)
        #expect((cat.layer("paw-front-near")?.parent) == "leg-front-near")
        #expect((cat.layer("eye-right-pupil")?.parent) == "eye-right")
        #expect((cat.layer("eye-right")?.parent) == "head")
    }

    @Test func testEveryMovingCatLayerHasAPivot() {
        for layer in cat.layers where !layer.motions.isEmpty {
            #expect(layer.pivot != nil, "\(layer.id) moves but has no pivot")
        }
    }

    // MARK: Motion

    @Test(arguments: CharacterPack.cat.trotA)
    func testTheCatsFirstLegPairSwingsForwardWhileWalking(id: String) throws {
        let poses = PackMotion.poses(for: cat, input: input(time: 0.1, stepPeriod: 0.4))
        let swing = Double(CharacterAnimator.legSwingDegrees)
        #expect(abs((try #require(poses[id]).rotation) - (swing)) <= 0.001, Comment(rawValue: id))
    }

    @Test(arguments: CharacterPack.cat.trotB)
    func testTheCatsSecondLegPairSwingsBackWhileWalking(id: String) throws {
        let poses = PackMotion.poses(for: cat, input: input(time: 0.1, stepPeriod: 0.4))
        let swing = Double(CharacterAnimator.legSwingDegrees)
        #expect(abs((try #require(poses[id]).rotation) - (-swing)) <= 0.001, Comment(rawValue: id))
    }

    @Test func testTheCatsStandingLegsRest() {
        #expect(PackMotion.poses(for: cat, input: input(time: 0.1))["leg-front-near"] == nil, "standing legs rest")
    }

    @Test func testAPawFollowsItsLegsTurnAboutTheLegPivot() throws {
        let layout = CharacterPackLayout(pack: cat)
        let paw = try #require(cat.layer("paw-front-near"))
        let legPivot = CGPoint(x: 330, y: 650).applying(layout.transform)
        let point = CGPoint(x: 330, y: 785).applying(layout.transform)
        let poses = ["leg-front-near": PackMotion.Pose(rotation: 20)]
        let moved = point.applying(layout.transform(for: paw, poses: poses))
        let r = 20.0 * .pi / 180
        let dx = point.x - legPivot.x, dy = point.y - legPivot.y
        #expect(abs((moved.x) - (legPivot.x + dx * cos(r) - dy * sin(r))) <= 1e-6)
        #expect(abs((moved.y) - (legPivot.y + dx * sin(r) + dy * cos(r))) <= 1e-6)
    }

    @Test func testTheCatsEarsDriftInTheirOwnRangesAndRepeatForTheSameSeed() throws {
        var leftSpread = 0.0, rightSpread = 0.0
        for step in 0..<1800 {
            let time = Double(step) / 30
            let poses = PackMotion.poses(for: cat, input: input(time: time))
            let left = try #require(poses["ear-left"]).rotation, right = try #require(poses["ear-right"]).rotation
            #expect((-8.0...4.0).contains(left), "left \(left)")
            #expect((-4.0...8.0).contains(right), "right \(right)")
            leftSpread = max(leftSpread, abs(left)); rightSpread = max(rightSpread, abs(right))
            #expect(PackMotion.poses(for: cat, input: input(time: time))["ear-left"] == poses["ear-left"])
        }
        #expect(leftSpread > 2); #expect(rightSpread > 2)
        let other = PackMotion.poses(for: cat, input: input(time: 4.2, seed: 6))["ear-left"]
        #expect(other != PackMotion.poses(for: cat, input: input(time: 4.2, seed: 5))["ear-left"])
    }

    @Test func testTheCatBreathesTiltsAndWagsFasterThanItSways() throws {
        let poses = PackMotion.poses(for: cat, input: input(time: 0.3))
        #expect((1.0...1.0251).contains(try #require(poses["body"]).scaleY))
        #expect(abs(try #require(poses["head"]).rotation) <= 3.0001)
        let sway = try #require(cat.motion(.sway, of: "tail")), wag = try #require(cat.motion(.wag, of: "tail"))
        #expect(sway.periodMs > wag.periodMs)
    }

    @Test(arguments: ["eye-left", "eye-left-pupil", "eye-left-highlight"])
    func testTheScleraPupilAndHighlightAllCloseAboutTheEyesPivot(id: String) throws {
        let layout = CharacterPackLayout(pack: cat)
        let pivot = CGPoint(x: 277, y: 405).applying(layout.transform)
        let anchor = layout.closeAnchor(for: try #require(cat.layer(id)))
        #expect(abs((anchor.x) - (pivot.x)) <= 1e-9, Comment(rawValue: id))
        #expect(abs((anchor.y) - (pivot.y)) <= 1e-9, Comment(rawValue: id))
    }

    @Test func testALayerThatIsNotAnEyeClosesAboutTheMiddleOfItsBox() throws {
        let layout = CharacterPackLayout(pack: cat)
        // A layer that is not an eye keeps the middle of its own box.
        let nose = try #require(cat.layer("nose"))
        let box = try #require(layout.viewBounds(of: "nose"))
        #expect(abs((layout.closeAnchor(for: nose).y) - (box.midY)) <= 1e-9)
    }

    @Test func testNothingMovesWhenMotionIsNotAllowed() {
        #expect(PackMotion.poses(for: cat, input: input(time: 0.4, allowsMotion: false, stepPeriod: 0.3, mood: .thinking)).isEmpty)
    }

    @Test(arguments: CharacterPack.cat.thinkingLayers)
    func testThinkingLooksUpWithThePupilsAndHighlights(id: String) {
        let thinking = PackMotion.poses(for: cat, input: input(mood: .thinking))
        #expect((thinking[id]?.offset.height) == -8, Comment(rawValue: id))
    }

    @Test func testThinkingLooksUpOnlyWithThePupilsAndHighlights() {
        let thinking = PackMotion.poses(for: cat, input: input(mood: .thinking))
        #expect((thinking["eye-left"]?.offset.height.nonZero) == nil)
    }

    // MARK: Drawing

    private struct Picture: Equatable {
        var width: Int, height: Int, bytes: [UInt8]
        var mirrored: Picture {
            var flipped = bytes
            for y in 0..<height { for x in 0..<width { for s in 0..<4 {
                flipped[(y * width + x) * 4 + s] = bytes[(y * width + (width - 1 - x)) * 4 + s]
            } } }
            return Picture(width: width, height: height, bytes: flipped)
        }
        func differences(from other: Picture, tolerance: Int = 2) -> Int {
            guard bytes.count == other.bytes.count else { return Int.max }
            return zip(bytes, other.bytes).filter { abs(Int($0) - Int($1)) > tolerance }.count
        }
    }

    private func render(_ pack: CharacterPack, time: TimeInterval = 0, eyes configureEyes: (CharacterEyes) -> Void = { _ in },
                        motion configureMotion: (PackMotionState) -> Void = { _ in }) throws -> Picture {
        let eyes = CharacterEyes()
        configureEyes(eyes)
        let motion = PackMotionState(nativeFacing: pack.nativeFacing, seed: 1)
        configureMotion(motion)
        let renderer = ImageRenderer(content: PackCharacterView(pack: pack, eyes: eyes, motion: motion, fixedTime: time)
            .background(Color.white))
        renderer.scale = 2
        let rep = NSBitmapImageRep(cgImage: try #require(renderer.cgImage, "did not render"))
        let converted = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        let data = try #require(converted.bitmapData)
        var bytes: [UInt8] = []
        for y in 0..<converted.pixelsHigh {
            bytes.append(contentsOf: UnsafeBufferPointer(start: data + y * converted.bytesPerRow, count: converted.pixelsWide * 4))
        }
        if let folder = ProcessInfo.processInfo.environment["VEXI_PACK_RENDER_DIR"], let png = rep.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("render-\(UUID().uuidString.prefix(8)).png"))
        }
        return Picture(width: converted.pixelsWide, height: converted.pixelsHigh, bytes: bytes)
    }

    @Test func testTheCatDrawsAndAStillCatRendersTheSameAtAnyTime() throws {
        let plain = try render(cat)
        #expect(plain.bytes.contains { $0 != 255 })
        let still1 = try render(cat, time: 0.4, motion: { $0.allowsMotion = false })
        let still2 = try render(cat, time: 7.9, motion: { $0.allowsMotion = false })
        #expect(still1 == still2, "with motion off the cat must not move")
        #expect(try render(cat, time: 0.4) != render(cat, time: 7.9), "with motion on it does")
    }

    @Test func testEveryMoodChangesTheCatPicture() throws {
        let plain = try render(cat)
        let moods: [(String, (CharacterEyes) -> Void)] = [
            ("thinking", { $0.mood = .thinking }), ("sleepy", { $0.mood = .sleepy }),
            ("notification", { $0.mood = .notification }), ("jab", { $0.isFlashing = true }),
            ("blink", { $0.isBlinking = true }),
        ]
        for (name, configure) in moods { #expect(try render(cat, eyes: configure) != plain, Comment(rawValue: name)) }
        #expect(try render(cat, eyes: { $0.mood = .sleepy }) == render(cat, eyes: { $0.areShut = true }))
    }

    @Test(arguments: [CharacterPack.dachshund, .cat])
    func testEachLookFacesTheWayItWalksAndTheOtherWayIsAnExactMirror(pack: CharacterPack) throws {
        let native = pack.nativeFacing
        let other: PackMotion.Facing = native == .left ? .right : .left
        let asDrawn = try render(pack, motion: { $0.facing = native })
        let turned = try render(pack, motion: { $0.facing = other })
        #expect(asDrawn != turned, "\(pack.name)")
        #expect(turned.mirrored.differences(from: asDrawn) == 0, "\(pack.name): the other way is the mirror image")
        let state = PackMotionState(nativeFacing: native)
        let bounds = CGRect(x: 0, y: 0, width: 210, height: 210)
        let point = CGPoint(x: 30, y: 80)
        #expect(state.mirrored(point, in: bounds) == point)
        state.facing = other
        #expect(state.mirrored(point, in: bounds) == CGPoint(x: 180, y: 80), Comment(rawValue: pack.name))
    }

    @Test func testEachLookHasItsNativeFacing() throws {
        #expect(CharacterPack.cat.nativeFacing == .left)
        #expect(CharacterPack.dachshund.nativeFacing == .right)
    }

    @Test func testTheCatIsClickableOnItsBodyAndNotInTheEmptyPanel() throws {
        let geometry = CharacterGeometry.geometry(for: .cat)
        let layout = CharacterPackLayout(pack: cat)
        let bounds = CGRect(x: 0, y: 0, width: 210, height: 210)
        let body = try #require(layout.viewBounds(of: "body"))
        #expect(geometry.contains(CGPoint(x: body.midX, y: 210 - body.midY), bounds))
        #expect(!geometry.contains(CGPoint(x: 2, y: 208), bounds))
        #expect(!geometry.contains(CGPoint(x: 208, y: 2), bounds))
        #expect(geometry.mouthTop == nil)
    }
}

private extension CGFloat {
    var nonZero: CGFloat? { self == 0 ? nil : self }
}
