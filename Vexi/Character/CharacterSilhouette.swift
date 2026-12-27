import CoreGraphics

// The character's clickable outline: the egg-shaped body and two cartoon chicken legs
// drawn by VexiCharacterView. Points use AppKit's bottom-left origin within the
// 210 × 210 panel bounds; VexiCharacterView draws from these same numbers.
enum CharacterSilhouette {
    // A rounded stroke from one point to another, such as a shank or a toe. Offsets are
    // from the bounds centre; positive y is up.
    struct Segment {
        let from: CGVector
        let to: CGVector
        let width: CGFloat
    }

    // An egg standing up: two half-ellipses of the same width that meet at the widest
    // point, a taller top half over a fuller, rounder bottom half.
    struct Egg {
        let centreOffset: CGVector
        let size: CGSize
        // The share of the height above the widest point.
        let topFraction: CGFloat
    }

    static let body = Egg(centreOffset: CGVector(dx: 0, dy: 5), size: CGSize(width: 136, height: 158), topFraction: 0.56)
    // Each leg: a shank from inside the body down to the ankle, a small spur, and three
    // toes splayed forwards: out to the side, straight down and in.
    static let legs: [[Segment]] = [leg(x: -26, outward: -1), leg(x: 26, outward: 1)]

    private static func leg(x: CGFloat, outward: CGFloat) -> [Segment] {
        let ankle = CGVector(dx: x, dy: -90)
        return [
            Segment(from: CGVector(dx: x + 2 * outward, dy: -70), to: ankle, width: 7),
            Segment(from: CGVector(dx: x + outward, dy: -82), to: CGVector(dx: x + 6 * outward, dy: -79), width: 4),
            Segment(from: ankle, to: CGVector(dx: x + 15 * outward, dy: -97), width: 5),
            Segment(from: ankle, to: CGVector(dx: x, dy: -100), width: 5),
            Segment(from: ankle, to: CGVector(dx: x - 13 * outward, dy: -97), width: 5),
        ]
    }

    static func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        let local = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
        return contains(local, body) || legs.joined().contains { contains(local, $0) }
    }

    // Within the stroke's half-width of the segment, plus a point of slack so the thin
    // toes are easy to grab.
    private static func contains(_ point: CGPoint, _ segment: Segment) -> Bool {
        let ax = segment.from.dx, ay = segment.from.dy
        let bx = segment.to.dx - ax, by = segment.to.dy - ay
        let lengthSquared = bx * bx + by * by
        let t = lengthSquared > 0 ? max(0, min(1, ((point.x - ax) * bx + (point.y - ay) * by) / lengthSquared)) : 0
        let dx = point.x - (ax + t * bx), dy = point.y - (ay + t * by)
        let reach = segment.width / 2 + 1
        return dx * dx + dy * dy <= reach * reach
    }

    private static func contains(_ point: CGPoint, _ egg: Egg) -> Bool {
        let top = egg.centreOffset.dy + egg.size.height / 2
        let widest = top - egg.size.height * egg.topFraction
        let radiusY = point.y >= widest ? egg.size.height * egg.topFraction : egg.size.height * (1 - egg.topFraction)
        let dx = (point.x - egg.centreOffset.dx) / (egg.size.width / 2)
        let dy = (point.y - widest) / radiusY
        return dx * dx + dy * dy <= 1
    }
}
