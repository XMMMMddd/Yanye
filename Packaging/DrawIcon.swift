import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let frame = NSRect(x: 100, y: 100, width: 824, height: 824)
let tile = NSBezierPath(roundedRect: frame, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.46, blue: 0.39, alpha: 1),
           ending: NSColor(srgbRed: 0.10, green: 0.26, blue: 0.22, alpha: 1))?.draw(in: tile, angle: -60)
NSColor(srgbRed: 0.98, green: 0.96, blue: 0.88, alpha: 1).setFill()
let paper = NSBezierPath()
paper.move(to: NSPoint(x: 348, y: 720))
paper.line(to: NSPoint(x: 579, y: 720))
paper.line(to: NSPoint(x: 686, y: 613))
paper.line(to: NSPoint(x: 686, y: 342))
paper.curve(to: NSPoint(x: 654, y: 310), controlPoint1: NSPoint(x: 686, y: 318), controlPoint2: NSPoint(x: 678, y: 310))
paper.line(to: NSPoint(x: 370, y: 310))
paper.curve(to: NSPoint(x: 338, y: 342), controlPoint1: NSPoint(x: 346, y: 310), controlPoint2: NSPoint(x: 338, y: 318))
paper.line(to: NSPoint(x: 338, y: 700))
paper.curve(to: NSPoint(x: 348, y: 720), controlPoint1: NSPoint(x: 338, y: 709), controlPoint2: NSPoint(x: 340, y: 720))
paper.close()
paper.fill()

NSColor(srgbRed: 0.81, green: 0.83, blue: 0.72, alpha: 1).setFill()
let fold = NSBezierPath()
fold.move(to: NSPoint(x: 579, y: 720))
fold.line(to: NSPoint(x: 579, y: 613))
fold.line(to: NSPoint(x: 686, y: 613))
fold.close()
fold.fill()

let glyph = "λ" as NSString
let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont(name: "Georgia", size: 234) ?? NSFont.systemFont(ofSize: 234),
    .foregroundColor: NSColor(srgbRed: 0.13, green: 0.35, blue: 0.28, alpha: 1)
]
glyph.draw(at: NSPoint(x: 512 - glyph.size(withAttributes: attributes).width / 2, y: 360),
           withAttributes: attributes)
NSGraphicsContext.restoreGraphicsState()
try bitmap.representation(using: .png, properties: [:])!.write(to: output)
