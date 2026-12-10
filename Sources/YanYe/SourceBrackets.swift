import AppKit

struct SourceBracketIndex {
    struct Bracket {
        let range: NSRange
        let depth: Int
        let opens: Bool
        fileprivate var partner: Int?
    }

    private enum Kind: Equatable {
        case brace, square, round, literalBrace, angle, floor, ceiling, bar, doubleBar, sized, math

        var isScope: Bool { self == .brace || self == .sized || self == .math }
    }

    // Consume escaped control symbols before they can be mistaken for ordinary brackets.
    private static let tokens = try! NSRegularExpression(
        pattern: #"\\(?:(left|right|middle|(?:bigg?|Bigg?)[lr]?)(?![A-Za-z@])\s*(\\(?:[A-Za-z@]+|[^\r\n])|[()\[\]|.<>/])|[^\r\n])|[{}()\[\]]"#
    )

    private let brackets: [Bracket]

    init(_ context: TeXMathMap) {
        let code = context.code
        let text = code as String
        var brackets: [Bracket] = []
        var openings: [(kind: Kind, bracket: Int)] = []
        var scopes: [Int] = []

        func trimOpenings(to count: Int) {
            while let scope = scopes.last, scope >= count { scopes.removeLast() }
            openings.removeLast(openings.count - count)
        }

        func record(_ range: NSRange, kind: Kind, opens: Bool, floor: Int) {
            let index = brackets.count
            if opens {
                brackets.append(Bracket(range: range, depth: openings.count, opens: true))
                if kind.isScope { scopes.append(openings.count) }
                openings.append((kind, index))
                return
            }
            // A structural closer can end a group containing unmatched punctuation, e.g. \text{(}.
            if kind.isScope, let scope = scopes.last, scope >= floor, openings[scope].kind == kind {
                trimOpenings(to: scope + 1)
            }
            if openings.count > floor, let opening = openings.last, opening.kind == kind {
                trimOpenings(to: openings.count - 1)
                brackets[opening.bracket].partner = index
                brackets.append(Bracket(range: range, depth: brackets[opening.bracket].depth,
                                        opens: false, partner: opening.bracket))
            } else {
                brackets.append(Bracket(range: range, depth: openings.count, opens: false))
            }
        }

        func scan(_ range: NSRange, floor: Int, inMath: Bool = false) {
            guard range.length > 0 else { return }
            Self.tokens.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match else { return }
                var bracket = match.range
                if match.range(at: 1).location != NSNotFound {
                    let command = code.substring(with: match.range(at: 1))
                    bracket = match.range(at: 2)
                    if command == "left" || command == "right" {
                        record(bracket, kind: .sized, opens: command == "left", floor: floor)
                        return
                    }
                    if command == "middle" { return }
                    if command.hasSuffix("l") || command.hasSuffix("r") {
                        let kind: Kind?
                        switch code.substring(with: bracket) {
                        case "(", ")": kind = .round
                        case "[", "]": kind = .square
                        case #"\{"#, #"\}"#, #"\lbrace"#, #"\rbrace"#: kind = .literalBrace
                        case "<", ">", #"\langle"#, #"\rangle"#: kind = .angle
                        case #"\lfloor"#, #"\rfloor"#: kind = .floor
                        case #"\lceil"#, #"\rceil"#: kind = .ceiling
                        case "|", #"\vert"#, #"\lvert"#, #"\rvert"#: kind = .bar
                        case #"\|"#, #"\Vert"#, #"\lVert"#, #"\rVert"#: kind = .doubleBar
                        default: kind = nil
                        }
                        if let kind { record(bracket, kind: kind, opens: command.hasSuffix("l"), floor: floor) }
                        return
                    }
                }
                if inMath, bracket.length == 2, code.character(at: bracket.location) == 0x5C {
                    let symbol = code.character(at: bracket.location + 1)
                    if symbol == 0x7B || symbol == 0x7D {
                        record(bracket, kind: .literalBrace, opens: symbol == 0x7B, floor: floor)
                    }
                    return
                }
                guard bracket.length == 1 else { return }
                switch code.character(at: bracket.location) {
                case 0x7B: record(bracket, kind: .brace, opens: true, floor: floor)
                case 0x7D: record(bracket, kind: .brace, opens: false, floor: floor)
                case 0x5B: record(bracket, kind: .square, opens: true, floor: floor)
                case 0x5D: record(bracket, kind: .square, opens: false, floor: floor)
                case 0x28: record(bracket, kind: .round, opens: true, floor: floor)
                case 0x29: record(bracket, kind: .round, opens: false, floor: floor)
                default: break
                }
            }
        }

