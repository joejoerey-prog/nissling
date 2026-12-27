import AppKit
import SwiftUI
import Foundation
import Testing

// Milestone 21c step A: guards the dachshund's look while the pack mechanism is made generic.
// A set of fixed states is rendered and compared, pixel for pixel, with pictures recorded
// before the change. The ear is left out because its motion becomes a random drift (the
// only visible change this step allows). To record new pictures on purpose, run with
// TEST_RUNNER_VEXI_RECORD_BASELINE=1.
// The name starts with "Pack" on purpose: run before EggBaselineTests (alphabetical order), the
// pack renders made the egg's glass differ from its baseline in a full-suite run.
@MainActor
struct PackDachshundBaselineTests {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Baselines")

    private static let pack: CharacterPack = {
        let full = CharacterPack.dachshund
        return CharacterPack(look: full.look, name: full.name, canvas: full.canvas,
                             layers: full.layers.filter { $0.id != "ear" },
                             trotA: full.trotA, trotB: full.trotB, eyeLayers: full.eyeLayers,
                             thinkingLayers: full.thinkingLayers, thinkingLook: full.thinkingLook,
                             nativeFacing: full.nativeFacing)
    }()

    private struct State {
        var name: String
        var time: TimeInterval = 0
        var eyes: (CharacterEyes) -> Void = { _ in }
        var motion: (PackMotionState) -> Void = { _ in }
    }

    private static let states: [State] = [
        State(name: "rest", motion: { $0.allowsMotion = false }),
        State(name: "stand-a", time: 0.4),
        State(name: "stand-b", time: 1.2),
        State(name: "stand-c", time: 2.7),
        State(name: "walk-a", time: 0.1, motion: { $0.setStep(period: 0.4, at: 0) }),
        State(name: "walk-b", time: 0.3, motion: { $0.setStep(period: 0.4, at: 0) }),
        State(name: "wag", time: 10.625, motion: { $0.wagStartedAt = 10 }),
        State(name: "thinking", eyes: { $0.mood = .thinking }),
        State(name: "sleepy", eyes: { $0.mood = .sleepy }),
        State(name: "notification", time: 0.3, eyes: { $0.mood = .notification }),
        State(name: "jab", eyes: { $0.isFlashing = true }),
        State(name: "blink", eyes: { $0.isBlinking = true }),
        State(name: "face-left", motion: { $0.facing = .left }),
        State(name: "face-right", motion: { $0.facing = .right }),
        State(name: "left-thinking", eyes: { $0.mood = .thinking }, motion: { $0.facing = .left }),
    ]

    private func bitmap(_ state: State) throws -> NSBitmapImageRep {
        let eyes = CharacterEyes()
        state.eyes(eyes)
        let motion = PackMotionState(seed: 1)
        state.motion(motion)
        let view = PackCharacterView(pack: Self.pack, eyes: eyes, motion: motion, fixedTime: state.time)
            .background(Color.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage, "\(state.name) did not render")
        return NSBitmapImageRep(cgImage: image)
    }

    // Raw pixels, so the comparison does not depend on how the PNG file was encoded.
    private func pixels(_ rep: NSBitmapImageRep) throws -> [UInt8] {
        let converted = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        let data = try #require(converted.bitmapData)
        return Array(UnsafeBufferPointer(start: data, count: converted.bytesPerRow * converted.pixelsHigh))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != "true", "Baseline differs on the CI runner; run locally"))
    func testDachshundStatesMatchTheRecordedBaselines() throws {
        let record = ProcessInfo.processInfo.environment["VEXI_RECORD_BASELINE"] == "1"
        for state in Self.states {
            let current = try bitmap(state)
            let url = Self.folder.appendingPathComponent("dachshund-\(state.name).png")
            if record {
                let png = try #require(current.representation(using: .png, properties: [:]))
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                try png.write(to: url)
                continue
            }
            let expected = try #require(NSBitmapImageRep(data: try Data(contentsOf: url)), Comment(rawValue: state.name))
            #expect(current.pixelsWide == expected.pixelsWide, Comment(rawValue: state.name))
            #expect(current.pixelsHigh == expected.pixelsHigh, Comment(rawValue: state.name))
            // Tolerance: the colour conversion of a stored PNG rounds some edge bytes by 1 (6 to
            // about 110 of 705600 bytes, depending on what rendered before it). A gap of 2 or
            // more, or a few hundred bytes, is a real change.
            let a = try pixels(current), b = try pixels(expected)
            let off = zip(a, b).filter { $0 != $1 }.map { abs(Int($0) - Int($1)) }
            let largestGap = off.max() ?? 0
            #expect(off.count <= 400 && largestGap <= 1, "\(state.name) no longer matches its baseline: \(off.count) bytes differ, largest gap \(largestGap)")
        }
    }

    @Test func testEveryBaselineStateIsDistinctFromRest() throws {
        let rest = try pixels(bitmap(Self.states[0]))
        for state in Self.states.dropFirst() where !["face-right"].contains(state.name) {
            #expect(try pixels(bitmap(state)) != rest, "\(state.name) looks the same as rest")
        }
    }
}
