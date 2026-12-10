import Foundation

struct TeXMathRegion {
    let opening: NSRange
    let body: NSRange
    let closing: NSRange?
    let delimiter: String

    var isDisplay: Bool { !["$", "\\(", "\\begin{math}"].contains(delimiter) }

    func expression(in code: NSString) -> String {
        let content = code.substring(with: body)
        if delimiter.hasPrefix("\\begin"), !["\\begin{math}", "\\begin{displaymath}"].contains(delimiter), let closing {
            return code.substring(with: NSUnionRange(opening, closing))
        }
        return content
    }
}

struct TeXMathMap {
    let code: NSString
    let regions: [TeXMathRegion]
    private let alignments: [TeXMathRegion]
    private let ignoredRanges: [NSRange]
    private static let alignmentNames = Set(["align", "alignat", "flalign", "aligned", "alignedat", "split"])
    private static let tokens = try! NSRegularExpression(
        pattern: #"\\\\|\\\$|\\[()\[\]]|\\(?:begin|end)\s*\{\s*(equation|alignedat|aligned|alignat|flalign|align|split|gather|multline|eqnarray|displaymath|math)\*?\s*\}|\${1,2}"#
    )
    private static let displayBoundaries = try! NSRegularExpression(
        pattern: #"\\\\|\\[{}$]|[{}]|\$|\\[\[(]|\\begin\s*\{\s*(?:equation|alignat|flalign|align|gather|multline|eqnarray|displaymath|math)\*?\s*\}"#
    )

    init(_ source: String) {
        let (masked, ranges) = TeXStructure.maskedSource(source)
        let code = masked as NSString
        self.code = code
        ignoredRanges = ranges
        var math: [TeXMathRegion] = []
        typealias Boundary = (token: String, range: NSRange, close: String)
        var open: Boundary?
        var openAlignments: [Boundary] = []
        var alignments: [TeXMathRegion] = []
        func region(from opening: Boundary, to closing: NSRange?) -> TeXMathRegion {
            let offset = NSMaxRange(opening.range)
            return TeXMathRegion(opening: opening.range, body: NSRange(location: offset, length: (closing?.location ?? code.length) - offset),
                                 closing: closing, delimiter: opening.token)
        }
        let tokens = Self.tokens.matches(in: masked, range: NSRange(location: 0, length: code.length))
        let displays = tokens.compactMap { match in code.substring(with: match.range) == "$$" ? match.range.location : nil }
        let nextDisplay = Dictionary(uniqueKeysWithValues: zip(displays, displays.dropFirst()))
        for match in tokens {
            let token = code.substring(with: match.range).filter { !$0.isWhitespace }
            let name = match.range(at: 1)
            if name.location != NSNotFound, Self.alignmentNames.contains(code.substring(with: name)) {
                if let close = Self.closer(token) {
                    openAlignments.append((token, match.range, close))
                } else if let start = openAlignments.last, start.close == token {
                    alignments.append(region(from: start, to: match.range))
                    openAlignments.removeLast()
                }
            }
            if let start = open {
                if start.close == "$", token == "$$" {
                    // In inline math, the first dollar closes this formula and the second opens the next.
                    let closing = NSRange(location: match.range.location, length: 1)
                    math.append(region(from: start, to: closing))
                    open = ("$", NSRange(location: NSMaxRange(closing), length: 1), "$")
                    continue
                }
                guard start.close == token else { continue }
                math.append(region(from: start, to: match.range))
                open = nil
            } else if token == "$$", Self.crossesMathBoundary(in: masked, code: code, from: NSMaxRange(match.range),
                                                              to: nextDisplay[match.range.location] ?? code.length) {
                // Recover an empty pair left by older inline snippets before it swallows another equation.
                let start = match.range.location
                let opening = NSRange(location: start, length: 1)
                let closing = NSRange(location: start + 1, length: 1)
                math.append(region(from: ("$", opening, "$"), to: closing))
            } else if let close = Self.closer(token) {
                open = (token, match.range, close)
            }
        }
        if let start = open {
            math.append(region(from: start, to: nil))
        }
        regions = math
        self.alignments = alignments + openAlignments.map { region(from: $0, to: nil) }
    }

