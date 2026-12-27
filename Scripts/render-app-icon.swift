// Draws the Nissling app icon (the egg with a thought bubble, on indigo) straight from
// vector shapes into a transparent 1024 × 1024 PNG. The shapes match the logo design
// canvas, so no outside image is involved. The tile is Apple's 824-point icon size with
// the same rounding the old icon used, centred on the canvas.
// Usage: swift Scripts/render-app-icon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func colour(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let size = 1024, inset: CGFloat = 100, side: CGFloat = 824
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// Indigo rounded tile.
let tile = CGRect(x: inset, y: inset, width: side, height: side)
context.addPath(CGPath(roundedRect: tile, cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil))
context.setFillColor(colour(0x2B2F6B))
context.fillPath()

// From here on, draw in the design's 200 × 200 units with the origin at the top left.
let scale = side / 200
context.translateBy(x: inset, y: inset + side)
context.scaleBy(x: scale, y: -scale)
context.setLineCap(.round)
context.setLineJoin(.round)

func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGRect {
    CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
}

// Egg body, yellow at the top fading to green, with a white rim.
let egg = CGMutablePath()
egg.move(to: CGPoint(x: 100, y: 28))
egg.addCurve(to: CGPoint(x: 152, y: 112), control1: CGPoint(x: 132, y: 28), control2: CGPoint(x: 152, y: 78))
egg.addCurve(to: CGPoint(x: 100, y: 168), control1: CGPoint(x: 152, y: 146), control2: CGPoint(x: 130, y: 168))
egg.addCurve(to: CGPoint(x: 48, y: 112), control1: CGPoint(x: 70, y: 168), control2: CGPoint(x: 48, y: 146))
egg.addCurve(to: CGPoint(x: 100, y: 28), control1: CGPoint(x: 48, y: 78), control2: CGPoint(x: 68, y: 28))
egg.closeSubpath()
let gradient = CGGradient(colorsSpace: space,
                          colors: [colour(0xFFE61A), colour(0xF4E825), colour(0x2FD455), colour(0x26D14D)] as CFArray,
                          locations: [0, 0.42, 0.8, 1])!
context.saveGState()
context.addPath(egg)
context.clip()
context.drawLinearGradient(gradient, start: CGPoint(x: 100, y: 28), end: CGPoint(x: 100, y: 168), options: [])
context.restoreGState()
context.addPath(egg)
context.setStrokeColor(colour(0xFFFFFF))
context.setLineWidth(5)
context.strokePath()

// Shine.
context.move(to: CGPoint(x: 74, y: 52))
context.addQuadCurve(to: CGPoint(x: 57, y: 94), control: CGPoint(x: 60, y: 72))
context.setStrokeColor(colour(0xFFFFFF, 0.85))
context.setLineWidth(4.5)
context.strokePath()

// Eyes.
context.setFillColor(colour(0xFFFFFF))
context.fillEllipse(in: ellipse(80, 98, 11, 14))
context.fillEllipse(in: ellipse(120, 98, 11, 14))
context.setFillColor(colour(0x14162B))
context.fillEllipse(in: ellipse(82, 101, 6.5, 6.5))
context.fillEllipse(in: ellipse(118, 101, 6.5, 6.5))
context.setFillColor(colour(0xFFFFFF))
context.fillEllipse(in: ellipse(84.5, 97.5, 2.2, 2.2))
context.fillEllipse(in: ellipse(120.5, 97.5, 2.2, 2.2))

// Cheeks and smile.
context.setFillColor(colour(0xFF6B61, 0.65))
context.fillEllipse(in: ellipse(64, 124, 9, 6))
context.fillEllipse(in: ellipse(136, 124, 9, 6))
context.move(to: CGPoint(x: 91, y: 125))
context.addQuadCurve(to: CGPoint(x: 109, y: 125), control: CGPoint(x: 100, y: 134))
context.setStrokeColor(colour(0x14162B))
context.setLineWidth(3.5)
context.strokePath()

// Thought bubbles.
context.setStrokeColor(colour(0xFFFFFF))
context.setLineWidth(4)
context.strokeEllipse(in: ellipse(158, 50, 6, 6))
context.strokeEllipse(in: ellipse(172, 30, 10, 10))

let output = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL,
                                             UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(output, context.makeImage()!, nil)
guard CGImageDestinationFinalize(output) else { fatalError("Could not write the PNG") }
