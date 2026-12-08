import AppKit

let size = NSSize(width: 1024, height: 1024)
let context = CGContext(
    data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
NSColor(calibratedRed: 0.02, green: 0.07, blue: 0.05, alpha: 1).setFill()
NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
NSColor(calibratedRed: 0.19, green: 0.83, blue: 0.37, alpha: 1).setFill()
let bird = NSBezierPath()
bird.move(to: NSPoint(x: 230, y: 240))
bird.curve(to: NSPoint(x: 570, y: 480), controlPoint1: NSPoint(x: 410, y: 230), controlPoint2: NSPoint(x: 520, y: 330))
bird.curve(to: NSPoint(x: 810, y: 630), controlPoint1: NSPoint(x: 780, y: 390), controlPoint2: NSPoint(x: 860, y: 520))
bird.line(to: NSPoint(x: 900, y: 630))
bird.line(to: NSPoint(x: 805, y: 685))
bird.curve(to: NSPoint(x: 630, y: 670), controlPoint1: NSPoint(x: 790, y: 800), controlPoint2: NSPoint(x: 650, y: 780))
bird.curve(to: NSPoint(x: 215, y: 820), controlPoint1: NSPoint(x: 540, y: 750), controlPoint2: NSPoint(x: 350, y: 825))
bird.curve(to: NSPoint(x: 510, y: 545), controlPoint1: NSPoint(x: 200, y: 640), controlPoint2: NSPoint(x: 370, y: 560))
bird.close()
bird.fill()
NSColor.black.setFill()
NSBezierPath(ovalIn: NSRect(x: 745, y: 680, width: 22, height: 22)).fill()
NSGraphicsContext.restoreGraphicsState()
let representation = NSBitmapImageRep(cgImage: context.makeImage()!)
try representation.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
