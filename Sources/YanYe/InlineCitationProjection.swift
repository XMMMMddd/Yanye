import AppKit
import CoreText

struct InlineCitationItem: Equatable {
    enum Kind: Equatable {
        case citation
        case reference
    }

    let kind: Kind
    let range: NSRange
    let body: NSRange
    let keys: [String]
}

enum InlineCitationScanner {
    private static let citationRegex = try! NSRegularExpression(
        pattern: #"\\\\|\\(cite(?:s|p|t|alp|alt|author|title|yearpar|year|num|online)?|(?:paren|text|super|auto|foot|full|smart)cites?)\*?(?:\s*\[[^\]\r\n]*\]){0,2}\s*\{([^{}\r\n]*)\}"#
    )
    private static let referenceRegex = try! NSRegularExpression(
        pattern: #"\\\\|\\((?:eq|page|auto|name|sub|labelc|cpage|Cpage|[cCvVfFt])?ref)\*?(?:\s*\[[^\]\r\n]*\]){0,2}\s*\{([^{}\r\n]*)\}"#
    )

    static func items(in map: TeXMathMap) -> [InlineCitationItem] {
        let code = map.code
        let length = code.length
        guard length > 0 else { return [] }
        var result: [InlineCitationItem] = []

        func scan(_ regex: NSRegularExpression, kind: InlineCitationItem.Kind) {
            regex.enumerateMatches(in: code as String, range: NSRange(location: 0, length: length)) { match, _, _ in
                guard let match, match.range(at: 1).location != NSNotFound else { return }
                let fullRange = match.range
                let bodyRange = match.range(at: 2)
                guard bodyRange.location != NSNotFound,
                      fullRange.location < bodyRange.location,
                      NSMaxRange(bodyRange) < NSMaxRange(fullRange),
                      !map.isIgnored(at: fullRange.location),
                      map.region(at: fullRange.location) == nil else { return }
                let rawBody = code.substring(with: bodyRange)
                let keys = rawBody
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !keys.isEmpty else { return }
                result.append(InlineCitationItem(kind: kind, range: fullRange, body: bodyRange, keys: keys))
            }
        }

        scan(citationRegex, kind: .citation)
        scan(referenceRegex, kind: .reference)
        result.sort { $0.range.location < $1.range.location }
        var filtered: [InlineCitationItem] = []
        filtered.reserveCapacity(result.count)
        var lastEnd = 0
        for item in result where item.range.location >= lastEnd {
            filtered.append(item)
            lastEnd = NSMaxRange(item.range)
        }
        return filtered
    }
}

@MainActor
private final class CitationBadgeRenderer {
    private struct Key: Hashable {
        let kind: InlineCitationItem.Kind
        let label: String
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

    static let shared = CitationBadgeRenderer()
    private var cache: [Key: Badge] = [:]

    func badge(for kind: InlineCitationItem.Kind, keyCount count: Int, font: NSFont, scale: CGFloat) -> Badge? {
        let label: String
        let symbolName: String
        let accessibilityLabel: String
        let accentBase: NSColor
        switch kind {
        case .citation:
            label = count > 1 ? "引用 · \(count)" : "引用"
            symbolName = "book.closed"
            accessibilityLabel = "引用"
            accentBase = PaperPalette.command
        case .reference:
            label = count > 1 ? "交叉引用 · \(count)" : "交叉引用"
            symbolName = "link"
            accessibilityLabel = "交叉引用"
            accentBase = PaperPalette.mathNumber
        }
        let points = font.pointSize
        let key = Key(
            kind: kind,
            label: label,
            fontPoints: Int((points * 10).rounded()),
            scaleMilli: Int((scale * 1000).rounded()),
            capHeightMilli: Int((font.capHeight * 1000).rounded())
        )
        if let cached = cache[key] { return cached }

        let pillHeight = round(max(16, font.capHeight + 5.5))
        let badgeFontSize = max(9.5, round(points * 0.68 * 2) / 2)
        let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: badgeFontSize, weight: .medium)
        let iconPointSize = max(9, round(points * 0.60 * 2) / 2)
        let iconConfig = NSImage.SymbolConfiguration(pointSize: iconPointSize, weight: .medium)
        let baseIcon = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(iconConfig)

        let measureAttr = NSAttributedString(string: label, attributes: [.font: badgeFont])
        let ctMeasureLine = CTLineCreateWithAttributedString(measureAttr)
        let glyphBounds = CTLineGetBoundsWithOptions(ctMeasureLine, .useGlyphPathBounds)
        let iconSize = baseIcon?.size ?? NSSize(width: iconPointSize, height: iconPointSize)

        let outerMarginX: CGFloat = 2.0
        let innerPaddingLeft: CGFloat = 6.0
        let innerPaddingRight: CGFloat = 6.5
        let iconGap: CGFloat = 4.0
        let pillWidth = ceil(innerPaddingLeft + iconSize.width + iconGap + glyphBounds.width + innerPaddingRight)
        let totalSize = NSSize(width: pillWidth + outerMarginX * 2, height: pillHeight)
        let cornerRadius = round(pillHeight * 0.35)
        let baseline = pillHeight * 0.5 + font.capHeight * 0.44

