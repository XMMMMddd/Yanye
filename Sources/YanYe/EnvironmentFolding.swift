import AppKit
import CoreText
import QuartzCore
import SwiftUI

enum TeXEnvironmentKind: Equatable {
    case figure
    case table
    case other

    static func classify(_ rawName: String) -> TeXEnvironmentKind {
        let normalized = rawName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*"))
        switch normalized {
        case "figure", "sidewaysfigure", "wrapfigure", "scfigure", "marginfigure",
             "subfigure", "tikzpicture", "pgfpicture", "pspicture":
            return .figure
        case "table", "sidewaystable", "longtable", "supertabular", "xtabular",
             "wraptable", "sctable", "subtable", "threeparttable", "threeparttablex",
             "tabular", "tabularx", "tabulary", "deluxetable":
            return .table
        default:
            return .other
        }
    }
}

struct TeXEnvironmentBlock: Equatable {
    let name: String
    let kind: TeXEnvironmentKind
    let openRange: NSRange
    let closeRange: NSRange
    let openLineRange: NSRange
    let openLineContentEnd: Int
    let foldRange: NSRange
    let lineCount: Int
    let isNestedSameKind: Bool

    var fullRange: NSRange {
        NSRange(location: openLineRange.location, length: NSMaxRange(foldRange) - openLineRange.location)
    }
}

enum TeXEnvironmentScanner {
    private static let environmentTagRegex = try! NSRegularExpression(
        pattern: #"\\\\|\\(begin|end)\s*\{([^{}\r\n]+)\}"#
    )

    static func scan(_ text: String) -> [TeXEnvironmentBlock] {
        guard !text.isEmpty else { return [] }
        let (masked, _) = TeXStructure.maskedSource(text)
        let original = text as NSString
        let code = masked as NSString
        let whole = NSRange(location: 0, length: code.length)

        struct OpenEntry {
            let name: String
            let kind: TeXEnvironmentKind
            let openRange: NSRange
            let isNestedSameKind: Bool
        }

        var stack: [OpenEntry] = []
        var blocks: [TeXEnvironmentBlock] = []

        environmentTagRegex.enumerateMatches(in: masked, range: whole) { match, _, _ in
            guard let match, match.range(at: 1).location != NSNotFound,
                  match.range(at: 2).location != NSNotFound else { return }
            let directive = code.substring(with: match.range(at: 1))
            let name = code.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != "document" else { return }

            if directive == "begin" {
                let kind = TeXEnvironmentKind.classify(name)
                let nestedSameKind = kind != .other && stack.contains { $0.kind == kind }
                stack.append(OpenEntry(name: name, kind: kind, openRange: match.range, isNestedSameKind: nestedSameKind))
            } else if let openIndex = stack.lastIndex(where: { $0.name == name }) {
                let entry = stack[openIndex]
                stack.removeSubrange(openIndex...)

                let openLineRange = original.lineRange(for: entry.openRange)
                let foldStart = NSMaxRange(openLineRange)
                let closeLineRange = original.lineRange(for: match.range)
                let foldEnd = NSMaxRange(closeLineRange)
                guard foldEnd > foldStart else { return }

                var contentsEnd = openLineRange.location
                original.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: entry.openRange)
                var trimmedEnd = contentsEnd
                while trimmedEnd > entry.openRange.location {
                    let ch = original.character(at: trimmedEnd - 1)
                    if ch == 32 || ch == 9 {
                        trimmedEnd -= 1
                    } else {
                        break
                    }
                }

                let foldRange = NSRange(location: foldStart, length: foldEnd - foldStart)
                let lineCount = Self.countLines(in: original, range: foldRange)
                guard lineCount > 0 else { return }

                blocks.append(TeXEnvironmentBlock(
                    name: entry.name,
                    kind: entry.kind,
                    openRange: entry.openRange,
                    closeRange: match.range,
                    openLineRange: openLineRange,
                    openLineContentEnd: max(NSMaxRange(entry.openRange), trimmedEnd),
                    foldRange: foldRange,
                    lineCount: lineCount,
                    isNestedSameKind: entry.isNestedSameKind
                ))
            }
        }

