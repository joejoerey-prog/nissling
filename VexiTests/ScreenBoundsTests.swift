import CoreGraphics
import Foundation
import Testing

struct ScreenBoundsTests {
    private let size = CGSize(width: 210, height: 210)
    // A MacBook-like visible frame below a 37-point menu bar.
    private let visible = CGRect(x: 0, y: 0, width: 1470, height: 919)

    @Test func testDefaultOriginMatchesMilestoneOnePlacement() {
        #expect(ScreenBounds.defaultOrigin(for: size, in: visible) == CGPoint(x: 1470 - 210 - 28, y: 36))
    }

    @Test func testDefaultOriginInTinyFrameAlignsLeftAndTop() {
        let tiny = CGRect(x: 10, y: 20, width: 100, height: 100)
        #expect(ScreenBounds.defaultOrigin(for: size, in: tiny) == CGPoint(x: 10, y: 120 - 210))
    }

    @Test func testClampLeavesInteriorOriginUnchanged() {
        let origin = CGPoint(x: 400, y: 300)
        #expect(ScreenBounds.clamp(origin, size: size, to: visible) == origin)
    }

    @Test func testClampKeepsPanelInsideEveryEdge() {
        #expect(ScreenBounds.clamp(CGPoint(x: -500, y: -500), size: size, to: visible) == .zero)
        #expect(ScreenBounds.clamp(CGPoint(x: 5000, y: 5000), size: size, to: visible) == CGPoint(x: 1470 - 210, y: 919 - 210))
    }

    @Test func testClampRespectsOffsetVisibleFrame() {
        let offset = CGRect(x: -1920, y: 80, width: 1920, height: 1000)
        #expect(ScreenBounds.clamp(CGPoint(x: 0, y: 0), size: size, to: offset) == CGPoint(x: -210, y: 80))
    }

    @Test func testRestoredOriginWithoutSavedPositionUsesDefault() {
        #expect(ScreenBounds.restoredOrigin(saved: nil, size: size, visibleFrames: [visible], fallback: visible) == ScreenBounds.defaultOrigin(for: size, in: visible))
    }

    @Test func testRestoredOriginKeepsValidSavedPosition() {
        let saved = CGPoint(x: 120, y: 340)
        #expect(ScreenBounds.restoredOrigin(saved: saved, size: size, visibleFrames: [visible], fallback: visible) == saved)
    }

