import AppKit
import SwiftUI
import Foundation
import Testing

// Milestone 21a and 21b: the dachshund draws, it shows the same status badges as the egg
// (monitoring must be visible while it is active), it moves, it faces the way it walks, and
// its moods show as cues. Set TEST_RUNNER_VEXI_PACK_RENDER_DIR to a folder to also save the
// pictures for a person to look at.
@MainActor
struct PackCharacterViewTests {
    private struct Picture: Equatable {
        var width: Int
        var height: Int
        var samples: Int
        var bytes: [UInt8]

        // The same picture flipped left to right.
        var mirrored: Picture {
            var flipped = bytes
            let row = width * samples
            for y in 0..<height {
                for x in 0..<width {
                    for s in 0..<samples {
                        flipped[y * row + x * samples + s] = bytes[y * row + (width - 1 - x) * samples + s]
                    }
                }
            }
            return Picture(width: width, height: height, samples: samples, bytes: flipped)
        }

        // How many bytes differ by more than a rounding error.
        func differences(from other: Picture, tolerance: Int = 2) -> Int {
            guard bytes.count == other.bytes.count else { return Int.max }
            return zip(bytes, other.bytes).filter { abs(Int($0) - Int($1)) > tolerance }.count
        }
    }

    private func render(name: String, time: TimeInterval = 0, eyes configureEyes: (CharacterEyes) -> Void = { _ in },
                        motion configureMotion: (PackMotionState) -> Void = { _ in }) throws -> Picture {
        let eyes = CharacterEyes()
        configureEyes(eyes)
        // A fixed seed, so two renders of the same moment agree about the random ear.
        let motion = PackMotionState(seed: 1)
        configureMotion(motion)
        let view = PackCharacterView(pack: .dachshund, eyes: eyes, motion: motion, fixedTime: time)
            .background(Color.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage, "the dachshund did not render")
        let rep = NSBitmapImageRep(cgImage: image)
        if let folder = ProcessInfo.processInfo.environment["VEXI_PACK_RENDER_DIR"],
           let png = rep.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("dachshund-\(name).png"))
        }
        let converted = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        let data = try #require(converted.bitmapData)
        let samples = converted.samplesPerPixel
        // Rows can be padded, so copy only the pixels.
        var bytes: [UInt8] = []
        for y in 0..<converted.pixelsHigh {
            let row = data + y * converted.bytesPerRow
            bytes.append(contentsOf: UnsafeBufferPointer(start: row, count: converted.pixelsWide * samples))
        }
        return Picture(width: converted.pixelsWide, height: converted.pixelsHigh, samples: samples, bytes: bytes)
    }

    // MARK: Drawing and badges (21a)

    @Test func testTheDachshundDrawsSomethingAndRendersTheSameTwice() throws {
        let first = try render(name: "plain")
        #expect(first.bytes.contains { $0 != 255 }, "the picture is blank")
        #expect(try first == render(name: "plain-again"), "the render is not repeatable")
    }

    @Test func testEveryStatusBadgeChangesThePicture() throws {
        let plain = try render(name: "plain")
        let cases: [(String, (CharacterEyes) -> Void)] = [
            ("watching", { $0.isWatching = true }),
            ("listening", { $0.isListening = true }),
            ("cloud", { $0.usesCloud = true }),
            ("missed-comment", { $0.hasMissedComment = true }),
            ("unread-reply", { $0.mood = .notification }),
        ]
        for (name, configure) in cases {
            #expect(try render(name: name, eyes: configure) != plain, "the \(name) badge is not drawn")
        }
        _ = try render(name: "all-badges", eyes: { eyes in
            eyes.isWatching = true; eyes.isListening = true; eyes.usesCloud = true
            eyes.hasMissedComment = true; eyes.mood = .notification
        })
    }

    @Test func testShutEyesChangeThePicture() throws {
        let plain = try render(name: "plain")
        #expect(try render(name: "eyes-shut", eyes: { $0.areShut = true }) != plain, "the eyes do not shut for an excluded window")
        #expect(try render(name: "blink", eyes: { $0.isBlinking = true }) != plain)
    }

    // MARK: Facing the way it walks (21b)

    @Test func testFacingLeftMirrorsTheArtExactly() throws {
        let right = try render(name: "faces-right")
        let left = try render(name: "faces-left", motion: { $0.facing = .left })
        #expect(left != right, "facing left must change the picture")
        #expect(left.mirrored.differences(from: right) == 0, "a left-facing dog must be the right-facing dog flipped")
    }

    @Test func testTheBadgesAreNotFlippedWithTheArt() throws {
        func withBadges(_ facing: PackMotion.Facing) throws -> Picture {
            try render(name: "badges-\(facing)", eyes: { $0.isWatching = true; $0.isListening = true; $0.usesCloud = true },
                       motion: { $0.facing = facing })
        }
        let right = try withBadges(.right)
        let left = try withBadges(.left)
        // If the badges were flipped with the art, the left picture would be the right one
        // mirrored. They are not, so the mirror differs where the badges are.
        #expect(left.mirrored.differences(from: right) > 200, "the badges look mirrored: they must stay readable")
        // The badge glyphs stay put in the picture's top strip when the head moves sides.
        let plainLeft = try render(name: "faces-left", motion: { $0.facing = .left })
        #expect(left != plainLeft)
    }

    // MARK: Moving (21b)

    @Test func testTheLayersMoveWithTimeOnlyWhenMotionIsAllowed() throws {
        let early = try render(name: "t-early", time: 0.4)
        let later = try render(name: "t-later", time: 1.2)
        #expect(early != later, "the tail sways, the head nods and the ear flaps")
        let stillEarly = try render(name: "still-early", time: 0.4, motion: { $0.allowsMotion = false })
        let stillLater = try render(name: "still-later", time: 1.2, motion: { $0.allowsMotion = false })
        #expect(stillEarly == stillLater, "with motion off the dog must not move")
    }

    @Test func testAClickWagChangesTheTailAndGoesBackToTheSwayAfterTwoSeconds() throws {
        let sway = try render(name: "sway", time: 10.625)
        let wag = try render(name: "wag", time: 10.625, motion: { $0.wagStartedAt = 10 })
        #expect(wag != sway, "the wag must look different from the sway")
        let after = try render(name: "after-wag", time: 12.5, motion: { $0.wagStartedAt = 10 })
        let calm = try render(name: "calm-again", time: 12.5)
        #expect(after == calm, "two seconds after the click the tail sways again")
    }

    @Test func testWalkingMovesTheLegs() throws {
        let standing = try render(name: "standing", time: 0.1)
        let walking = try render(name: "walking-a", time: 0.1, motion: { $0.setStep(period: 0.4, at: 0) })
        let walkingLater = try render(name: "walking-b", time: 0.3, motion: { $0.setStep(period: 0.4, at: 0) })
        #expect(walking != standing)
        #expect(walking != walkingLater, "the legs swing during the step")
    }

    // MARK: Contact sheet (21b)

    // Only saves pictures, for a person to review: set TEST_RUNNER_VEXI_PACK_RENDER_DIR.
    @Test func testSaveTheContactSheetFrames() throws {
        guard ProcessInfo.processInfo.environment["VEXI_PACK_RENDER_DIR"] != nil else { return }
        for (index, time) in [0.0, 0.1, 0.2, 0.3].enumerated() {
            _ = try render(name: "sheet-1-walk-right-\(index)", time: time, motion: { $0.setStep(period: 0.4, at: 0) })
            _ = try render(name: "sheet-2-walk-left-\(index)", time: time, motion: { $0.setStep(period: 0.4, at: 0); $0.facing = .left })
        }
        _ = try render(name: "sheet-3-0-left-badges", eyes: { $0.isWatching = true; $0.isListening = true; $0.usesCloud = true },
                       motion: { $0.facing = .left })
        _ = try render(name: "sheet-3-1-left-thinking", eyes: { $0.mood = .thinking }, motion: { $0.facing = .left })
        _ = try render(name: "sheet-3-2-reply-waiting", time: 0.3, eyes: { $0.mood = .notification })
        _ = try render(name: "sheet-3-3-sleepy", eyes: { $0.mood = .sleepy })
        _ = try render(name: "sheet-4-0-sway", time: 10.4)
        _ = try render(name: "sheet-4-1-wag", time: 10.625, motion: { $0.wagStartedAt = 10 })
        _ = try render(name: "sheet-4-2-jab", eyes: { $0.isFlashing = true })
        _ = try render(name: "sheet-4-3-left-reply-badge", time: 0.3, eyes: { $0.mood = .notification; $0.hasMissedComment = true },
                       motion: { $0.facing = .left })
    }

    // Only saves pictures, for a person to review: set TEST_RUNNER_VEXI_PACK_RENDER_DIR.
    @Test func testSaveTheCatContactSheetFrames() throws {
        guard let folder = ProcessInfo.processInfo.environment["VEXI_PACK_RENDER_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        func save(_ name: String, time: TimeInterval = 0, eyes configureEyes: (CharacterEyes) -> Void = { _ in },
                  motion configureMotion: (PackMotionState) -> Void = { _ in }) throws {
            let eyes = CharacterEyes()
            configureEyes(eyes)
            let motion = PackMotionState(nativeFacing: CharacterPack.cat.nativeFacing, seed: 1)
            configureMotion(motion)
            let renderer = ImageRenderer(content: PackCharacterView(pack: .cat, eyes: eyes, motion: motion, fixedTime: time)
                .background(Color.white))
            renderer.scale = 2
            let rep = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            try rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("cat-\(name).png"))
        }
        // One stride of 0.4 s in four frames, both ways.
        for (index, time) in [0.0, 0.1, 0.2, 0.3].enumerated() {
            try save("sheet-1-walk-left-\(index)", time: time, motion: { $0.setStep(period: 0.4, at: 0); $0.facing = .left })
            try save("sheet-2-walk-right-\(index)", time: time, motion: { $0.setStep(period: 0.4, at: 0); $0.facing = .right })
        }
        try save("sheet-3-0-idle")
        try save("sheet-3-1-thinking", eyes: { $0.mood = .thinking })
        try save("sheet-3-2-sleepy", eyes: { $0.mood = .sleepy })
        try save("sheet-3-3-reply-waiting", time: 0.3, eyes: { $0.mood = .notification })
        try save("sheet-4-0-jab", eyes: { $0.isFlashing = true })
        try save("sheet-4-1-blink", eyes: { $0.isBlinking = true })
        try save("sheet-4-2-sway", time: 10.4)
        try save("sheet-4-3-wag", time: 10.5625, motion: { $0.wagStartedAt = 10 })
    }

    // MARK: Mood cues (21b)

    @Test func testEveryMoodCueChangesThePicture() throws {
        let plain = try render(name: "mood-idle")
        let cues: [(String, (CharacterEyes) -> Void)] = [
            ("mood-thinking", { $0.mood = .thinking }),
            ("mood-sleepy", { $0.mood = .sleepy }),
            ("mood-jab", { $0.isFlashing = true }),
            ("mood-reply-waiting", { $0.mood = .notification }),
        ]
        for (name, configure) in cues {
            #expect(try render(name: name, eyes: configure) != plain, "\(name) shows no cue")
        }
    }

    @Test func testThePinkPulseChangesOverTimeAndIsSteadyWithoutMotion() throws {
        let one = try render(name: "pulse-1", time: 0.3, eyes: { $0.mood = .notification })
        let two = try render(name: "pulse-2", time: 0.9, eyes: { $0.mood = .notification })
        #expect(one != two)
        let steadyOne = try render(name: "steady-1", time: 0.3, eyes: { $0.mood = .notification },
                                   motion: { $0.allowsMotion = false })
        let steadyTwo = try render(name: "steady-2", time: 0.9, eyes: { $0.mood = .notification },
                                   motion: { $0.allowsMotion = false })
        #expect(steadyOne == steadyTwo)
    }

    @Test func testTheJabFlashIsOrangeAndSleepyClosesTheEyes() throws {
        let plain = try render(name: "mood-idle")
        let jab = try render(name: "mood-jab", eyes: { $0.isFlashing = true })
        // The outline turns orange: more red-ish than the near-black ink in the same pixels.
        let orangeish = zip(stride(from: 0, to: jab.bytes.count, by: jab.samples), 0...)
            .filter { index, _ in
                let r = Int(jab.bytes[index]), g = Int(jab.bytes[index + 1]), b = Int(jab.bytes[index + 2])
                return r > 200 && g > 100 && g < 170 && b < 60
            }.count
        #expect(orangeish > 100, "the outline does not flash orange")
        let sleepy = try render(name: "mood-sleepy", eyes: { $0.mood = .sleepy })
        let shut = try render(name: "eyes-shut", eyes: { $0.areShut = true })
        #expect(sleepy == shut, "sleepy shows closed eyes, the same as shut eyes")
        #expect(sleepy != plain)
    }
}
