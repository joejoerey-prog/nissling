import CoreGraphics
import Testing

struct SVGPathParserTests {
    @Test func testALineAndAClosedShape() throws {
        let path = try #require(SVGPathParser.path(from: "M10 20 L30 20 L30 40 Z"))
        #expect(path.boundingBoxOfPath == CGRect(x: 10, y: 20, width: 20, height: 20))
        #expect(path.contains(CGPoint(x: 25, y: 25)))
        #expect(!path.contains(CGPoint(x: 12, y: 38)))
    }

    @Test func testHorizontalAndVerticalLines() throws {
        let path = try #require(SVGPathParser.path(from: "M0 0 H50 V30 H0 Z"))
        #expect(path.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 50, height: 30))
    }

    @Test func testACurveEndsWhereItSays() throws {
        let path = try #require(SVGPathParser.path(from: "M0 0 C0 10 10 20 20 20"))
        #expect(path.currentPoint == CGPoint(x: 20, y: 20))
    }

    @Test func testRepeatedCurvesAndImplicitLinesAfterAMove() throws {
        let curves = try #require(SVGPathParser.path(from: "M0 0 C0 5 5 10 10 10 10 5 5 0 0 0 Z"))
        #expect(abs(curves.boundingBoxOfPath.width - 10) <= 0.5)
        let lines = try #require(SVGPathParser.path(from: "M0 0 10 0 10 10 Z"))
        #expect(lines.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    @Test func testNegativeAndDecimalNumbersAndCommas() throws {
        let path = try #require(SVGPathParser.path(from: "M-5.5,-2.25 L4.5,7.75"))
        #expect(path.boundingBoxOfPath == CGRect(x: -5.5, y: -2.25, width: 10, height: 10))
        // A minus sign starts a new number without a separator.
        let packed = try #require(SVGPathParser.path(from: "M10-5L20-15"))
        #expect(packed.boundingBoxOfPath == CGRect(x: 10, y: -15, width: 10, height: 10))
    }

    @Test func testAnythingElseIsRejected() {
        #expect(SVGPathParser.path(from: "") == nil)
        #expect(SVGPathParser.path(from: "L10 10") == nil, "must start with a move")
        #expect(SVGPathParser.path(from: "M0 0 Q5 5 10 10") == nil, "quadratic curves are not supported")
        #expect(SVGPathParser.path(from: "M0 0 l10 10") == nil, "relative commands are not supported")
        #expect(SVGPathParser.path(from: "M0 0 A5 5 0 0 1 10 10") == nil, "arcs are not supported")
        #expect(SVGPathParser.path(from: "M0") == nil, "a missing number")
        #expect(SVGPathParser.path(from: "M0 0 C1 2 3 4 5") == nil, "a curve with too few numbers")
        #expect(SVGPathParser.path(from: "M0 0 L1 x") == nil, "a stray letter")
        #expect(SVGPathParser.path(from: "M0 0 L1 #2") == nil, "a stray symbol")
    }

    @Test(arguments: CharacterPack.dachshund.layers + CharacterPack.cat.layers)
    func testEveryDachshundLayerPathParses(layer: CharacterPack.Layer) {
        #expect(CharacterPackLayout.path(for: layer) != nil, "\(layer.id) does not parse")
    }
}