    @Test func testRestoredOriginClampsPartlyVisibleSavedPosition() {
        #expect(ScreenBounds.restoredOrigin(saved: CGPoint(x: 1400, y: 850), size: size,
                                        visibleFrames: [visible], fallback: visible) == CGPoint(x: 1470 - 210, y: 919 - 210))
    }

    @Test func testRestoredOriginFallsBackWhenSavedPositionIsOffScreen() {
        #expect(ScreenBounds.restoredOrigin(saved: CGPoint(x: 4000, y: 4000), size: size,
                                        visibleFrames: [visible], fallback: visible) == ScreenBounds.defaultOrigin(for: size, in: visible))
    }

    @Test func testChatSitsLeftOfCompanionTuckedIntoItsMargin() {
        let companion = CGRect(x: 1232, y: 36, width: 210, height: 210)
        let chat = CGSize(width: 320, height: 380)
        #expect(ScreenBounds.chatOrigin(chatSize: chat, companionFrame: companion, visible: visible) == CGPoint(x: 1232 - 320 + ScreenBounds.chatOverlap, y: 36 + ScreenBounds.chatRaise))
    }

    @Test func testChatMovesRightWhenThereIsNoRoomOnTheLeft() {
        let companion = CGRect(x: 0, y: 36, width: 210, height: 210)
        let chat = CGSize(width: 320, height: 380)
        let origin = ScreenBounds.chatOrigin(chatSize: chat, companionFrame: companion, visible: visible)
        #expect(origin.x == 210 - ScreenBounds.chatOverlap)
    }

    @Test func testChatWithNoOverlapNeverCoversTheCompanion() {
        let chat = CGSize(width: 320, height: 380)
        for x in [0, 600, 1260] {
            let companion = CGRect(x: x, y: 36, width: 210, height: 210)
            let origin = ScreenBounds.chatOrigin(chatSize: chat, companionFrame: companion, visible: visible, overlap: 0)
            #expect(!CGRect(origin: origin, size: chat).intersects(companion))
        }
    }

    @Test func testChatStaysInsideTheVisibleFrame() {
        let companion = CGRect(x: 1260, y: 700, width: 210, height: 210)
        let chat = CGSize(width: 320, height: 380)
        let origin = ScreenBounds.chatOrigin(chatSize: chat, companionFrame: companion, visible: visible)
        #expect(visible.contains(CGRect(origin: origin, size: chat)))
    }

    @Test func testClickVersusDragThreshold() {
        let start = CGPoint(x: 100, y: 100)
        #expect(!DragThreshold.isExceeded(from: start, to: start))
        #expect(!DragThreshold.isExceeded(from: start, to: CGPoint(x: 102, y: 102)))
        #expect(DragThreshold.isExceeded(from: start, to: CGPoint(x: 103, y: 101)))
    }

    @Test func testRestoredOriginRejectsNonFiniteSavedPosition() {
        #expect(ScreenBounds.restoredOrigin(saved: CGPoint(x: CGFloat.nan, y: 10), size: size,
                                        visibleFrames: [visible], fallback: visible) == ScreenBounds.defaultOrigin(for: size, in: visible))
    }

    // The thought bubble: 250 x 120, above the companion's head unless there's no room.
    private let bubble = CGSize(width: 250, height: 120)

    @Test func testBubbleSitsCentredAboveCompanion() {
        let companion = CGRect(x: 600, y: 100, width: 210, height: 210)
        let placement = ScreenBounds.bubbleOrigin(bubbleSize: bubble, companionFrame: companion, visible: visible)
        #expect(!placement.isBelow)
        #expect(placement.origin == CGPoint(x: 705 - 125, y: 310 - ScreenBounds.bubbleOverlap))
    }

    @Test func testBubbleFlipsBelowNearTopOfScreen() {
        let companion = CGRect(x: 600, y: 919 - 210, width: 210, height: 210)
        let placement = ScreenBounds.bubbleOrigin(bubbleSize: bubble, companionFrame: companion, visible: visible)
        #expect(placement.isBelow)
        #expect(placement.origin.y == 709 - 120 + ScreenBounds.bubbleOverlap)
    }

    @Test func testBubbleShiftsSidewaysToStayOnScreen() {
        let right = CGRect(x: 1470 - 210, y: 36, width: 210, height: 210)
        #expect(ScreenBounds.bubbleOrigin(bubbleSize: bubble, companionFrame: right, visible: visible).origin.x == CGFloat(1470 - 250))
        let left = CGRect(x: 0, y: 36, width: 210, height: 210)
        #expect(ScreenBounds.bubbleOrigin(bubbleSize: bubble, companionFrame: left, visible: visible).origin.x == 0)
    }

    // 23 October 2026: the bubble grows with its text.
    @Test func testShortLinesKeepTheOriginalBubble() {
        #expect(ScreenBounds.bubbleWidth(forCharacterCount: 20) == 250)
        #expect(ScreenBounds.bubbleWidth(forCharacterCount: 60) == 250)
        #expect(ScreenBounds.bubbleSize(width: 250, textHeight: 16) == CGSize(width: 250, height: 120))
    }

    @Test func testLongLinesWidenThenGrowTaller() {
        #expect(ScreenBounds.bubbleWidth(forCharacterCount: 110) > 250)
        #expect(ScreenBounds.bubbleWidth(forCharacterCount: 160) == 340)
        #expect(ScreenBounds.bubbleWidth(forCharacterCount: 500) == 340, "Never wider than 340")
        let tall = ScreenBounds.bubbleSize(width: 340, textHeight: 150)
        #expect(tall.height == 150 + ScreenBounds.bubbleTextInset.height + ScreenBounds.bubbleTrailHeight)
        #expect(ScreenBounds.bubbleSize(width: 340, textHeight: 2_000).height == 360, "Never taller than 360")
        #expect(ScreenBounds.bubbleSize(width: 250, textHeight: .nan).height == 120)
        #expect(ScreenBounds.bubbleTextWidth(forBubbleWidth: 340) == 340 - ScreenBounds.bubbleTextInset.width)
    }

    @Test func testABiggerBubbleStillStaysOnScreen() {
        let big = ScreenBounds.bubbleSize(width: 340, textHeight: 200)
        let right = CGRect(x: 1470 - 210, y: 36, width: 210, height: 210)
        let placement = ScreenBounds.bubbleOrigin(bubbleSize: big, companionFrame: right, visible: visible)
        #expect(placement.origin.x == CGFloat(1470 - 340))
        let top = CGRect(x: 600, y: 919 - 210, width: 210, height: 210)
        #expect(ScreenBounds.bubbleOrigin(bubbleSize: big, companionFrame: top, visible: visible).isBelow)
    }
}