        var offset = 0
        for region in context.regions {
            scan(NSRange(location: offset, length: region.opening.location - offset), floor: 0)
            let explicitBrackets = region.delimiter == #"\("# || region.delimiter == #"\["#
            if explicitBrackets {
                record(region.opening, kind: .math, opens: true, floor: 0)
            } else {
                scan(region.opening, floor: 0)
            }
            let floor = openings.count
            scan(region.body, floor: floor, inMath: true)
            trimOpenings(to: floor)
            if let closing = region.closing {
                if explicitBrackets {
                    record(closing, kind: .math, opens: false, floor: 0)
                } else {
                    scan(closing, floor: 0)
                }
            }
            offset = region.closing.map(NSMaxRange) ?? NSMaxRange(region.body)
        }
        scan(NSRange(location: offset, length: code.length - offset), floor: 0)
        self.brackets = brackets
    }

    func visible(in range: NSRange) -> ArraySlice<Bracket> {
        let start = firstBracket(endingAfter: range.location)
        var end = firstBracket(endingAfter: NSMaxRange(range))
        if end < brackets.count, brackets[end].range.location < NSMaxRange(range) { end += 1 }
        return brackets[start..<end]
    }

    func pair(at selection: NSRange, clickedCharacter: Int?) -> [NSRange] {
        let right = firstBracket(endingAfter: selection.location)
        let left = right - 1
        func containsSelection(_ index: Int) -> Bool {
            brackets.indices.contains(index) && brackets[index].range.location <= selection.location
                && NSMaxRange(selection) <= NSMaxRange(brackets[index].range)
        }

        let index: Int
        if selection.length > 0 {
            guard containsSelection(right) else { return [] }
            index = right
        } else if let clickedCharacter, let clicked = [left, right].first(where: {
            containsSelection($0) && NSLocationInRange(clickedCharacter, brackets[$0].range)
        }) {
            index = clicked
        } else if containsSelection(left), !brackets[left].opens {
            index = left
        } else if containsSelection(right) {
            index = right
        } else if containsSelection(left) {
            index = left
        } else {
            return []
        }
        guard let partner = brackets[index].partner else { return [] }
        return [brackets[index].range, brackets[partner].range]
    }

    private func firstBracket(endingAfter offset: Int) -> Int {
        var lower = 0
        var upper = brackets.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(brackets[middle].range) <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
}

final class SourceBracketLayoutManager: NSLayoutManager {
    // Keep selection feedback separate from syntax colors and TextKit's selected/marked text.
    var highlightedBrackets: [NSRange] = [] {
        didSet {
            guard highlightedBrackets != oldValue, let length = textStorage?.length else { return }
            let document = NSRange(location: 0, length: length)
            for bracket in oldValue + highlightedBrackets {
                let range = NSIntersectionRange(bracket, document)
                if range.length > 0 { invalidateDisplay(forCharacterRange: range) }
            }
            if !oldValue.isEmpty, let editor = textContainers.first?.textView {
                // The outline can extend past the rectangle TextKit invalidates for the glyph.
                editor.setNeedsDisplay(editor.visibleRect)
            }
        }
    }

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        guard !highlightedBrackets.isEmpty, glyphs.length > 0,
              let container = textContainer(forGlyphAt: glyphs.location, effectiveRange: nil),
              let editor = container.textView as? ManuscriptTextView, !editor.hasMarkedText(),
              let storage = textStorage else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let visible = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for bracket in highlightedBrackets {
            let range = NSIntersectionRange(bracket, visible)
            guard range.length > 0, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { continue }
            let bracketGlyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard bracketGlyphs.length > 0 else { continue }
            let isSelected = NSIntersectionRange(range, editor.selectedRange()).length > 0
            enumerateLineFragments(forGlyphRange: bracketGlyphs) { line, _, _, lineGlyphs, _ in
                let segment = NSIntersectionRange(bracketGlyphs, lineGlyphs)
                guard segment.length > 0,
                      self.propertyForGlyph(at: segment.location).intersection([.null, .controlCharacter]).isEmpty else { return }
                // Lines with an expanded formula also contain the rendered preview below the source baseline.
                let baseline = line.minY + self.location(forGlyphAt: segment.location).y
                let top = max(line.minY, baseline - ceil(font.ascender) - 1)
                let bottom = min(line.maxY, baseline + ceil(-font.descender) + 1)
                self.enumerateEnclosingRects(forGlyphRange: segment, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                             in: container) { rect, _ in
                    guard rect.width > 1, bottom > top else { return }
                    let frame = NSRect(x: rect.minX + origin.x + 0.5, y: top + origin.y,
                                       width: rect.width - 1, height: bottom - top)
                    let path = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
                    // The selected endpoint keeps AppKit's selection fill with the same outline as its partner.
                    if !isSelected {
                        PaperPalette.bracketMatchFill.setFill()
                        path.fill()
                    }
                    PaperPalette.bracketMatchBorder.setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
        }
    }
}
