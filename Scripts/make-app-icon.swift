// Cuts the chosen icon tile out of Design/AppIcon-source.webp (the user's Nano Banana
// image, 21 October 2026), clips it to the macOS rounded square, and draws it on a
// transparent 1024 × 1024 canvas at Apple's 824-point icon size.
// Usage: swift Scripts/make-app-icon.swift <source> <output.png>
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
// The tile inside the source image (top-left origin), measured from its pixels and
// pulled in by a few pixels so no grey background or shadow is kept.
let tile = CGRect(x: 124, y: 129, width: 769, height: 764)
let cropped = image.cropping(to: tile)!

let size = 1024, inset: CGFloat = 100, side: CGFloat = 824
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let target = CGRect(x: inset, y: inset, width: side, height: side)
let shape = NSBezierPath(roundedRect: target, xRadius: side * 0.225, yRadius: side * 0.225).cgPath
context.addPath(shape)
context.clip()
context.interpolationQuality = .high
context.draw(cropped, in: target)

let output = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL,
                                             UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(output, context.makeImage()!, nil)
CGImageDestinationFinalize(output)
