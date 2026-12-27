import CoreGraphics

// Milestone 21a: where a pack's layers land in the companion's 210-point layout square.
// Pure geometry, so tests can check it without drawing. Pack coordinates and view
// coordinates both have y pointing down.
struct CharacterPackLayout {
    static let viewSize: CGFloat = 210
    // The art is as wide as the egg's panel allows, centred, with its feet this far above
    // the bottom edge (the egg's toes sit about 5 points above it).
    static let artWidth: CGFloat = 190
    static let footMargin: CGFloat = 8

    let pack: CharacterPack
    // Pack coordinates to view coordinates.
    let transform: CGAffineTransform
    // The painted art in pack coordinates, outlines included.
    let artBounds: CGRect

    init(pack: CharacterPack) {
        self.pack = pack
        var bounds = CGRect.null
        for layer in pack.layers {
            guard let path = Self.path(for: layer) else { continue }
            bounds = bounds.union(path.boundingBoxOfPath.insetBy(dx: -layer.strokeWidth / 2, dy: -layer.strokeWidth / 2))
        }
        artBounds = bounds
        guard !bounds.isNull, bounds.width > 0 else {
            transform = .identity
            return
        }
        let scale = Self.artWidth / bounds.width
        let originX = (Self.viewSize - bounds.width * scale) / 2
        let bottom = Self.viewSize - Self.footMargin
        transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: originX - bounds.minX * scale,
            ty: bottom - bounds.maxY * scale
        )
    }

    // The layer's shape in pack coordinates, rotated about its centre where it says so.
    static func path(for layer: CharacterPack.Layer) -> CGPath? {
        switch layer.shape {
        case .path(let text):
            return SVGPathParser.path(from: text)
        case .ellipse(let cx, let cy, let rx, let ry):
            let base = CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil)
            guard layer.rotation != 0 else { return base }
            let radians = layer.rotation * .pi / 180
            var rotate = CGAffineTransform(translationX: cx, y: cy)
                .rotated(by: radians)
                .translatedBy(x: -cx, y: -cy)
            return base.copy(using: &rotate)
        }
    }

    // The layer's shape in view coordinates (y down).
    func viewPath(for layer: CharacterPack.Layer) -> CGPath? {
        var move = transform
        return Self.path(for: layer)?.copy(using: &move)
    }

    var scale: CGFloat { transform.a }

    // A layer's painted bounds in view coordinates (y down), or nil if it has no shape.
    func viewBounds(of id: String) -> CGRect? {
        guard let layer = pack.layer(id), let path = viewPath(for: layer) else { return nil }
        return path.boundingBoxOfPath
    }

    // MARK: Poses

    // One pose about a point, in view coordinates: turn, vertical scale, then shift.
    private func poseTransform(_ pose: PackMotion.Pose, about pivot: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
            .concatenating(CGAffineTransform(rotationAngle: pose.rotation * .pi / 180))
            .concatenating(CGAffineTransform(scaleX: 1, y: pose.scaleY))
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
            .concatenating(CGAffineTransform(translationX: pose.offset.width * scale, y: pose.offset.height * scale))
    }

    // Where a layer turns and scales from, in view coordinates: its pivot, else its middle.
    private func viewPivot(of layer: CharacterPack.Layer) -> CGPoint {
        if let pivot = layer.pivot { return pivot.applying(transform) }
        let box = viewPath(for: layer)?.boundingBoxOfPath ?? .zero
        return CGPoint(x: box.midX, y: box.midY)
    }

    // The layers above this one, nearest first. A missing id or a loop ends the chain.
    func ancestors(of layer: CharacterPack.Layer) -> [CharacterPack.Layer] {
        var chain: [CharacterPack.Layer] = []
        var next = layer.parent
        while let id = next, let parent = pack.layer(id), !chain.contains(where: { $0.id == id }), parent.id != layer.id {
            chain.append(parent)
            next = parent.parent
        }
        return chain
    }

    // The parts of a layer's move, in order. The view draws them as separate steps (the
    // offset as a plain `.offset`, which SwiftUI places a little differently from a matrix,
    // and the dachshund baseline pictures rely on that), and `transform` joins them.
    //
    // Its own pose about its own pivot: a turn and a vertical scale.
    func ownTransform(for layer: CharacterPack.Layer, poses: [String: PackMotion.Pose]) -> CGAffineTransform {
        var pose = poses[layer.id] ?? PackMotion.Pose()
        pose.offset = .zero
        return poseTransform(pose, about: viewPivot(of: layer))
    }

    // Its own shift, in view points.
    func ownOffset(for layer: CharacterPack.Layer, poses: [String: PackMotion.Pose]) -> CGSize {
        let offset = poses[layer.id]?.offset ?? .zero
        return CGSize(width: offset.width * scale, height: offset.height * scale)
    }

    // Where the eye-closing squash is centred, in view coordinates: the pivot of the top
    // eye layer with a pivot among this layer and the ones above it (so an eye and its
    // pupil close together), else the middle of the layer's own box.
    func closeAnchor(for layer: CharacterPack.Layer) -> CGPoint {
        if let pivot = ([layer] + ancestors(of: layer)).last(where: { pack.eyeLayers.contains($0.id) && $0.pivot != nil })?.pivot {
            return pivot.applying(transform)
        }
        let box = viewPath(for: layer)?.boundingBoxOfPath ?? .zero
        return CGPoint(x: box.midX, y: box.midY)
    }

    // Each ancestor's pose about that ancestor's pivot, outward.
    func ancestorTransform(for layer: CharacterPack.Layer, poses: [String: PackMotion.Pose]) -> CGAffineTransform {
        ancestors(of: layer).reduce(CGAffineTransform.identity) {
            $0.concatenating(poseTransform(poses[$1.id] ?? PackMotion.Pose(), about: viewPivot(of: $1)))
        }
    }

    // The whole move of one layer in view coordinates (y down): own pose, own shift, then
    // the eye-closing squash, then the ancestors. The view draws the squash with an animatable
    // `scaleEffect` about `closeAnchor`, which is the same move.
    func transform(for layer: CharacterPack.Layer, poses: [String: PackMotion.Pose], closed: Bool = false) -> CGAffineTransform {
        let offset = ownOffset(for: layer, poses: poses)
        return ownTransform(for: layer, poses: poses)
            .concatenating(CGAffineTransform(translationX: offset.width, y: offset.height))
            .concatenating(closed ? poseTransform(PackMotion.Pose(scaleY: 0.1), about: closeAnchor(for: layer)) : .identity)
            .concatenating(ancestorTransform(for: layer, poses: poses))
    }
}
