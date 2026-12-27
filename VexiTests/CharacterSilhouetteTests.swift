import CoreGraphics
import Foundation
import Testing

// The egg-shaped body (136 × 158, widest 100.5 points up the panel) on two chicken legs.
struct CharacterSilhouetteTests {
    private let bounds = CGRect(x: 0, y: 0, width: 210, height: 210)

    @Test func testBodyCentreAndFaceAreInside() {
        #expect(CharacterSilhouette.contains(CGPoint(x: 105, y: 105), in: bounds))
        #expect(CharacterSilhouette.contains(CGPoint(x: 115, y: 101), in: bounds))
    }

    @Test(arguments: [CGPoint(x: 5, y: 5), CGPoint(x: 205, y: 5),
                       CGPoint(x: 5, y: 205), CGPoint(x: 205, y: 205)])
    func testPanelCornersAreOutside(corner: CGPoint) {
        #expect(!CharacterSilhouette.contains(corner, in: bounds), "\(corner)")
    }

    @Test func testBodyEdgesFollowTheEgg() {
        #expect(CharacterSilhouette.contains(CGPoint(x: 172, y: 100.5), in: bounds))
        #expect(!CharacterSilhouette.contains(CGPoint(x: 174, y: 100.5), in: bounds))
        #expect(CharacterSilhouette.contains(CGPoint(x: 105, y: 188), in: bounds))
        #expect(!CharacterSilhouette.contains(CGPoint(x: 105, y: 190), in: bounds))
    }

    @Test func testTopIsMorePointedThanBottom() {
        // The same distance in from each end and across from the middle.
        #expect(!CharacterSilhouette.contains(CGPoint(x: 138, y: 179), in: bounds), "Near the narrow top")
        #expect(CharacterSilhouette.contains(CGPoint(x: 138, y: 41), in: bounds), "Near the fuller bottom")
    }

    @Test(arguments: [CGPoint(x: 80, y: 25), CGPoint(x: 130, y: 25),
                      CGPoint(x: 64, y: 8), CGPoint(x: 146, y: 8),
                      CGPoint(x: 79, y: 5), CGPoint(x: 131, y: 5)])
    func testShanksAndToesAreInside(point: CGPoint) {
        // Each shank's middle, then each leg's outer and centre toe tips.
        #expect(CharacterSilhouette.contains(point, in: bounds), "\(point)")
    }

    @Test func testGapsBetweenLegsAndToesAreOutside() {
        #expect(!CharacterSilhouette.contains(CGPoint(x: 105, y: 15), in: bounds))
        #expect(!CharacterSilhouette.contains(CGPoint(x: 72, y: 2), in: bounds))
    }

    @Test func testFollowsOffsetBounds() {
        let moved = bounds.offsetBy(dx: 300, dy: -40)
        #expect(CharacterSilhouette.contains(CGPoint(x: 405, y: 65), in: moved))
        #expect(!CharacterSilhouette.contains(CGPoint(x: 305, y: -35), in: moved))
    }

    @Test func testNonFinitePointIsOutside() {
        #expect(!CharacterSilhouette.contains(CGPoint(x: CGFloat.nan, y: 105), in: bounds))
    }
}
