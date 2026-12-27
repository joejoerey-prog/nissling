import CoreGraphics
import Foundation
import Testing

// Milestone 21a: the window controller now asks CharacterGeometry for the numbers it used
// to read from CharacterSilhouette. The egg's must not move.
@MainActor
struct CharacterGeometryTests {
    private let bounds = CGRect(x: 0, y: 0, width: 210, height: 210)

    @Test func testTheEggKeepsEveryNumberItHadBeforeMilestone21() throws {
        let egg = CharacterGeometry.egg
        #expect(egg.bodyBase == CGPoint(x: 105, y: 31))
        #expect(egg.snoozeStart == CGPoint(x: 147, y: 165))
        let mouthTop = try #require(egg.mouthTop)
        #expect(mouthTop == CGPoint(x: 105 + 12, y: 105 + 5 - 37 + 6))
    }

    @Test func testTheEggHitTestIsTheSilhouetteOnTheWholeSquare() {
        let egg = CharacterGeometry.egg
        for x in stride(from: 0.0, through: 210.0, by: 1.5) {
            for y in stride(from: 0.0, through: 210.0, by: 1.5) {
                let point = CGPoint(x: x, y: y)
                #expect(egg.contains(point, bounds) == CharacterSilhouette.contains(point, in: bounds), "\(point)")
            }
        }
    }

    @Test func testTheEggLookUsesTheEggGeometry() {
        let geometry = CharacterGeometry.geometry(for: .egg)
        #expect(geometry.bodyBase == CharacterGeometry.egg.bodyBase)
        #expect(geometry.snoozeStart == CharacterGeometry.egg.snoozeStart)
    }

    @Test func testTheDachshudLeansFromItsFeetAndHasNoMouthToMove() {
        let geometry = CharacterGeometry.geometry(for: .dachshund)
        #expect(abs((geometry.bodyBase.x) - (105)) <= 0.5)
        #expect(abs((geometry.bodyBase.y) - (CharacterPackLayout.footMargin)) <= 0.5)
        #expect(geometry.mouthTop == nil)
        #expect((0...210).contains(geometry.snoozeStart.x))
        #expect((0...210).contains(geometry.snoozeStart.y))
    }

    @Test func testTheDachshundIsClickableOnItsBodyAndNotInTheEmptyPanel() {
        let geometry = CharacterGeometry.geometry(for: .dachshund)
        let layout = CharacterPackLayout(pack: .dachshund)
        // The middle of the body, converted from view coordinates (y down) to AppKit's (y up).
        let body = layout.viewBounds(of: "body")!
        let inside = CGPoint(x: body.midX, y: 210 - body.midY)
        #expect(geometry.contains(inside, bounds))
        #expect(!geometry.contains(CGPoint(x: 2, y: 208), bounds), "the top left corner is empty")
        #expect(!geometry.contains(CGPoint(x: 208, y: 2), bounds), "the bottom right corner is empty")
        #expect(!geometry.contains(CGPoint(x: CGFloat.nan, y: 100), bounds))
    }

    @Test func testTheHitTestScalesWithTheViewBounds() {
        // The panel's frame is smaller than its 210-point bounds; points arrive in bounds units,
        // but a custom bounds origin must still map.
        let geometry = CharacterGeometry.geometry(for: .dachshund)
        let layout = CharacterPackLayout(pack: .dachshund)
        let body = layout.viewBounds(of: "body")!
        let shifted = CGRect(x: 10, y: 10, width: 210, height: 210)
        #expect(geometry.contains(CGPoint(x: body.midX + 10, y: 210 - body.midY + 10), shifted))
    }
}
