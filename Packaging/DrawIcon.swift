import AppKit
import SwiftUI

let output = URL(fileURLWithPath: CommandLine.arguments[1])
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
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func fill(_ path: CGPath, color: CGColor) {
    context.setFillColor(color)
    context.addPath(path)
    context.fillPath()
}

func shade(_ path: CGPath, from top: UInt32, to bottom: UInt32) {
    let bounds = path.boundingBoxOfPath
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [color(top), color(bottom)] as CFArray,
                              locations: nil)!
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(gradient, start: CGPoint(x: bounds.midX, y: bounds.maxY),
                               end: CGPoint(x: bounds.midX, y: bounds.minY), options: [])
    context.restoreGState()
}

func shadow(_ path: CGPath, fillColor: CGColor, tint: CGColor, offset: CGSize, blur: CGFloat) {
    context.saveGState()
    context.setShadow(offset: offset, blur: blur, color: tint)
    fill(path, color: fillColor)
    context.restoreGState()
}

let tile = RoundedRectangle(cornerRadius: 185.4, style: .continuous)
    .path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath
shadow(tile, fillColor: color(0xFFFFFF), tint: color(0x101828, alpha: 0.24),
       offset: CGSize(width: 0, height: -12), blur: 28)
shade(tile, from: 0xFFFFFF, to: 0xF7F9FD)
context.addPath(tile)
context.setStrokeColor(color(0xD5DCE7, alpha: 0.66))
context.setLineWidth(2)
context.strokePath()

// The diagonal corner keeps the rear layer readable as a document.
let page = CGMutablePath()
page.move(to: CGPoint(x: 413, y: 762))
page.addLine(to: CGPoint(x: 656, y: 762))
page.addQuadCurve(to: CGPoint(x: 683, y: 751), control: CGPoint(x: 672, y: 762))
page.addLine(to: CGPoint(x: 769, y: 665))
page.addQuadCurve(to: CGPoint(x: 780, y: 638), control: CGPoint(x: 780, y: 654))
page.addLine(to: CGPoint(x: 780, y: 311))
page.addQuadCurve(to: CGPoint(x: 735, y: 266), control: CGPoint(x: 780, y: 266))
page.addLine(to: CGPoint(x: 413, y: 266))
page.addQuadCurve(to: CGPoint(x: 368, y: 311), control: CGPoint(x: 368, y: 266))
page.addLine(to: CGPoint(x: 368, y: 717))
page.addQuadCurve(to: CGPoint(x: 413, y: 762), control: CGPoint(x: 368, y: 762))
page.closeSubpath()
shadow(page, fillColor: color(0x2B65D4), tint: color(0x244F94, alpha: 0.27),
       offset: CGSize(width: 0, height: -14), blur: 24)
shade(page, from: 0x4FA6F3, to: 0x2453B7)

let fold = CGMutablePath()
fold.move(to: CGPoint(x: 656, y: 762))
fold.addLine(to: CGPoint(x: 656, y: 683))
fold.addQuadCurve(to: CGPoint(x: 686, y: 653), control: CGPoint(x: 656, y: 653))
fold.addLine(to: CGPoint(x: 778, y: 653))
fold.addQuadCurve(to: CGPoint(x: 769, y: 665), control: CGPoint(x: 774, y: 660))
fold.addLine(to: CGPoint(x: 683, y: 751))
fold.addQuadCurve(to: CGPoint(x: 656, y: 762), control: CGPoint(x: 672, y: 762))
fold.closeSubpath()
shade(fold, from: 0xBAE8FF, to: 0x73BBF8)

for (y, width): (CGFloat, CGFloat) in [(573, 181), (513, 181), (453, 128)] {
    let line = CGPath(roundedRect: CGRect(x: 527, y: y, width: width, height: 26),
                      cornerWidth: 13, cornerHeight: 13, transform: nil)
    fill(line, color: color(0xE4F4FF, alpha: 0.83))
}

let badge = RoundedRectangle(cornerRadius: 48, style: .continuous)
    .path(in: CGRect(x: 244, y: 378, width: 254, height: 254)).cgPath
shadow(badge, fillColor: color(0x153F9E), tint: color(0x13295E, alpha: 0.38),
       offset: CGSize(width: 1, height: -12), blur: 20)
shade(badge, from: 0x326FE6, to: 0x173C9C)
context.addPath(badge)
context.setStrokeColor(color(0xC0DCFF, alpha: 0.28))
context.setLineWidth(3)
context.strokePath()

let monogram = CGMutablePath()
monogram.move(to: CGPoint(x: 321, y: 560))
monogram.addLine(to: CGPoint(x: 371, y: 500))
monogram.addLine(to: CGPoint(x: 421, y: 560))
monogram.move(to: CGPoint(x: 371, y: 500))
monogram.addLine(to: CGPoint(x: 371, y: 449))
context.setStrokeColor(color(0xFFFFFF))
context.setLineCap(.round)
context.setLineJoin(.round)
context.setLineWidth(35)
context.addPath(monogram)
context.strokePath()

try bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