        guard let light = renderTile(
            dark: false, label: label, accentBase: accentBase, badgeFont: badgeFont, glyphBounds: glyphBounds,
            baseIcon: baseIcon, iconSize: iconSize, totalSize: totalSize,
            pillRect: NSRect(x: outerMarginX, y: 0, width: pillWidth, height: pillHeight),
            innerPaddingLeft: innerPaddingLeft, iconGap: iconGap, cornerRadius: cornerRadius, scale: scale
        ), let dark = renderTile(
            dark: true, label: label, accentBase: accentBase, badgeFont: badgeFont, glyphBounds: glyphBounds,
            baseIcon: baseIcon, iconSize: iconSize, totalSize: totalSize,
            pillRect: NSRect(x: outerMarginX, y: 0, width: pillWidth, height: pillHeight),
            innerPaddingLeft: innerPaddingLeft, iconGap: iconGap, cornerRadius: cornerRadius, scale: scale
        ) else { return nil }

        let badge = Badge(light: light, dark: dark, size: totalSize, baseline: baseline)
        if cache.count >= 64 { cache.removeAll() }
        cache[key] = badge
        return badge
    }

    private func renderTile(
        dark: Bool,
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
            let fillColor = accent.withAlphaComponent(dark ? 0.16 : 0.09)
            let borderColor = accent.withAlphaComponent(dark ? 0.36 : 0.25)

            let strokeRect = pillRect.insetBy(dx: 0.5, dy: 0.5)
            let path = CGPath(roundedRect: strokeRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            cg.setFillColor(fillColor.cgColor)
            cg.addPath(path)
            cg.fillPath()
            cg.setStrokeColor(borderColor.cgColor)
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

    private static func tintedSymbol(_ image: NSImage, color: NSColor) -> NSImage {
        let copy = NSImage(size: image.size)
        copy.lockFocus()
        color.set()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        rect.fill(using: .sourceAtop)
        copy.unlockFocus()
        copy.isTemplate = false
        return copy
    }
}

@MainActor
final class InlineCitationProjection {
    private weak var editor: ManuscriptTextView?
    private var cachedScan: (code: NSString, items: [InlineCitationItem])?
    private var lastProjection: (
        code: NSString,
        enabled: Bool,
        editingRanges: [NSRange],
        fontName: String,
        fontSize: CGFloat,
        scale: CGFloat,
        foldedCount: Int,
        foldRevision: Int
    )?
    private var updating = false

    init(editor: ManuscriptTextView) {
        self.editor = editor
    }

    private func citationItems(in map: TeXMathMap) -> [InlineCitationItem] {
        if let cachedScan, cachedScan.code === map.code {
            return cachedScan.items
        }
        let items = InlineCitationScanner.items(in: map)
        cachedScan = (map.code, items)
        return items
    }

    private func itemIndex(atOrAfter offset: Int, in items: [InlineCitationItem]) -> Int {
        var lower = 0
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(items[middle].range) < offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private func editingCitationRanges(for selections: [NSRange], in items: [InlineCitationItem]) -> [NSRange] {
        guard !items.isEmpty, !selections.isEmpty else { return [] }
        var ranges: [NSRange] = []
        for selection in selections {
            let start = itemIndex(atOrAfter: selection.location, in: items)
            var index = start
            while index < items.count {
                let range = items[index].range
                if selection.length > 0 {
                    if range.location >= NSMaxRange(selection) { break }
                    if NSIntersectionRange(selection, range).length > 0 {
                        ranges.append(range)
                    }
                } else {
                    if range.location > selection.location { break }
                    if selection.location <= NSMaxRange(range) {
                        ranges.append(range)
                    }
                }
                index += 1
            }
        }
        return ranges
    }

    func update(_ map: TeXMathMap, enabled: Bool) {
        guard let editor, !updating else { return }
        updating = true
        defer { updating = false }

        guard enabled else {
            if !editor.folding.inlineBadges.isEmpty {
                editor.folding.setInlineBadges([], in: editor)
            }
            lastProjection = nil
            return
        }

        let selections = editor.selectedRanges.map(\.rangeValue)
        let activeFont = (editor.typingAttributes[.font] as? NSFont)
            ?? SourceTypography.font(named: SourceTypography.shared.fontName, size: CGFloat(SourceTypography.shared.size))
        let fontName = activeFont.fontName
        let fontSize = activeFont.pointSize
        let scale = editor.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let items = citationItems(in: map)
        let editingRanges = editingCitationRanges(for: selections, in: items)
        let foldedCount = editor.folding.inlineBadges.count
        let foldRevision = editor.folding.foldRevision

        let projectionUnchanged = lastProjection.map {
            $0.code === map.code && $0.enabled == enabled && $0.editingRanges == editingRanges &&
            $0.fontName == fontName && $0.fontSize == fontSize &&
            $0.scale == scale && $0.foldedCount == foldedCount && $0.foldRevision == foldRevision
        } == true
        if projectionUnchanged { return }

        let length = editor.textStorage?.length ?? 0
        let editingSet = Set(editingRanges)

        var projected: [SourceFolding.InlineLayout] = []
        projected.reserveCapacity(items.count)
        for item in items {
            let range = item.range
            guard NSMaxRange(range) <= length,
                  !editor.folding.isFolded(at: range.location),
                  !editingSet.contains(range),
                  let badge = CitationBadgeRenderer.shared.badge(for: item.kind, keyCount: item.keys.count,
                                                                 font: activeFont, scale: scale) else {
                continue
            }
            projected.append(SourceFolding.InlineLayout(
                kind: item.kind == .citation ? .citation : .reference,
                range: range,
                body: item.body,
                lightImage: badge.light,
                darkImage: badge.dark,
                size: badge.size,
                baseline: badge.baseline
            ))
        }

        editor.folding.setInlineBadges(projected, in: editor)
        lastProjection = (
            map.code, enabled, editingRanges,
            fontName, fontSize, scale, editor.folding.inlineBadges.count, foldRevision
        )
    }
}