        // Keep the outermost block when multiple \begin{...} tags share the same opening line.
        var byOpeningLine: [Int: TeXEnvironmentBlock] = [:]
        for block in blocks {
            if let existing = byOpeningLine[block.openLineRange.location] {
                if block.openRange.location < existing.openRange.location {
                    byOpeningLine[block.openLineRange.location] = block
                }
            } else {
                byOpeningLine[block.openLineRange.location] = block
            }
        }
        return byOpeningLine.values.sorted { $0.openRange.location < $1.openRange.location }
    }

    private static func countLines(in source: NSString, range: NSRange) -> Int {
        var count = 0
        var index = range.location
        let limit = NSMaxRange(range)
        while index < limit {
            let ch = source.character(at: index)
            if ch == 10 {
                count += 1
            } else if ch == 13 && (index + 1 >= limit || source.character(at: index + 1) != 10) {
                count += 1
            }
            index += 1
        }
        if limit > range.location {
            let last = source.character(at: limit - 1)
            if last != 10 && last != 13 { count += 1 }
        }
        return count
    }
}

@MainActor
final class EnvironmentBadgeRenderer {
    private struct Key: Hashable {
        let kind: TeXEnvironmentKind
        let label: String
        let folded: Bool
        let fontPoints: Int
        let scaleMilli: Int
        let capHeightMilli: Int
    }

    struct Badge {
        let light: CGImage
        let dark: CGImage
        let size: NSSize
        let baseline: CGFloat
    }

    static let shared = EnvironmentBadgeRenderer()
    private var cache: [Key: Badge] = [:]

    static func accentColor(for kind: TeXEnvironmentKind) -> NSColor {
        switch kind {
        case .figure: PaperPalette.commentQuestion
        case .table: PaperPalette.mathDelimiter
        case .other: PaperPalette.comment
        }
    }

