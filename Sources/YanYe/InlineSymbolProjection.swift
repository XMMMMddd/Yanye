import AppKit
import CoreText

struct InlineProseSymbolItem: Equatable {
    let range: NSRange
    let body: NSRange
    let symbol: String
}

enum ProseSymbolScanner {
    private static let beginDocument = try! NSRegularExpression(pattern: #"\\begin\s*\{document\}"#)
    private static let envTag = try! NSRegularExpression(pattern: #"\\(?:begin|end)\s*\{[^{}\r\n]+\}"#)
    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"\\\\|\\([%&$#_{}])|\\(ldots|dots|textellipsis|textendash|textemdash|textdegree|copyright|textregistered|texttrademark|pounds|dag|ddag|S|P|checkmark)(?![A-Za-z@])(?:\{\}|\\(?=[ \t]))?|(?<!-)---(?!-)|(?<!-)--(?!-)|``|''"#
    )

    private static let commandMap: [String: String] = [
        "ldots": "…",
        "dots": "…",
        "textellipsis": "…",
        "textendash": "–",
        "textemdash": "—",
        "textdegree": "°",
        "copyright": "©",
        "textregistered": "®",
        "texttrademark": "™",
        "pounds": "£",
        "dag": "†",
        "ddag": "‡",
        "S": "§",
        "P": "¶",
        "checkmark": "✓",
    ]

    static func items(in map: TeXMathMap) -> [InlineProseSymbolItem] {
        let code = map.code
        let length = code.length
        guard length > 0 else { return [] }
        let text = code as String
        let startOffset = beginDocument.firstMatch(in: text, range: NSRange(location: 0, length: length))
            .map { NSMaxRange($0.range) } ?? 0
        guard startOffset < length else { return [] }

        var exclusions = PreviewMacroInline.excludedProseRanges(in: map)
        for match in envTag.matches(in: text, range: NSRange(location: startOffset, length: length - startOffset)) {
            exclusions.append(match.range)
        }
        exclusions.sort { $0.location < $1.location }
        var merged: [NSRange] = []
        for range in exclusions {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }

        var exclusionIndex = 0
        var items: [InlineProseSymbolItem] = []
        let scanRange = NSRange(location: startOffset, length: length - startOffset)
        tokenRegex.enumerateMatches(in: text, range: scanRange) { match, _, _ in
            guard let match else { return }
            let range = match.range
            guard range.length >= 2 else { return }
            let start = range.location
            while exclusionIndex < merged.count && NSMaxRange(merged[exclusionIndex]) <= start {
                exclusionIndex += 1
            }
            if exclusionIndex < merged.count && NSLocationInRange(start, merged[exclusionIndex]) {
                return
            }
            guard !map.isIgnored(at: start) else { return }

            let replacement: String
            if match.range(at: 1).location != NSNotFound {
                replacement = code.substring(with: match.range(at: 1))
            } else if match.range(at: 2).location != NSNotFound {
                let name = code.substring(with: match.range(at: 2))
                guard let mapped = commandMap[name] else { return }
                replacement = mapped
            } else {
                let raw = code.substring(with: range)
                switch raw {
                case "\\\\": return
                case "---": replacement = "—"
                case "--": replacement = "–"
                case "``": replacement = "“"
                case "''": replacement = "”"
                default: return
                }
            }

            let body = NSRange(location: range.location + 1, length: max(0, range.length - 2))
            items.append(InlineProseSymbolItem(range: range, body: body, symbol: replacement))
        }
        return items
    }
}

@MainActor
private final class ProseSymbolMaskRenderer {
    private struct Key: Hashable {
        let symbol: String
        let fontName: String
        let fontPoints: Int
        let scaleMilli: Int
    }

    struct GlyphTile {
        let mask: CGImage
        let size: NSSize
        let baseline: CGFloat
    }

    static let shared = ProseSymbolMaskRenderer()
    private var cache: [Key: GlyphTile] = [:]

    func tile(for symbol: String, font: NSFont, scale: CGFloat) -> GlyphTile? {
        let key = Key(
            symbol: symbol,
            fontName: font.fontName,
            fontPoints: Int((font.pointSize * 10).rounded()),
            scaleMilli: Int((scale * 1000).rounded())
        )
        if let cached = cache[key] { return cached }

        let attr = NSAttributedString(string: symbol, attributes: [
            .font: font,
            .foregroundColor: NSColor.white
        ])
        let ctLine = CTLineCreateWithAttributedString(attr)
        let advance = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        let bounds = CTLineGetBoundsWithOptions(ctLine, .useGlyphPathBounds)

        let leftOverhang = max(0, ceil(-bounds.minX))
        let rawWidth = max(1, max(advance, ceil(bounds.maxX) + leftOverhang))
        let pixelWidth = max(1, Int(ceil(rawWidth * scale)))
        let width = CGFloat(pixelWidth) / scale

        let ascent = ceil(max(1, bounds.maxY + 1))
        let descent = ceil(max(1, -bounds.minY + 1))
        let height = ascent + descent
        let pixelHeight = max(1, Int(ceil(height * scale)))

        guard let cg = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        cg.setFillColor(gray: 0, alpha: 1)
        cg.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        cg.scaleBy(x: scale, y: scale)
        cg.textMatrix = .identity
        cg.textPosition = CGPoint(x: leftOverhang, y: descent)
        CTLineDraw(ctLine, cg)

        guard let mask = cg.makeImage() else { return nil }
        let tile = GlyphTile(mask: mask, size: NSSize(width: width, height: height), baseline: ascent)
        if cache.count >= 256 { cache.removeAll() }
        cache[key] = tile
        return tile
    }
}

@MainActor
final class InlineSymbolProjection {
    private weak var editor: ManuscriptTextView?
    private var cachedScan: (code: NSString, items: [InlineProseSymbolItem])?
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

    private func symbolItems(in map: TeXMathMap) -> [InlineProseSymbolItem] {
        if let cachedScan, cachedScan.code === map.code {
            return cachedScan.items
        }
        let items = ProseSymbolScanner.items(in: map)
        cachedScan = (map.code, items)
        return items
    }

    private func itemIndex(atOrAfter offset: Int, in items: [InlineProseSymbolItem]) -> Int {
        var lower = 0
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(items[middle].range) < offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private func editingSymbolRanges(for selections: [NSRange], in items: [InlineProseSymbolItem]) -> [NSRange] {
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
            if !editor.folding.inlineSymbols.isEmpty {
                editor.folding.setInlineSymbols([], in: editor)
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
        let items = symbolItems(in: map)
        let editingRanges = editingSymbolRanges(for: selections, in: items)
        let foldedCount = editor.folding.inlineSymbols.count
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
                  let tile = ProseSymbolMaskRenderer.shared.tile(for: item.symbol, font: activeFont, scale: scale) else {
                continue
            }
            projected.append(SourceFolding.InlineLayout(
                kind: .symbol,
                range: range,
                body: item.body,
                image: tile.mask,
                size: tile.size,
                baseline: tile.baseline
            ))
        }

        editor.folding.setInlineSymbols(projected, in: editor)
        lastProjection = (
            map.code, enabled, editingRanges,
            fontName, fontSize, scale, editor.folding.inlineSymbols.count, foldRevision
        )
    }
}
