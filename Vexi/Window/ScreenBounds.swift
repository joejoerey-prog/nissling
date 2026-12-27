import CoreGraphics

// Placement rules for the companion, chat and thought-bubble panels, kept free of AppKit so they can be
// unit tested.
enum ScreenBounds {
    static let rightMargin: CGFloat = 28
    static let bottomMargin: CGFloat = 36

    // The Milestone 1 lower-right placement.
    static func defaultOrigin(for size: CGSize, in visible: CGRect) -> CGPoint {
        CGPoint(
            x: max(visible.minX, visible.maxX - size.width - rightMargin),
            y: min(visible.maxY - size.height, visible.minY + bottomMargin)
        )
    }

    // Keeps the whole panel inside the visible frame. A panel larger than the frame
    // aligns to its left and top edges, matching the default placement's priorities.
    static func clamp(_ origin: CGPoint, size: CGSize, to visible: CGRect) -> CGPoint {
        CGPoint(
            x: max(min(origin.x, visible.maxX - size.width), visible.minX),
            y: min(max(origin.y, visible.minY), visible.maxY - size.height)
        )
    }

    // A saved position is clamped to the display it overlaps most. A position that no
    // longer overlaps any visible frame falls back to the default placement.
    static func restoredOrigin(saved: CGPoint?, size: CGSize,
                               visibleFrames: [CGRect], fallback: CGRect) -> CGPoint {
        if let saved, saved.x.isFinite, saved.y.isFinite {
            let rect = CGRect(origin: saved, size: size)
            var best: (frame: CGRect, area: CGFloat)?
            for frame in visibleFrames {
                let overlap = frame.intersection(rect)
                guard !overlap.isNull else { continue }
                let area = overlap.width * overlap.height
                if area > 0, area > (best?.area ?? 0) { best = (frame, area) }
            }
            if let visible = best?.frame {
                return clamp(saved, size: size, to: visible)
            }
        }
        return defaultOrigin(for: size, in: fallback)
    }

    // How far the chat panel tucks into the companion panel's transparent side margin
    // (about 22 points since Vexi is 75% size), so it sits beside the body without covering it.
    // Scaled with Vexi to 75% on 24 October 2026 (were 24 and 20), as its transparent
    // margin shrank too.
    static let chatOverlap: CGFloat = 18
    static let chatRaise: CGFloat = 15

    // Puts the chat panel to the companion's left, or to its right when there isn't
    // room, then keeps it inside the visible frame.
    static func chatOrigin(chatSize: CGSize, companionFrame: CGRect, visible: CGRect,
                           overlap: CGFloat = chatOverlap) -> CGPoint {
        var x = companionFrame.minX - chatSize.width + overlap
        if x < visible.minX { x = companionFrame.maxX - overlap }
        return clamp(CGPoint(x: x, y: companionFrame.minY + chatRaise), size: chatSize, to: visible)
    }

    // How far the thought bubble tucks into the companion panel's transparent top or
    // bottom margin, so it sits just off Vexi's head.
    // Scaled with Vexi to 75% on 24 October 2026 (was 24).
    static let bubbleOverlap: CGFloat = 18

    // Puts the thought bubble centred above the companion, or below it when there isn't
    // room above, then keeps it inside the visible frame.
    // The bubble grows with its text (23 October 2026): short lines keep the 250 x 120
    // bubble; longer ones widen it up to 340, then it grows taller to fit, up to 360.
    static let bubbleMinimumSize = CGSize(width: 250, height: 120)
    static let bubbleMaximumSize = CGSize(width: 340, height: 360)
    // Around the text: the cloud's padding and the button column beside it, and the
    // trail of small circles under (or over) the cloud.
    static let bubbleTextInset = CGSize(width: 14 * 2 + 6 + 20, height: 10 * 2)
    static let bubbleTrailHeight: CGFloat = 32
    static let bubbleButtonsHeight: CGFloat = 40

    static func bubbleWidth(forCharacterCount count: Int) -> CGFloat {
        let share = CGFloat(min(max(count - 60, 0), 100)) / 100
        return (bubbleMinimumSize.width + share * (bubbleMaximumSize.width - bubbleMinimumSize.width)).rounded()
    }

    // The width the text wraps at inside a bubble of this width.
    static func bubbleTextWidth(forBubbleWidth width: CGFloat) -> CGFloat {
        width - bubbleTextInset.width
    }

    static func bubbleSize(width: CGFloat, textHeight: CGFloat) -> CGSize {
        let cloud = max(textHeight.isFinite ? textHeight : 0, bubbleButtonsHeight) + bubbleTextInset.height
        let height = min(max(cloud + bubbleTrailHeight, bubbleMinimumSize.height), bubbleMaximumSize.height)
        return CGSize(width: width, height: height.rounded(.up))
    }

    static func bubbleOrigin(bubbleSize: CGSize, companionFrame: CGRect,
                             visible: CGRect) -> (origin: CGPoint, isBelow: Bool) {
        let x = companionFrame.midX - bubbleSize.width / 2
        var y = companionFrame.maxY - bubbleOverlap
        let isBelow = y + bubbleSize.height > visible.maxY
        if isBelow { y = companionFrame.minY - bubbleSize.height + bubbleOverlap }
        return (clamp(CGPoint(x: x, y: y), size: bubbleSize, to: visible), isBelow)
    }
}

// Separates a click on Vexi from a drag: a press that moves the pointer no further than
// this is a click.
enum DragThreshold {
    static let distance: CGFloat = 3

    static func isExceeded(from start: CGPoint, to current: CGPoint) -> Bool {
        hypot(current.x - start.x, current.y - start.y) > distance
    }
}