    static func tintedSymbol(_ image: NSImage, color: NSColor) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let copy = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        copy.isTemplate = false
        return copy
    }

    func badge(for block: TeXEnvironmentBlock, folded: Bool, font: NSFont, scale: CGFloat) -> Badge? {
        if !folded && (block.kind == .other || block.isNestedSameKind) { return nil }

        let label: String
        let symbolName: String
        let accessibilityLabel: String
        switch block.kind {
        case .figure:
            label = folded ? "图片 · \(block.lineCount) 行" : "图片"
            symbolName = "photo"
            accessibilityLabel = "图片环境"
        case .table:
            label = folded ? "表格 · \(block.lineCount) 行" : "表格"
            symbolName = "tablecells"
            accessibilityLabel = "表格环境"
        case .other:
            label = "\(block.name) · \(block.lineCount) 行"
            symbolName = "ellipsis"
            accessibilityLabel = "已折叠环境"
        }

        let accentBase = Self.accentColor(for: block.kind)
        let points = font.pointSize
        let key = Key(
            kind: block.kind,
            label: label,
            folded: folded,
            fontPoints: Int((points * 10).rounded()),
            scaleMilli: Int((scale * 1000).rounded()),
            capHeightMilli: Int((font.capHeight * 1000).rounded())
        )
        if let cached = cache[key] { return cached }

        let pillHeight = round(max(16, font.capHeight + 5.5))
        let badgeFontSize = max(9.5, round(points * 0.68 * 2) / 2)
        let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: badgeFontSize, weight: .medium)
        let iconPointSize = max(9, round(points * 0.58 * 2) / 2)
        let iconConfig = NSImage.SymbolConfiguration(pointSize: iconPointSize, weight: .medium)
        let baseIcon = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(iconConfig)

        let measureAttr = NSAttributedString(string: label, attributes: [.font: badgeFont])
        let ctMeasureLine = CTLineCreateWithAttributedString(measureAttr)
        let glyphBounds = CTLineGetBoundsWithOptions(ctMeasureLine, .useGlyphPathBounds)
        let iconSize = baseIcon?.size ?? NSSize(width: iconPointSize, height: iconPointSize)

        let innerPaddingLeft: CGFloat = 6.0
        let innerPaddingRight: CGFloat = 6.5
        let iconGap: CGFloat = 4.0
        let pillWidth = ceil(innerPaddingLeft + iconSize.width + iconGap + glyphBounds.width + innerPaddingRight)
        let totalSize = NSSize(width: pillWidth, height: pillHeight)
        let cornerRadius = round(pillHeight * 0.35)
        let baseline = pillHeight * 0.5 + font.capHeight * 0.46

        let pillRect = NSRect(origin: .zero, size: totalSize)
        guard let light = renderTile(
            dark: false, folded: folded, label: label, accentBase: accentBase,
            badgeFont: badgeFont, glyphBounds: glyphBounds, baseIcon: baseIcon,
            iconSize: iconSize, totalSize: totalSize, pillRect: pillRect,
            innerPaddingLeft: innerPaddingLeft, iconGap: iconGap,
            cornerRadius: cornerRadius, scale: scale
        ), let dark = renderTile(
            dark: true, folded: folded, label: label, accentBase: accentBase,
            badgeFont: badgeFont, glyphBounds: glyphBounds, baseIcon: baseIcon,
            iconSize: iconSize, totalSize: totalSize, pillRect: pillRect,
            innerPaddingLeft: innerPaddingLeft, iconGap: iconGap,
            cornerRadius: cornerRadius, scale: scale
        ) else { return nil }

        let badge = Badge(light: light, dark: dark, size: totalSize, baseline: baseline)
        if cache.count >= 96 { cache.removeAll() }
        cache[key] = badge
        return badge
    }

    private func renderTile(
        dark: Bool,
        folded: Bool,
        label: String,
        accentBase: NSColor,
        badgeFont: NSFont,
        glyphBounds: CGRect,
        baseIcon: NSImage?,
        iconSize: NSSize,
        totalSize: NSSize,
        pillRect: NSRect,
        innerPaddingLeft: CGFloat,
        iconGap: CGFloat,
        cornerRadius: CGFloat,
        scale: CGFloat
    ) -> CGImage? {
        let pixelWidth = max(1, Int(ceil(totalSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(totalSize.height * scale)))
        guard let cg = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        cg.scaleBy(x: scale, y: scale)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let context = NSGraphicsContext(cgContext: cg, flipped: false)

        let draw: () -> Void = {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context

            let accent = accentBase.usingColorSpace(.sRGB) ?? accentBase
            let fillAlpha: CGFloat = folded ? (dark ? 0.19 : 0.11) : (dark ? 0.11 : 0.07)
            let borderAlpha: CGFloat = folded ? (dark ? 0.44 : 0.30) : (dark ? 0.26 : 0.19)
            let strokeRect = pillRect.insetBy(dx: 0.5, dy: 0.5)
            let path = CGPath(roundedRect: strokeRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            cg.setFillColor(accent.withAlphaComponent(fillAlpha).cgColor)
            cg.addPath(path)
            cg.fillPath()
            cg.setStrokeColor(accent.withAlphaComponent(borderAlpha).cgColor)
            cg.setLineWidth(0.8)
            cg.addPath(path)
            cg.strokePath()

            let iconX = pillRect.minX + innerPaddingLeft
            let iconY = pillRect.midY - iconSize.height * 0.5
            if let baseIcon {
                let tinted = Self.tintedSymbol(baseIcon, color: accent)
                tinted.draw(in: NSRect(x: iconX, y: iconY, width: iconSize.width, height: iconSize.height),
                            from: .zero, operation: .sourceOver, fraction: 1)
            }

            let attrString = NSAttributedString(string: label, attributes: [
                .font: badgeFont,
                .foregroundColor: accent
            ])
            let ctLine = CTLineCreateWithAttributedString(attrString)
            let textX = iconX + iconSize.width + iconGap - glyphBounds.minX
            let textY = pillRect.midY - glyphBounds.midY
            cg.textMatrix = .identity
            cg.textPosition = CGPoint(x: textX, y: textY)
            CTLineDraw(ctLine, cg)

            NSGraphicsContext.restoreGraphicsState()
        }

        if let appearance {
            appearance.performAsCurrentDrawingAppearance(draw)
        } else {
            draw()
        }
        return cg.makeImage()
    }
}

@MainActor
final class EnvironmentFoldLayers {
    private final class HostView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    private struct LayerEntry {
        let layer: CALayer
        var imageID: ObjectIdentifier?
        var dark: Bool?
    }

    struct VisibleBadge {
        let block: TeXEnvironmentBlock
        let rect: NSRect
        let folded: Bool
    }

    private final class TransitionView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    private let hostView = HostView()
    private var active: [Int: LayerEntry] = [:]
    private var pool: [LayerEntry] = []
    private var indicatorActive: [Int: LayerEntry] = [:]
    private var indicatorPool: [LayerEntry] = []
    private var indicatorCache: [IndicatorKey: CGImage] = [:]
    private(set) var visibleBadges: [VisibleBadge] = []
    private var transitionView: TransitionView?
    private var transitionToken: UInt64 = 0
    private var lastBadgeKeys: [Int: Bool] = [:]

    struct PendingTransition {
        let isFolding: Bool
        let openMaxY: CGFloat
        let closeRangeEnd: Int
        let deltaY: CGFloat
        let bodyImage: CGImage?
        let bodySize: NSSize
        let belowImage: CGImage?
        let belowSize: NSSize
        let viewportHeight: CGFloat
        let editorWidth: CGFloat
    }

    enum IndicatorStyle: Hashable {
        case unfoldedEnv
        case foldedEnv(TeXEnvironmentKind)
        case foldedSection
    }

    private struct IndicatorKey: Hashable {
        let style: IndicatorStyle
        let dark: Bool
        let scaleMilli: Int
    }

    init() {
        hostView.identifier = NSUserInterfaceItemIdentifier("EnvironmentFoldBadgeHost")
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layerContentsRedrawPolicy = .never
        hostView.isHidden = true
        hostView.setAccessibilityElement(false)
    }

    func clear() {
        cancelTransition()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (_, var entry) in active {
            entry.layer.isHidden = true
            entry.layer.contents = nil
            entry.imageID = nil
            pool.append(entry)
        }
        active.removeAll()
        for (_, var entry) in indicatorActive {
            entry.layer.isHidden = true
            entry.layer.contents = nil
            entry.imageID = nil
            indicatorPool.append(entry)
        }
        indicatorActive.removeAll()
        visibleBadges.removeAll()
        hostView.isHidden = true
        CATransaction.commit()
    }

    struct IndicatorItem {
        let key: Int
        let rect: NSRect
        let style: IndicatorStyle
    }

    func sync(
        in editor: NSTextView,
        blocks: [TeXEnvironmentBlock],
        indicators: [IndicatorItem],
        isFoldedAt: (Int) -> Bool,
        isBlockFolded: (TeXEnvironmentBlock) -> Bool
    ) {
        guard (!blocks.isEmpty || !indicators.isEmpty),
              let manager = editor.layoutManager,
              let container = editor.textContainer,
              let storage = editor.textStorage else {
            if !active.isEmpty || !indicatorActive.isEmpty || !hostView.isHidden || !visibleBadges.isEmpty { clear() }
            return
        }

        attachIfNeeded(in: editor)
        if hostView.frame != editor.bounds {
            hostView.frame = editor.bounds
        }

        let visible = editor.visibleRect
        let origin = editor.textContainerOrigin
        let band = visible.insetBy(dx: 0, dy: -120)
        let queryRect = NSRect(x: 0, y: max(0, band.minY - origin.y),
                               width: max(1, container.size.width), height: max(1, band.height + origin.y))
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: queryRect, in: container)

        let font = (editor.typingAttributes[.font] as? NSFont)
            ?? SourceTypography.font(named: SourceTypography.shared.fontName, size: CGFloat(SourceTypography.shared.size))
        let scale = editor.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let dark = editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let maxRight = editor.bounds.width - max(6, editor.textContainerInset.width)
        let rootLayer = hostView.layer

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        var nextActive: [Int: LayerEntry] = [:]
        var nextVisibleBadges: [VisibleBadge] = []
        var idle = active

        if glyphs.length > 0 {
            let minChar = manager.characterIndexForGlyph(at: glyphs.location)
            let maxChar = manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
            for block in blocks {
                if block.openRange.location > maxChar { break }
                if NSMaxRange(block.openLineRange) <= minChar { continue }
                guard block.openRange.location < storage.length, !isFoldedAt(block.openRange.location) else { continue }

                let folded = isBlockFolded(block)
                guard let badge = EnvironmentBadgeRenderer.shared.badge(for: block, folded: folded, font: font, scale: scale),
                      let placement = badgeRect(for: block, size: badge.size, baseline: badge.baseline,
                                                in: editor, manager: manager, container: container,
                                                maxRight: maxRight, allowClipped: folded),
                      placement.intersects(band) else { continue }

                let key = block.openLineRange.location
                var entry = idle.removeValue(forKey: key) ?? dequeueLayer(from: &pool, rootLayer: rootLayer, scale: scale)
                let image = dark ? badge.dark : badge.light
                let imageID = ObjectIdentifier(image)
                if entry.imageID != imageID || entry.dark != dark {
                    entry.layer.contents = image
                    entry.imageID = imageID
                    entry.dark = dark
                }
                if entry.layer.contentsScale != scale { entry.layer.contentsScale = scale }
                if entry.layer.frame != placement { entry.layer.frame = placement }
                if entry.layer.isHidden { entry.layer.isHidden = false }
                nextActive[key] = entry
                nextVisibleBadges.append(VisibleBadge(block: block, rect: placement, folded: folded))
            }
        }

        for (_, var unused) in idle {
            unused.layer.isHidden = true
            unused.layer.contents = nil
            unused.imageID = nil
            if pool.count < 64 {
                pool.append(unused)
            } else {
                unused.layer.removeFromSuperlayer()
            }
        }

        var nextIndicators: [Int: LayerEntry] = [:]
        var idleIndicators = indicatorActive
        for item in indicators where item.rect.intersects(band) {
            guard let image = indicatorImage(for: item.style, dark: dark, scale: scale) else { continue }
            var entry = idleIndicators.removeValue(forKey: item.key)
                ?? dequeueLayer(from: &indicatorPool, rootLayer: rootLayer, scale: scale)
            let imageID = ObjectIdentifier(image)
            if entry.imageID != imageID || entry.dark != dark {
                entry.layer.contents = image
                entry.imageID = imageID
                entry.dark = dark
            }
            if entry.layer.contentsScale != scale { entry.layer.contentsScale = scale }
            if entry.layer.frame != item.rect { entry.layer.frame = item.rect }
            if entry.layer.isHidden { entry.layer.isHidden = false }
            nextIndicators[item.key] = entry
        }

        for (_, var unused) in idleIndicators {
            unused.layer.isHidden = true
            unused.layer.contents = nil
            unused.imageID = nil
            if indicatorPool.count < 64 {
                indicatorPool.append(unused)
            } else {
                unused.layer.removeFromSuperlayer()
            }
        }

        active = nextActive
        indicatorActive = nextIndicators
        visibleBadges = nextVisibleBadges
        hostView.isHidden = active.isEmpty && indicatorActive.isEmpty

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || ((editor as? ManuscriptTextView)?.reduceMotion == true)
        if !reduceMotion {
            for badge in nextVisibleBadges {
                if let wasFolded = lastBadgeKeys[badge.block.openLineRange.location],
                   wasFolded != badge.folded,
                   let layer = nextActive[badge.block.openLineRange.location]?.layer {
                    layer.animateEditorOpacity(from: 0.45, spring: .smooth)
                }
            }
        }
        lastBadgeKeys = Dictionary(uniqueKeysWithValues: nextVisibleBadges.map { ($0.block.openLineRange.location, $0.folded) })
        CATransaction.commit()
    }

    func cancelTransition() {
        transitionToken &+= 1
        transitionView?.layer?.removeAllAnimations()
        transitionView?.removeFromSuperview()
        transitionView = nil
    }

    func prepareTransition(for foldRange: NSRange, isFolding: Bool, in editor: NSTextView) -> PendingTransition? {
        cancelTransition()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              (editor as? ManuscriptTextView)?.reduceMotion != true,
              let manager = editor.layoutManager,
              let storage = editor.textStorage,
              foldRange.location > 0,
              foldRange.location <= storage.length else { return nil }

        let openGlyph = manager.glyphIndexForCharacter(at: foldRange.location - 1)
        guard manager.isValidGlyphIndex(openGlyph) else { return nil }
        let openLine = manager.lineFragmentRect(forGlyphAt: openGlyph, effectiveRange: nil)
        let openMaxY = editor.textContainerOrigin.y + openLine.maxY
        let visible = editor.visibleRect
        let width = editor.bounds.width
        guard width > 4, openMaxY < visible.maxY - 2, openMaxY >= visible.minY - 40 else { return nil }

        if isFolding {
            let closeIndex = min(storage.length - 1, max(foldRange.location, NSMaxRange(foldRange) - 1))
            let closeGlyph = manager.glyphIndexForCharacter(at: closeIndex)
            let closeMaxY: CGFloat
            if manager.isValidGlyphIndex(closeGlyph) {
                let closeLine = manager.lineFragmentRect(forGlyphAt: closeGlyph, effectiveRange: nil)
                closeMaxY = editor.textContainerOrigin.y + closeLine.maxY
            } else {
                closeMaxY = openMaxY
            }
            let bodyHeight = max(0, closeMaxY - openMaxY)
            guard bodyHeight > 1 else { return nil }

            let visibleBodyHeight = min(bodyHeight, visible.maxY - openMaxY)
            let bodyRect = NSRect(x: 0, y: openMaxY, width: width, height: visibleBodyHeight)
            let bodyImage = visibleBodyHeight > 1 ? captureStrip(in: editor, rect: bodyRect) : nil

            var belowImage: CGImage?
            var belowSize = NSSize.zero
            if closeMaxY < visible.maxY - 1 {
                // Capture extra height below the viewport so sliding upward never exposes an uncovered bottom strip.
                let captureMaxY = min(editor.bounds.maxY, visible.maxY + bodyHeight)
                let belowHeight = max(0, captureMaxY - closeMaxY)
                if belowHeight > 1 {
                    let belowRect = NSRect(x: 0, y: closeMaxY, width: width, height: belowHeight)
                    belowImage = captureStrip(in: editor, rect: belowRect)
                    belowSize = belowRect.size
                }
            }
            return PendingTransition(
                isFolding: true,
                openMaxY: openMaxY,
                closeRangeEnd: NSMaxRange(foldRange),
                deltaY: bodyHeight,
                bodyImage: bodyImage,
                bodySize: bodyRect.size,
                belowImage: belowImage,
                belowSize: belowSize,
                viewportHeight: visible.maxY - openMaxY,
                editorWidth: width
            )
        } else {
            let belowHeight = visible.maxY - openMaxY
            guard belowHeight > 1 else { return nil }
            let belowRect = NSRect(x: 0, y: openMaxY, width: width, height: belowHeight)
            let belowImage = captureStrip(in: editor, rect: belowRect)
            return PendingTransition(
                isFolding: false,
                openMaxY: openMaxY,
                closeRangeEnd: NSMaxRange(foldRange),
                deltaY: 0,
                bodyImage: nil,
                bodySize: .zero,
                belowImage: belowImage,
                belowSize: belowRect.size,
                viewportHeight: belowHeight,
                editorWidth: width
            )
        }
    }

    func playTransition(_ pending: PendingTransition?, in editor: NSTextView) {
        cancelTransition()
        guard let pending else { return }

        let visible = editor.visibleRect
        let clipHeight = max(1, visible.maxY - pending.openMaxY)
        let overlay = TransitionView(frame: NSRect(x: 0, y: pending.openMaxY, width: pending.editorWidth, height: clipHeight))
        overlay.identifier = NSUserInterfaceItemIdentifier("EnvironmentFoldTransition")
        overlay.wantsLayer = true
        overlay.layer?.masksToBounds = true
        // Attach the overlay into the window layer tree before adding CoreAnimation springs.
        editor.addSubview(overlay, positioned: .above, relativeTo: nil)

        func makeSpring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
            let animation = EditorMotion.springAnimation(.smooth, keyPath: keyPath, from: from, to: to)
            animation.duration = animation.settlingDuration
            return animation
        }

        var bgColor = PaperPalette.source.cgColor
        editor.effectiveAppearance.performAsCurrentDrawingAppearance {
            bgColor = PaperPalette.source.cgColor
        }
        let scale = editor.window?.backingScaleFactor ?? 2
        let token = transitionToken
        var addedSublayers = false
        defer { if !addedSublayers { overlay.removeFromSuperview() } }

        CATransaction.begin()
        defer { CATransaction.commit() }
        CATransaction.setDisableActions(true)

        if pending.isFolding {
            if let bodyImage = pending.bodyImage {
                let bodyLayer = CALayer()
                bodyLayer.anchorPoint = .zero
                bodyLayer.position = .zero
                bodyLayer.bounds = CGRect(origin: .zero, size: pending.bodySize)
                bodyLayer.contents = bodyImage
                bodyLayer.contentsScale = scale
                bodyLayer.backgroundColor = bgColor
                bodyLayer.isOpaque = true
                bodyLayer.opacity = 0
                overlay.layer?.addSublayer(bodyLayer)
                addedSublayers = true

                let bodyFade = makeSpring("opacity", from: Float(1), to: Float(0))
                if pending.belowImage != nil {
                    let targetY = -min(12, pending.bodySize.height * 0.18)
                    bodyLayer.position.y = targetY
                    let bodySlide = makeSpring("position.y", from: CGFloat(0), to: targetY)
                    bodyLayer.add(bodySlide, forKey: "foldBodySlide")
                }
                bodyLayer.add(bodyFade, forKey: "foldBodyFade")
            }
            if let belowImage = pending.belowImage, pending.belowSize.height > 1 {
                let backing = CALayer()
                backing.anchorPoint = .zero
                backing.position = CGPoint(x: 0, y: 0)
                backing.bounds = CGRect(x: 0, y: 0, width: pending.editorWidth, height: clipHeight)
                backing.backgroundColor = bgColor
                backing.isOpaque = true
                backing.zPosition = 1
                overlay.layer?.addSublayer(backing)

                let belowLayer = CALayer()
                belowLayer.anchorPoint = .zero
                belowLayer.position = CGPoint(x: 0, y: 0)
                belowLayer.bounds = CGRect(origin: .zero, size: pending.belowSize)
                belowLayer.contents = belowImage
                belowLayer.contentsScale = scale
                belowLayer.backgroundColor = bgColor
                belowLayer.isOpaque = true
                belowLayer.zPosition = 2
                overlay.layer?.addSublayer(belowLayer)
                addedSublayers = true

                let backingSlide = makeSpring("position.y", from: pending.deltaY, to: CGFloat(0))
                let belowSlide = makeSpring("position.y", from: pending.deltaY, to: CGFloat(0))
                backing.add(backingSlide, forKey: "foldBackingSlide")
                belowLayer.add(belowSlide, forKey: "foldBelowSlide")
            }
        } else {
            guard let manager = editor.layoutManager,
                  let storage = editor.textStorage,
                  pending.closeRangeEnd > 0,
                  let belowImage = pending.belowImage,
                  pending.belowSize.height > 1 else { return }

            let closeIndex = min(storage.length - 1, pending.closeRangeEnd - 1)
            let closeGlyph = manager.glyphIndexForCharacter(at: closeIndex)
            let closeMaxY: CGFloat
            if manager.isValidGlyphIndex(closeGlyph) {
                let closeLine = manager.lineFragmentRect(forGlyphAt: closeGlyph, effectiveRange: nil)
                closeMaxY = editor.textContainerOrigin.y + closeLine.maxY
            } else {
                closeMaxY = pending.openMaxY
            }
            let deltaY = max(0, closeMaxY - pending.openMaxY)
            guard deltaY > 1 else { return }

            let belowLayer = CALayer()
            belowLayer.anchorPoint = .zero
            belowLayer.position = CGPoint(x: 0, y: deltaY)
            belowLayer.bounds = CGRect(origin: .zero, size: pending.belowSize)
            belowLayer.contents = belowImage
            belowLayer.contentsScale = scale
            belowLayer.backgroundColor = bgColor
            belowLayer.isOpaque = true
            overlay.layer?.addSublayer(belowLayer)
            addedSublayers = true

            let unfoldSlide = makeSpring("position.y", from: CGFloat(0), to: deltaY)
            belowLayer.add(unfoldSlide, forKey: "unfoldBelowSlide")
        }

        if addedSublayers {
            transitionView = overlay
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    guard let self, self.transitionToken == token else { return }
                    self.cancelTransition()
                }
            }
        }
    }

    private func captureStrip(in editor: NSTextView, rect: NSRect) -> CGImage? {
        guard rect.width > 1, rect.height > 1, let editor = editor as? ManuscriptTextView else { return nil }
        return editor.folding.captureFoldStrip(in: editor, rect: rect)
    }

    private func indicatorImage(for style: IndicatorStyle, dark: Bool, scale: CGFloat) -> CGImage? {
        let key = IndicatorKey(style: style, dark: dark, scaleMilli: Int((scale * 1000).rounded()))
        if let cached = indicatorCache[key] { return cached }

        let size: CGFloat = 12
        let pixelSize = max(1, Int(ceil(size * scale)))
        guard let cg = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        cg.scaleBy(x: scale, y: scale)

        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let context = NSGraphicsContext(cgContext: cg, flipped: false)
        let draw: () -> Void = {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let center = size * 0.5
            switch style {
            case .unfoldedEnv:
                let color = (PaperPalette.comment.usingColorSpace(.sRGB) ?? PaperPalette.comment).withAlphaComponent(0.78)
                let halfW: CGFloat = 3.5
                let halfH: CGFloat = 1.9
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(1.4)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                // CGContext is bottom-up, so a downward chevron peaks at the bottom.
                cg.move(to: CGPoint(x: center - halfW, y: center + halfH))
                cg.addLine(to: CGPoint(x: center, y: center - halfH))
                cg.addLine(to: CGPoint(x: center + halfW, y: center + halfH))
                cg.strokePath()
            case .foldedEnv(let kind):
                let baseColor = kind == .other
                    ? PaperPalette.ink.withAlphaComponent(0.85)
                    : EnvironmentBadgeRenderer.accentColor(for: kind)
                let color = baseColor.usingColorSpace(.sRGB) ?? baseColor
                let halfW: CGFloat = 1.9
                let halfH: CGFloat = 3.5
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(1.6)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.move(to: CGPoint(x: center - halfW, y: center - halfH))
                cg.addLine(to: CGPoint(x: center + halfW, y: center))
                cg.addLine(to: CGPoint(x: center - halfW, y: center + halfH))
                cg.strokePath()
            case .foldedSection:
                let color = (PaperPalette.ink.usingColorSpace(.sRGB) ?? PaperPalette.ink).withAlphaComponent(0.65)
                let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
                if let base = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "已折叠")?
                    .withSymbolConfiguration(config) {
                    let tinted = EnvironmentBadgeRenderer.tintedSymbol(base, color: color)
                    let iconSize = tinted.size
                    let rect = NSRect(x: (size - iconSize.width) * 0.5, y: (size - iconSize.height) * 0.5,
                                      width: iconSize.width, height: iconSize.height)
                    tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        if let appearance {
            appearance.performAsCurrentDrawingAppearance(draw)
        } else {
            draw()
        }
        guard let image = cg.makeImage() else { return nil }
        indicatorCache[key] = image
        return image
    }

    private func badgeRect(
        for block: TeXEnvironmentBlock,
        size: NSSize,
        baseline: CGFloat,
        in editor: NSTextView,
        manager: NSLayoutManager,
        container: NSTextContainer,
        maxRight: CGFloat,
        allowClipped: Bool
    ) -> NSRect? {
        let start = block.openLineRange.location
        let end = max(start + 1, block.openLineContentEnd)
        let charRange = NSRange(location: start, length: end - start)
        let glyphRange = manager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }
        let lastGlyph = NSMaxRange(glyphRange) - 1
        guard manager.isValidGlyphIndex(lastGlyph) else { return nil }

        let lastBounds = manager.boundingRect(forGlyphRange: NSRange(location: lastGlyph, length: 1), in: container)
        let glyphLoc = manager.location(forGlyphAt: lastGlyph)
        let frag = manager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
        let origin = editor.textContainerOrigin
        let x = origin.x + lastBounds.maxX + 10
        if x + size.width > maxRight {
            guard allowClipped, maxRight - size.width > origin.x else { return nil }
            let clampedX = max(origin.x, maxRight - size.width)
            let y = origin.y + frag.minY + glyphLoc.y - baseline
            return NSRect(x: clampedX, y: y, width: size.width, height: size.height)
        }
        let y = origin.y + frag.minY + glyphLoc.y - baseline
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func attachIfNeeded(in editor: NSTextView) {
        if hostView.superview !== editor {
            hostView.frame = editor.bounds
            if let caretHost = editor.subviews.first(where: { $0.identifier?.rawValue == "SmoothCaretHost" }) {
                editor.addSubview(hostView, positioned: .below, relativeTo: caretHost)
            } else {
                editor.addSubview(hostView)
            }
        }
    }

    private func dequeueLayer(from pool: inout [LayerEntry], rootLayer: CALayer?, scale: CGFloat) -> LayerEntry {
        if let reused = pool.popLast() {
            reused.layer.contentsScale = scale
            return reused
        }
        let layer = CALayer()
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.isOpaque = false
        layer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "contents": NSNull(),
            "hidden": NSNull(),
            "opacity": NSNull()
        ]
        rootLayer?.addSublayer(layer)
        return LayerEntry(layer: layer, imageID: nil, dark: nil)
    }
}
