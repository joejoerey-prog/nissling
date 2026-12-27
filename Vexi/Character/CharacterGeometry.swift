import CoreGraphics

// Milestone 21a: the few numbers the companion window needs from whatever look is
// showing: where the body leans from, where the sleepy letters start, where the mouth
// opens from, and which points are Vexi (so clicks pass through the empty panel).
// Points use AppKit's y-up origin within the 210 x 210 layout square.
@MainActor
struct CharacterGeometry {
    let bodyBase: CGPoint
    let snoozeStart: CGPoint
    // nil for looks with no animated mouth.
    let mouthTop: CGPoint?
    let contains: @Sendable (CGPoint, CGRect) -> Bool

    // The original egg, built from the same expressions the window controller used before
    // Milestone 21, so nothing about it moves. A test pins the numbers.
    static let egg: CharacterGeometry = {
        let body = CharacterSilhouette.body
        return CharacterGeometry(
            bodyBase: CGPoint(x: 105 + body.centreOffset.dx, y: 105 + body.centreOffset.dy - body.size.height / 2),
            snoozeStart: CGPoint(x: 105 + body.centreOffset.dx + 42,
                                 y: 105 + body.centreOffset.dy + body.size.height / 2 - 24),
            mouthTop: CGPoint(x: 105 + body.centreOffset.dx + VexiCharacterView.mouthOffset.width,
                              y: 105 + body.centreOffset.dy - VexiCharacterView.mouthOffset.height
                                  + VexiCharacterView.mouthSize.height / 2),
            contains: { point, bounds in CharacterSilhouette.contains(point, in: bounds) }
        )
    }()

    static func geometry(for look: CharacterLook) -> CharacterGeometry {
        guard let pack = CharacterPack.pack(for: look) else { return .egg }
        return CharacterGeometry(pack: pack)
    }

    init(bodyBase: CGPoint, snoozeStart: CGPoint, mouthTop: CGPoint?,
         contains: @escaping @Sendable (CGPoint, CGRect) -> Bool) {
        self.bodyBase = bodyBase
        self.snoozeStart = snoozeStart
        self.mouthTop = mouthTop
        self.contains = contains
    }

    // A pack look: it leans from its feet, the sleepy letters start above its head, and a
    // click lands on any filled layer.
    init(pack: CharacterPack) {
        let layout = CharacterPackLayout(pack: pack)
        let size = CharacterPackLayout.viewSize
        let headTop = layout.viewBounds(of: "head")?.minY ?? size / 2
        let headRight = layout.viewBounds(of: "head")?.maxX ?? size / 2
        let paths = pack.layers
            .filter { $0.fill != nil }
            .compactMap { layout.viewPath(for: $0) }
        let hittable = paths.map(UncheckedPath.init)
        self.init(
            bodyBase: CGPoint(x: size / 2, y: CharacterPackLayout.footMargin),
            // Up and right of the head, kept low enough that the climbing letters stay inside.
            snoozeStart: CGPoint(x: min(headRight - 24, 150), y: min(size - headTop - 12, 160)),
            mouthTop: nil,
            contains: { point, bounds in
                guard point.x.isFinite, point.y.isFinite, bounds.width > 0, bounds.height > 0 else { return false }
                // Bounds are the view's own, so scale to the 210 layout square and flip y.
                let local = CGPoint(x: (point.x - bounds.minX) * size / bounds.width,
                                    y: size - (point.y - bounds.minY) * size / bounds.height)
                return hittable.contains { $0.path.contains(local) }
            }
        )
    }
}

// CGPath is immutable once built and never changed here; this lets the click test carry
// it in a Sendable closure.
private struct UncheckedPath: @unchecked Sendable {
    let path: CGPath
}