    private static func crossesMathBoundary(in source: String, code: NSString, from start: Int, to end: Int) -> Bool {
        var depth = 0
        var crosses = false
        displayBoundaries.enumerateMatches(in: source, range: NSRange(location: start, length: end - start)) { match, _, stop in
            guard let match else { return }
            switch code.substring(with: match.range) {
            case "{": depth += 1
            case "}": depth = max(0, depth - 1)
            case "\\\\", "\\{", "\\}", "\\$": break
            default:
                if depth == 0 {
                    crosses = true
                    stop.pointee = true
                }
            }
        }
        return crosses
    }

    private static func closer(_ token: String) -> String? {
        switch token {
        case "$", "$$": token
        case "\\(": "\\)"
        case "\\[": "\\]"
        case _ where token.hasPrefix("\\begin"): "\\end" + token.dropFirst(6)
        default: nil
        }
    }

    func region(at cursor: Int, includingOpener: Bool = false) -> TeXMathRegion? {
        if regions.contains(where: { $0.delimiter == "$$" && $0.opening.location + 1 == cursor }) {
            return TeXMathRegion(opening: NSRange(location: cursor - 1, length: 1), body: NSRange(location: cursor, length: 0),
                                 closing: NSRange(location: cursor, length: 1), delimiter: "$")
        }
        return regions.first { region in
            let start = includingOpener && region.delimiter.hasPrefix("\\begin") ? region.opening.location : region.body.location
            return start <= cursor && cursor <= NSMaxRange(region.body)
        }
    }

    func alignment(at cursor: Int) -> TeXMathRegion? {
        alignments.filter { $0.body.location <= cursor && cursor <= NSMaxRange($0.body) }
            .max { $0.body.location < $1.body.location }
    }

    func emptyMathRange(containing selection: NSRange, in source: NSString) -> NSRange? {
        guard !isIgnored(at: selection.location), !isIgnored(at: NSMaxRange(selection)) else { return nil }
        // Inspect the original text. The math scanner masks comments, which must not be removed as whitespace.
        for region in alignments + regions {
            guard let closing = region.closing, selection.location >= region.body.location,
                  NSMaxRange(selection) <= NSMaxRange(region.body),
                  source.substring(with: region.body).allSatisfy(\.isWhitespace) else { continue }
            return NSUnionRange(region.opening, closing)
        }
        // Older inline snippets could leave a bare pair of dollars with the caret in between.
        // A paired display opener cannot be treated as that empty inline placeholder.
        guard selection.length == 0 else { return nil }
        return regions.first {
            $0.delimiter == "$$" && $0.closing == nil && $0.opening.location + 1 == selection.location
                && source.substring(with: $0.body).allSatisfy(\.isWhitespace)
        }?.opening
    }

    func isIgnored(at cursor: Int) -> Bool {
        ignoredRanges.contains { $0.location < cursor && cursor <= NSMaxRange($0) }
    }

    func overlapsIgnoredSource(_ range: NSRange) -> Bool {
        ignoredRanges.contains { NSIntersectionRange(range, $0).length > 0 }
    }

    func mathBody(containing selection: NSRange) -> TeXMathRegion? {
        guard let region = region(at: selection.location), NSMaxRange(selection) <= NSMaxRange(region.body),
              !overlapsIgnoredSource(selection) else { return nil }
        return region
    }

    private static let environmentTokens = try! NSRegularExpression(pattern: #"\\\\|\\(begin|end)\s*\{([^{}\s]+)\}"#)
    private static let textBraces = try! NSRegularExpression(
        pattern: #"\\\\|\\[{}]|\\(?:text|mbox|textrm|textsf|texttt|operatorname)\s*\{|[{}]"#
    )

    func snippetScope(at cursor: Int) -> SnippetScope {
        let source = code as String
        var stack: [String] = []
        for match in Self.environmentTokens.matches(in: source, range: NSRange(location: 0, length: cursor))
            where match.range(at: 1).location != NSNotFound {
            let name = code.substring(with: match.range(at: 2))
            if code.substring(with: match.range(at: 1)) == "begin" {
                stack.append(name)
            } else if let index = stack.lastIndex(of: name) {
                stack.removeSubrange(index...)
            }
        }
        var mode: SnippetMode = .text
        if let region = region(at: cursor) {
            var braces: [Bool] = []
            let body = NSRange(location: region.body.location, length: cursor - region.body.location)
            for match in Self.textBraces.matches(in: source, range: body) {
                let token = code.substring(with: match.range)
                if token == "}" { _ = braces.popLast() }
                else if token.hasSuffix("{"), token != "\\{" { braces.append(token != "{") }
            }
            if !braces.contains(true) { mode = region.isDisplay ? .displayMath : .inlineMath }
        }
        return SnippetScope(mode: mode, environments: Set(stack))
    }
}

enum MathInput {
    struct FractionEdit {
        let range: NSRange
        let numerator: String
        var denominator: String? = nil

