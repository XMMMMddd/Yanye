import AppKit
import SwiftUI

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let scriptURL = URL(fileURLWithPath: #filePath)
let artworkURL = scriptURL.deletingLastPathComponent().appendingPathComponent("IconArtwork.png")
let size = 1024
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tile = RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: tileRect).cgPath

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x101828, alpha: 0.24))
context.setFillColor(color(0xFFFFFF))
context.addPath(tile)
context.fillPath()
context.restoreGState()

guard let source = NSImage(contentsOf: artworkURL),
      let cgArtwork = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Missing icon artwork at \(artworkURL.path)\n", stderr)
    exit(1)
}
context.saveGState()
context.addPath(tile)
context.clip()
context.interpolationQuality = .high
context.draw(cgArtwork, in: tileRect)
context.restoreGState()

context.addPath(tile)
context.setStrokeColor(color(0xD5DCE7, alpha: 0.66))
context.setLineWidth(2)
context.strokePath()

try bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
