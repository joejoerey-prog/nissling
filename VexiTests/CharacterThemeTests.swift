import Foundation
import Testing

// Milestone 3c, step 1: green at the bottom fading to yellow in the top half, brighter
// cheeks and a stronger rim (your changes after reviewing Lagoon, 23 October 2026).
struct CharacterThemeTests {
    @Test(arguments: CharacterTheme.bodyTint + CharacterTheme.legTint)
    func testTheBodyIsTintedEnoughToStandOutButStillGlass(tint: CharacterTheme.RGBA) {
        #expect(tint.alpha >= 0.40, "Strong enough to read as a colour")
        #expect(tint.alpha <= 0.55, "Still see-through glass")
    }

    @Test func testYellowOnTopFadingToGreenBelow() {
        let tint = CharacterTheme.bodyTint
        #expect(tint.count == 4)
        #expect(tint[0].red > 0.9, "The top is yellow")
        #expect(tint[1].red > 0.9, "Yellow through the top third")
        #expect(tint[2].red < 0.3, "Green from the bottom third")
        #expect(tint[3].green > tint[3].red, "The bottom is green")
        #expect(CharacterTheme.legTint.allSatisfy { $0 == CharacterTheme.green.opacity($0.alpha) }, "The legs are green")
    }

    @Test func testTheRimAndCheeksAreStrongerThanBefore() {
        #expect(CharacterTheme.rimWidth > 1.4, "Thicker than the old 1.4")
        #expect(CharacterTheme.rim.allSatisfy { $0.alpha >= 0.85 })
        #expect(CharacterTheme.cheek.alpha > 0.38, "Brighter than the old cheeks")
    }

    @Test func testEveryColourIsValid() {
        for colour in CharacterTheme.rim + CharacterTheme.bodyTint + CharacterTheme.legTint + [CharacterTheme.cheek] {
            for channel in [colour.red, colour.green, colour.blue, colour.alpha] {
                #expect((0...1).contains(channel))
            }
        }
    }

    // Step 2: mood colours, the shimmer rule and the bubble border.
    @Test func testMoodColours() {
        typealias T = CharacterTheme
        #expect(T.palette(for: .idle) == T.normal)
        #expect(T.palette(for: .listening) == T.normal)
        let thinking = T.palette(for: .thinking)
        #expect(thinking.bodyTint.allSatisfy { $0.red > 0.6 && $0.green < 0.3 }, "Thinking is red")
        let waiting = T.palette(for: .notification)
        #expect(waiting.bodyTint == T.bodyTint, "A waiting reply only changes the rim")
        #expect(waiting.rim.contains(T.pink.opacity(0.95)), "The rim turns pink")
        #expect(T.palette(for: .sleepy).bodyTint.allSatisfy { $0.blue > $0.red && $0.blue > $0.green }, "Sleepy dims towards indigo")
        let flash = T.palette(for: .thinking, isFlashing: true)
        #expect(flash.bodyTint.allSatisfy { $0.red == 1 && $0.green > 0.4 && $0.blue < 0.2 }, "A jab flashes orange, whatever the mood")
    }

    @Test func testEveryPaletteCanFade() {
        let moods: [CharacterAnimator.Mood] = [.idle, .listening, .thinking, .notification, .sleepy]
        for palette in moods.map({ CharacterTheme.palette(for: $0) }) + [CharacterTheme.palette(for: .idle, isFlashing: true)] {
            #expect(palette.bodyTint.count == CharacterTheme.normal.bodyTint.count, "Same stops, so they fade")
            #expect(palette.legTint.count == CharacterTheme.normal.legTint.count)
            #expect(palette.rim.count == CharacterTheme.normal.rim.count)
            for colour in palette.bodyTint + palette.legTint + palette.rim {
                #expect([colour.red, colour.green, colour.blue, colour.alpha].allSatisfy { (0...1).contains($0) })
            }
        }
        #expect(CharacterTheme.moodFade < 1)
        #expect(CharacterTheme.jabFlash < 1)
    }

    @Test func testTheShimmerIsRareSoftAndNeverWhileSleepyOrStill() {
        #expect(CharacterTheme.shimmers(mood: .idle, motionAllowed: true))
        #expect(!CharacterTheme.shimmers(mood: .sleepy, motionAllowed: true))
        #expect(!CharacterTheme.shimmers(mood: .idle, motionAllowed: false), "Not with Reduce Motion or Pause")
        #expect(CharacterTheme.shimmerSweep < CharacterTheme.shimmerCycle / 5)
        #expect(CharacterTheme.shimmerPeak <= 0.5)
    }

    @Test func testTheBubbleBorderMatchesVexi() {
        #expect(CharacterTheme.bubbleBorder == [CharacterTheme.yellow.opacity(0.95), CharacterTheme.green.opacity(0.95)])
    }
}
