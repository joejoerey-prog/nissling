import CoreGraphics
import Foundation
import Testing

// Milestone 21a: the dachshund pack must stay the same drawing as the reference art in
// samples/dachshund_brown.svg, and it must fit the companion's layout square.
struct CharacterPackTests {
    private static let sample = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("samples/dachshund_brown.svg")

    // One drawn shape of the SVG, with the style it inherits from its parents.
    private struct Shape {
        var id: String?
        var tag: String
        var attributes: [String: String]
        var style: [String: String]
        // The data-pivot, data-anim and data-anim-idle text. A group's goes to its first shape.
        var data: [String: String]
        // The id of the group the shape is grouped under, as the pack names it (without the
        // prefix). The first shape of a group takes the group's id and is grouped under the
        // group above; the others are grouped under their own group.
        var parentID: String?
    }

    private final class SVGReader: NSObject, XMLParserDelegate {
        var shapes: [Shape] = []
        var rootTransform: String?
        private let rootID: String
        private let prefix: String
        private var inherited: [[String: String]] = [["fill": "none", "stroke": "none", "stroke-width": "1"]]
        private var insideRoot = 0
        private var pendingGroupData: [String: String]?
        private var groups: [(id: String?, seenFirst: Bool)] = []

        init(rootID: String, prefix: String) {
            self.rootID = rootID
            self.prefix = prefix
        }

        private func stripped(_ id: String?) -> String? {
            id.map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let isRoot = name == "g" && attributes["id"] == rootID
            if isRoot {
                insideRoot = 1
                rootTransform = attributes["transform"]
            } else if insideRoot > 0 { insideRoot += 1 }
            var style = inherited.last ?? [:]
            for key in ["fill", "stroke", "stroke-width"] {
                if let value = attributes[key] { style[key] = value }
            }
            inherited.append(style)
            let own = attributes.filter { ["data-pivot", "data-anim", "data-anim-idle"].contains($0.key) }
            if name == "g", !isRoot, insideRoot > 0 {
                groups.append((attributes["id"], false))
                if !own.isEmpty { pendingGroupData = own }
            }
            if insideRoot > 0, ["path", "ellipse", "circle"].contains(name) {
                var data = own
                if own.isEmpty, let pending = pendingGroupData {
                    data = pending
                    pendingGroupData = nil
                }
                var id = attributes["id"]
                var parent: String?
                if let group = groups.last {
                    if group.seenFirst {
                        parent = stripped(group.id)
                    } else {
                        id = id ?? group.id
                        groups[groups.count - 1].seenFirst = true
                        parent = groups.count >= 2 ? stripped(groups[groups.count - 2].id) : nil
                    }
                }
                shapes.append(Shape(id: id, tag: name, attributes: attributes, style: style, data: data, parentID: parent))
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            inherited.removeLast()
            if insideRoot > 1, name == "g" { groups.removeLast() }
            if insideRoot > 0 { insideRoot -= 1 }
        }
    }

    private func shapes(file: String, rootID: String, prefix: String) throws -> (shapes: [Shape], rootTransform: String?) {
        let url = Self.sample.deletingLastPathComponent().appendingPathComponent(file)
        let data = try Data(contentsOf: url)
        let reader = SVGReader(rootID: rootID, prefix: prefix)
        let parser = XMLParser(data: data)
        parser.delegate = reader
        #expect(parser.parse(), "\(file) is not valid XML")
        return (reader.shapes, reader.rootTransform)
    }

    @Test func testThePackMatchesTheReferenceSVGLayerByLayer() throws {
        try checkPack(.dachshund, file: "dachshund_brown.svg", rootID: "bd-dog", prefix: "bd-", checksParents: false)
    }

    // The cat's two documented deviations from its SVG: the ears' "twitch" is the random drift
    // (same angle range), and the tail has a quick wag the SVG does not have.
    @Test func testTheCatMatchesItsReferenceSVGLayerByLayer() throws {
        let wag = CharacterPack.Motion(kind: .wag, property: .rotate, from: -12, to: 12, periodMs: 450, intervalMs: nil)
        try checkPack(.cat, file: "cat_tuxedo.svg", rootID: "bc-cat", prefix: "bc-", checksParents: true,
                      extraMotions: ["tail": [wag]])
    }