        var snippet: TeXSnippet {
            if let denominator {
                return TeXSnippet(#"\frac{[[0]]}{[[1]]}$0"#, suite: true, captures: [numerator, denominator])
            }
            return TeXSnippet(#"\frac{[[0]]}{$0}$1"#, suite: true, captures: [numerator])
        }
    }

    enum AlignmentEdit {
        case insert(String, at: Int)
        case move(to: Int)
    }

    private static let braces = try! NSRegularExpression(pattern: #"\\\\|\\[{}]|[{}]"#)
    private static let endOfRow = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)+(?:\*)?(?:\[[^\]\r\n]*\])?$"#)
    private static let nextRowBreak = try! NSRegularExpression(pattern: #"^[ \t]*\\\\(?!\\)(?:\*)?(?:\[[^\]\r\n]*\])?"#)
    private static let nextAlignment = try! NSRegularExpression(pattern: #"^[ \t]*&[ \t]*"#)

    static func alignmentEdit(in text: NSString, code: NSString, region: TeXMathRegion,
                              cursor: Int, newLine: Bool) -> AlignmentEdit? {
        var lineStart = 0
        var lineEnd = 0
        var contentEnd = 0
        text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
        let start = max(lineStart, region.body.location)
        let end = min(contentEnd, NSMaxRange(region.body))
        guard start <= cursor, cursor <= end, atAlignmentLevel(in: code, from: region.body.location, to: cursor) else { return nil }
        let prefix = code.substring(with: NSRange(location: start, length: cursor - start))
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        let suffix = code.substring(with: NSRange(location: cursor, length: end - cursor))
        let suffixRange = NSRange(location: 0, length: (suffix as NSString).length)
        if let closing = region.closing, closing.location <= contentEnd,
           trimmed.isEmpty, suffix.allSatisfy(\.isWhitespace) { return nil }

        if !newLine {
            if let existing = nextAlignment.firstMatch(in: suffix, range: suffixRange) {
                return .move(to: cursor + existing.range.length)
            }
            let space = prefix.last.map { $0.isWhitespace } ?? true
            return .insert(space ? "&" : " &", at: cursor)
        }

        let originalLine = text.substring(with: NSRange(location: lineStart, length: contentEnd - lineStart))
        let newline = contentEnd < lineEnd ? text.substring(with: NSRange(location: contentEnd, length: lineEnd - contentEnd)) : "\n"
        let indentation = String(originalLine.prefix { $0 == " " || $0 == "\t" })
        let onOpeningLine = region.opening.location >= lineStart
        let nextIndentation = onOpeningLine ? indentation + "    " : indentation
        let nextLine = newline + nextIndentation
        if let existing = nextRowBreak.firstMatch(in: suffix, range: suffixRange) {
            return .insert(nextLine, at: cursor + existing.range.length)
        }
        let hasBreak = endOfRow.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil

        // A blank body line or a row that already ends in \\ only needs an indented newline.
        let addBreak = !trimmed.isEmpty && !hasBreak
        let separator = prefix.last?.isWhitespace == true ? "\\\\" : " \\\\"
        return .insert((addBreak ? separator : "") + nextLine, at: cursor)
    }

    private static func atAlignmentLevel(in code: NSString, from start: Int, to cursor: Int) -> Bool {
        var depth = 0
        let prefix = code.substring(with: NSRange(location: start, length: cursor - start))
        let range = NSRange(prefix.startIndex..., in: prefix)
        for match in braces.matches(in: prefix, range: range) {
            switch (prefix as NSString).substring(with: match.range) {
            case "{": depth += 1
            case "}": depth = max(0, depth - 1)
            default: break
            }
        }
        return depth == 0
    }

    private static let commandSuffix = try! NSRegularExpression(pattern: #"\\[A-Za-z]+$"#)

    static func typedFraction(in text: NSString, context: TeXMathMap, selection: NSRange) -> FractionEdit? {
        guard let math = context.mathBody(containing: selection) else { return nil }
        if selection.length > 0 {
            return FractionEdit(range: selection, numerator: text.substring(with: selection))
        }
        let (start, prefix) = fractionPrefix(in: text, math: math, cursor: selection.location)
        guard let atom = parseAtomBackward(in: prefix, from: prefix.length) else { return nil }
        let replacement = NSRange(location: start + atom.range.location, length: atom.range.length)
        return FractionEdit(range: replacement, numerator: atom.numerator)
    }

    static func fractionOnTab(in text: NSString, math: TeXMathRegion, cursor: Int) -> FractionEdit? {
        let (start, prefix) = fractionPrefix(in: text, math: math, cursor: cursor)
        if prefix.length > 0, prefix.character(at: prefix.length - 1) == 47 {
            guard let numerator = parseAtomBackward(in: prefix, from: prefix.length - 1) else { return nil }
            let replacement = NSRange(location: start + numerator.range.location,
                                      length: prefix.length - numerator.range.location)
            return FractionEdit(range: replacement, numerator: numerator.numerator)
        }
        guard let denominator = parseAtomBackward(in: prefix, from: prefix.length) else { return nil }
        let slashIndex = denominator.range.location - 1
        guard slashIndex > 0, prefix.character(at: slashIndex) == 47,
              let numerator = parseAtomBackward(in: prefix, from: slashIndex) else { return nil }
        let replacement = NSRange(location: start + numerator.range.location,
                                  length: prefix.length - numerator.range.location)
        return FractionEdit(range: replacement, numerator: numerator.numerator, denominator: denominator.numerator)
    }

    private static func fractionPrefix(in text: NSString, math: TeXMathRegion, cursor: Int) -> (Int, NSString) {
        let line = text.lineRange(for: NSRange(location: cursor, length: 0))
        let start = max(line.location, math.body.location)
        return (start, text.substring(with: NSRange(location: start, length: cursor - start)) as NSString)
    }

    private static func parseAtomBackward(in s: NSString, from end: Int) -> (range: NSRange, numerator: String)? {
        guard end > 0, end <= s.length else { return nil }
        var pos = end
        var hasSuffix = false

        while pos > 0 {
            let last = s.character(at: pos - 1)
            if last == 39 { // '\''
                pos -= 1
                hasSuffix = true
                continue
            }
            var scriptArgStart: Int?
            if last == 125 { // '}'
                scriptArgStart = matchingDelimiter(in: s, closeAt: pos - 1, open: 123, close: 125)
            } else if let cmdStart = trailingCommandStart(in: s, before: pos) {
                scriptArgStart = cmdStart
            } else {
                let seq = s.rangeOfComposedCharacterSequence(at: pos - 1)
                if let ch = s.substring(with: seq).first,
                   !ch.isWhitespace,
                   !["(", ")", "[", "]", "{", "}", "/", "\\", "$", "&", "+", "-", "=", ","].contains(ch) {
                    scriptArgStart = seq.location
                }
            }
            if let argStart = scriptArgStart, argStart > 0 {
                let op = s.character(at: argStart - 1)
                if (op == 95 || op == 94) && !TeXStructure.isEscaped(in: s, at: argStart - 1) { // '_' or '^'
                    pos = argStart - 1
                    hasSuffix = true
                    continue
                }
            }
            break
        }

        guard pos > 0 else { return nil }
        var baseStart: Int?
        var shouldUngroup = false

        let last = s.character(at: pos - 1)
        if last == 41 || last == 93 || last == 125 { // ')', ']', '}'
            let openChar: unichar = last == 41 ? 40 : (last == 93 ? 91 : 123)
            if let openIndex = matchingDelimiter(in: s, closeAt: pos - 1, open: openChar, close: last) {
                if last != 125,
                   openIndex >= 5,
                   s.substring(with: NSRange(location: openIndex - 5, length: 5)) == "\\left",
                   !TeXStructure.isEscaped(in: s, at: openIndex - 5),
                   pos >= 7,
                   s.substring(with: NSRange(location: pos - 7, length: 6)) == "\\right",
                   !TeXStructure.isEscaped(in: s, at: pos - 7) {
                    baseStart = openIndex - 5
                } else if last == 125 {
                    var scan = openIndex
                    while scan > 0 {
                        let prev = s.character(at: scan - 1)
                        if prev == 125, let prevOpen = matchingDelimiter(in: s, closeAt: scan - 1, open: 123, close: 125) {
                            scan = prevOpen
                        } else if prev == 93, let prevOpen = matchingDelimiter(in: s, closeAt: scan - 1, open: 91, close: 93) {
                            scan = prevOpen
                        } else {
                            break
                        }
                    }
                    if let cmdStart = trailingCommandStart(in: s, before: scan) {
                        baseStart = cmdStart
                    } else {
                        baseStart = openIndex
                        shouldUngroup = !hasSuffix
                    }
                } else if last == 41 {
                    var fnEnd = openIndex
                    while fnEnd > 0, s.character(at: fnEnd - 1) == 39 { fnEnd -= 1 }
                    if let cmdStart = trailingCommandStart(in: s, before: fnEnd) {
                        baseStart = cmdStart
                    } else if fnEnd > 0,
                              let ch = s.substring(with: s.rangeOfComposedCharacterSequence(at: fnEnd - 1)).first,
                              ch.isLetter,
                              let wordStart = trailingWordOrNumberStart(in: s, before: fnEnd) {
                        baseStart = wordStart
                    } else {
                        baseStart = openIndex
                        shouldUngroup = !hasSuffix
                    }
                } else {
                    baseStart = openIndex
                }
            }
        } else if let cmdStart = trailingCommandStart(in: s, before: pos) {
            baseStart = cmdStart
        } else if let wordStart = trailingWordOrNumberStart(in: s, before: pos) {
            baseStart = wordStart
        }

        guard let start = baseStart else { return nil }
        let fullRange = NSRange(location: start, length: end - start)
        let raw = s.substring(with: fullRange)
        let numerator = shouldUngroup ? String(raw.dropFirst().dropLast()) : raw
        return (fullRange, numerator)
    }

    private static func matchingDelimiter(in s: NSString, closeAt closeIndex: Int, open: unichar, close: unichar) -> Int? {
        var depth = 1
        var i = closeIndex - 1
        while i >= 0 {
            let ch = s.character(at: i)
            if ch == close, !TeXStructure.isEscaped(in: s, at: i) {
                depth += 1
            } else if ch == open, !TeXStructure.isEscaped(in: s, at: i) {
                depth -= 1
                if depth == 0 { return i }
            }
            i -= 1
        }
        return nil
    }

    private static func trailingCommandStart(in s: NSString, before end: Int) -> Int? {
        let prefix = s.substring(to: end)
        guard let match = commandSuffix.firstMatch(in: prefix, range: NSRange(location: 0, length: end)) else { return nil }
        let start = match.range.location
        return TeXStructure.isEscaped(in: s, at: start) ? nil : start
    }

    private static func trailingWordOrNumberStart(in s: NSString, before end: Int) -> Int? {
        var i = end
        var hasChar = false
        while i > 0 {
            let seq = s.rangeOfComposedCharacterSequence(at: i - 1)
            let token = s.substring(with: seq)
            if let ch = token.first, ch.isLetter || ch.isNumber {
                i = seq.location
                hasChar = true
                continue
            }
            if token == ".", hasChar, i < end, i > 1 {
                let nextCh = s.substring(with: s.rangeOfComposedCharacterSequence(at: i)).first
                let prevSeq = s.rangeOfComposedCharacterSequence(at: i - 2)
                let prevCh = s.substring(with: prevSeq).first
                if nextCh?.isNumber == true, prevCh?.isNumber == true {
                    i = seq.location
                    continue
                }
            }
            break
        }
        guard hasChar else { return nil }
        if i > 0, s.character(at: i - 1) == 92, !TeXStructure.isEscaped(in: s, at: i - 1) { return nil }
        return i
    }

    static func tabOut(in code: NSString, region: TeXMathRegion, cursor: Int) -> Int? {
        let end = NSMaxRange(region.body)
        guard cursor <= end else { return nil }
        for index in cursor..<end where [41, 93, 125].contains(code.character(at: index)) {
            return index + 1
        }
        if let closing = region.closing,
           code.substring(with: NSRange(location: cursor, length: end - cursor)).allSatisfy(\.isWhitespace) {
            return NSMaxRange(closing)
        }
        return nil
    }
}