    // The group's scale and shift are one uniform scale and a shift. CharacterPackLayout fits the
    // art to the panel width, which removes both, so the pack stores the SVG's own coordinates.
    @Test func testTheCatsGroupTransformIsAUniformScaleAndAShift() throws {
        let transform = try #require(shapes(file: "cat_tuxedo.svg", rootID: "bc-cat", prefix: "bc-").rootTransform)
        #expect(transform == "translate(32 -19) scale(0.407)")
        let scale = transform.components(separatedBy: "scale(")[1].dropLast()
        #expect(Double(scale) != nil, "one scale number means the same scale along x and y")
    }

    private func checkPack(_ pack: CharacterPack, file: String, rootID: String, prefix: String, checksParents: Bool,
                           extraMotions: [String: [CharacterPack.Motion]] = [:]) throws {
        let shapes = try shapes(file: file, rootID: rootID, prefix: prefix).shapes
        let layers = pack.layers
        #expect(shapes.count == layers.count, "\(file) and the pack have a different number of shapes")
        for (shape, layer) in zip(shapes, layers) {
            if let id = shape.id { #expect(id == prefix + layer.id) }
            if checksParents, let parent = shape.parentID { #expect(layer.parent == parent, "\(layer.id): group parent differs") }
            switch layer.shape {
            case .path(let text):
                #expect(shape.tag == "path", Comment(rawValue: layer.id))
                #expect(shape.attributes["d"] == text, "\(layer.id): path text differs")
            case .ellipse(let cx, let cy, let rx, let ry):
                #expect(["ellipse", "circle"].contains(shape.tag), Comment(rawValue: layer.id))
                func number(_ key: String) -> Double { Double(shape.attributes[key] ?? "") ?? .nan }
                #expect(number("cx") == cx, Comment(rawValue: layer.id))
                #expect(number("cy") == cy, Comment(rawValue: layer.id))
                #expect((shape.tag == "circle" ? number("r") : number("rx")) == rx, Comment(rawValue: layer.id))
                #expect((shape.tag == "circle" ? number("r") : number("ry")) == ry, Comment(rawValue: layer.id))
            }
            func colour(_ value: String?) -> String? { value == nil || value == "none" ? nil : value?.uppercased() }
            #expect(layer.fill == colour(shape.style["fill"]), "\(layer.id): fill differs")
            #expect(layer.stroke == colour(shape.style["stroke"]), "\(layer.id): stroke differs")
            #expect(layer.strokeWidth == Double(shape.style["stroke-width"] ?? ""), "\(layer.id): outline width differs")
            let rotation = shape.attributes["transform"]
                .flatMap { $0.hasPrefix("rotate(") ? Double($0.dropFirst(7).split(separator: " ").first ?? "") : nil } ?? 0
            #expect(layer.rotation == rotation, "\(layer.id): rotation differs")
            let pivot = shape.data["data-pivot"].map { text -> CGPoint in
                let parts = text.split(separator: ",").compactMap { Double($0) }
                return CGPoint(x: parts[0], y: parts[1])
            }
            #expect(layer.pivot == pivot, "\(layer.id): pivot differs")
            let motions = ["data-anim", "data-anim-idle"].compactMap { shape.data[$0] }.compactMap(Self.motion)
                + (extraMotions[layer.id] ?? [])
            #expect(layer.motions == motions, "\(layer.id): motion settings differ")
            #expect((layer.motions.count - (extraMotions[layer.id]?.count ?? 0)) == ["data-anim", "data-anim-idle"].filter { shape.data[$0] != nil }.count, "\(layer.id): a motion text did not parse")
        }
    }

    // "wag rotate -12..12 500ms" or "blink scaleY 1..0.1 150ms every 4000ms". The art's fixed
    // "flap" and "twitch" become the pack's random "drift" with the same angle range and no
    // period (Milestone 21c): the ears move gently and never repeat.
    private static func motion(_ text: String) -> CharacterPack.Motion? {
        let words = text.split(separator: " ").map(String.init)
        guard words.count == 4 || words.count == 6,
              let kind = CharacterPack.Motion.Kind(rawValue: ["flap", "twitch"].contains(words[0]) ? "drift" : words[0]),
              let property = CharacterPack.Motion.Property(rawValue: words[1]),
              words[3].hasSuffix("ms"),
              let period = Double(words[3].dropLast(2)) else { return nil }
        let range = words[2].components(separatedBy: "..").compactMap(Double.init)
        guard range.count == 2 else { return nil }
        var interval: Double?
        if words.count == 6 {
            guard words[4] == "every", words[5].hasSuffix("ms"), let value = Double(words[5].dropLast(2)) else { return nil }
            interval = value
        }
        if kind == .drift {
            return CharacterPack.Motion(kind: .drift, property: property, from: range[0], to: range[1],
                                        periodMs: 0, intervalMs: nil)
        }
        return CharacterPack.Motion(kind: kind, property: property, from: range[0], to: range[1],
                                    periodMs: period, intervalMs: interval)
    }

    @Test func testTheTailHasASeparateSlowSwayAndFastWag() throws {
        let sway = try #require(CharacterPack.dachshund.motion(.sway, of: "tail"))
        let wag = try #require(CharacterPack.dachshund.motion(.wag, of: "tail"))
        #expect(wag.periodMs == 500)
        #expect(sway.periodMs == 1600)
        #expect(sway.periodMs > wag.periodMs, "the idle sway must be slower than the wag")
        #expect(sway.to == 12)
        #expect(sway.from == -12)
    }

    @Test func testEveryMovingLayerHasAPivot() {
        for layer in CharacterPack.dachshund.layers where !layer.motions.isEmpty {
            #expect(layer.pivot != nil, "\(layer.id) moves but has no pivot")
        }
    }

    @Test(arguments: ["tail", "leg-back-far", "leg-front-far", "leg-back-near", "leg-front-near", "head", "ear", "body"])
    func testNamedMovingLayerHasAPivot(id: String) {
        #expect((CharacterPack.dachshund.layer(id)?.pivot) != nil, Comment(rawValue: id))
    }

    @Test func testLayerIdsAreUnique() {
        let ids = CharacterPack.dachshund.layers.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test(arguments: ["tail", "body", "head", "ear", "eye", "eye-far", "nose", "mouth",
                      "leg-back-far", "leg-front-far", "leg-back-near", "leg-front-near", "collar"])
    func testTheExpectedLayerExists(needed: String) {
        let ids = CharacterPack.dachshund.layers.map(\.id)
        #expect(ids.contains(needed), Comment(rawValue: needed))
    }

    @Test func testTheEggIsNotAPack() {
        #expect(CharacterPack.pack(for: .egg) == nil)
        #expect(CharacterPack.pack(for: .dachshund) == CharacterPack.dachshund)
    }

    @Test(arguments: CharacterLook.allCases)
    func testEveryLookHasALabelAndAName(look: CharacterLook) {
        #expect(!look.displayName.isEmpty)
        #expect(look.accessibilityLabel.hasPrefix("Nissling"))
    }

    @Test func testTheEggKeepsItsSpokenLabel() {
        #expect(CharacterLook.egg.accessibilityLabel == "Nissling, a translucent glass companion", "the egg's spoken label must not change")
    }

    @Test func testTheArtFitsTheLayoutSquareStandingOnTheFootLine() throws {
        let layout = CharacterPackLayout(pack: .dachshund)
        let size = CharacterPackLayout.viewSize
        var fitted = CGRect.null
        for layer in layout.pack.layers {
            guard let path = layout.viewPath(for: layer) else { Issue.record(Comment(rawValue: layer.id)); return }
            fitted = fitted.union(path.boundingBoxOfPath.insetBy(dx: -layer.strokeWidth * layout.scale / 2,
                                                                 dy: -layer.strokeWidth * layout.scale / 2))
        }
        #expect(abs((fitted.width) - (CharacterPackLayout.artWidth)) <= 0.5)
        #expect(abs((fitted.midX) - (size / 2)) <= 0.5)
        #expect(abs((fitted.maxY) - (size - CharacterPackLayout.footMargin)) <= 0.5)
        #expect(fitted.minX >= 0)
        #expect(fitted.maxX <= size)
        #expect(fitted.minY >= 0)
    }
}
