import Foundation

enum MathDelimiters {
    struct Edit {
        let range: NSRange
        let replacement: String
        let caretOffset: Int
    }

    private struct Pair {
        let opening: Int
        let closing: Int
    }

    private enum Sizing: Equatable { case plain, paired, fixed }

    private enum Kind {
        case round, square

        init?(_ token: String) {
            switch token {
            case "(", ")": self = .round
            case "[", "]": self = .square
            default: return nil
            }
        }
    }

    private struct Opening {
        let offset: Int
        let sizing: Sizing
        let kind: Kind?
        let isOptional: Bool
        var needsSizing = false
    }

    private struct Group {
        let isText: Bool
        var openings: [Opening] = []
    }

    private static let tokens = try! NSRegularExpression(
        pattern: #"\\(?:(left|right)\s*(\\(?:[A-Za-z@]+|[^\r\n])|[()\[\]|.<>/])|(?:bigg?|Bigg?)[lrm]?\s*([()\[\]])|(?:text|mbox|textrm|textsf|texttt|textbf|textit|emph|operatorname)\*?\s*\{|\\|[A-Za-z@]+|[^\r\n])|[{}()\[\]&]"#
    )
    private static let fractions: Set<String> = [#"\frac"#, #"\dfrac"#, #"\tfrac"#, #"\cfrac"#, #"\genfrac"#]

    static func isClosingDelimiter(_ character: unichar) -> Bool {
        character == 0x29 || character == 0x5D
    }

    static func followingEdit(in source: NSString, context: TeXMathMap, caret: Int) -> Edit? {
        guard caret > 0, caret <= source.length, isClosingDelimiter(source.character(at: caret - 1)) else { return nil }
        return edit(in: source, context: context, selection: NSRange(location: caret - 1, length: 0), inserted: nil)
    }

    static func closingEdit(_ delimiter: String, in source: NSString, context: TeXMathMap, selection: NSRange) -> Edit? {
        guard selection.length == 0, delimiter == ")" || delimiter == "]" else { return nil }
        return edit(in: source, context: context, selection: selection, inserted: delimiter)
    }

    private static func edit(in source: NSString, context: TeXMathMap, selection: NSRange, inserted: String?) -> Edit? {
        guard let region = context.mathBody(containing: selection), region.body.length <= 12_000 else { return nil }
        // A virtual closer lets the scan find both the pair just completed and its already-closed ancestors.
        let cursor = selection.location
        let body = context.code.substring(with: region.body) as NSString
        let closingOffset = cursor - region.body.location
        let expression = inserted.map { body.replacingCharacters(in: NSRange(location: closingOffset, length: 0), with: $0) } ?? body as String
        let pairs = enclosingPairs(in: expression, closingAt: closingOffset)
        guard let first = pairs.first, let last = pairs.last,
              !context.isIgnored(at: region.body.location + first.opening),
              !context.isIgnored(at: region.body.location + last.closing) else { return nil }
        let origin = region.body.location
        let end = origin + last.closing + (inserted == nil ? 1 : 0)
        let range = NSRange(location: origin + first.opening, length: end - (origin + first.opening))
        let replacement = NSMutableString(string: source.substring(with: range))
        if let inserted { replacement.insert(inserted, at: cursor - range.location) }

        let insertions = pairs.flatMap { [($0.opening, #"\left"#), ($0.closing, #"\right"#)] }
        var caretOffset = cursor - range.location + 1
        for (offset, command) in insertions.sorted(by: { $0.0 > $1.0 }) {
            let index = offset - first.opening
            replacement.insert(command, at: index)
            if offset <= closingOffset { caretOffset += command.utf16.count }
        }
        return Edit(range: range, replacement: replacement as String, caretOffset: caretOffset)
    }

    private static func enclosingPairs(in expression: String, closingAt cursor: Int) -> [Pair] {
        let source = expression as NSString
        var groups = [Group(isText: false)]
        var targetAncestors: Set<Int>?
        var pairs: [Pair] = []
        func markEnclosingPair() {
            for index in groups.indices.reversed() {
                if groups[index].openings.last?.isOptional == true { return }
                if let parent = groups[index].openings.lastIndex(where: { $0.kind != nil && !$0.isOptional }) {
                    groups[index].openings[parent].needsSizing = true
                    return
                }
            }
        }
        for match in tokens.matches(in: expression, range: NSRange(location: 0, length: source.length)) {
            let token = source.substring(with: match.range)
            let current = groups.count - 1
            if token == "}" {
                guard current > 0 else { return [] }
                groups.removeLast()
                continue
            }
            if token == "{" || (token.hasSuffix("{") && token != #"\{"# && match.range(at: 1).location == NSNotFound) {
                groups.append(Group(isText: groups[current].isText || token != "{"))
                continue
            }
            guard !groups[current].isText else { continue }
            if fractions.contains(token) {
                markEnclosingPair()
                continue
            }
            if token == "&" || token == #"\\"# {
                groups[current].openings.removeAll()
                continue
            }
            let paired = match.range(at: 1)
            let sizedDelimiter = match.range(at: 2)
            let fixed = match.range(at: 3)
            let sizing: Sizing = paired.location != NSNotFound ? .paired : (fixed.location != NSNotFound ? .fixed : .plain)
            let delimiter = sizing == .plain ? token : source.substring(with: sizing == .fixed ? fixed : sizedDelimiter)
            let kind = Kind(delimiter)
            if sizing == .paired ? source.substring(with: paired) == "left" : delimiter == "(" || delimiter == "[" {
                let optional = sizing == .plain && kind == .square && isOptionalArgument(in: source, openingAt: match.range.location)
                groups[current].openings.append(Opening(offset: match.range.location, sizing: sizing, kind: kind, isOptional: optional))
                continue
            }
            guard sizing == .paired || delimiter == ")" || delimiter == "]", let opening = groups[current].openings.last,
                  (opening.sizing == .paired) == (sizing == .paired),
                  sizing == .paired || opening.kind == kind else { continue }
            groups[current].openings.removeLast()
            let isTarget = match.range.location == cursor
            if opening.needsSizing, !opening.isOptional, opening.sizing == .plain, sizing == .plain,
               isTarget || targetAncestors?.contains(opening.offset) == true {
                pairs.append(Pair(opening: opening.offset, closing: match.range.location))
            }
            if isTarget { targetAncestors = Set(groups.flatMap { $0.openings.map(\.offset) }) }
            if !opening.isOptional, let kind, opening.kind == kind { markEnclosingPair() }
        }
        return pairs.reversed()
    }

    private static func isOptionalArgument(in source: NSString, openingAt offset: Int) -> Bool {
        let prefixEnd = SourcePairDeletion.skippingWhitespace(in: source, before: offset)
        if let command = SourcePairDeletion.precedingTeXCommand(in: source, before: prefixEnd)?.name {
            return command == #"\sqrt"# || command == #"\cfrac"#
        }
        guard prefixEnd > 0, source.character(at: prefixEnd - 1) == 0x7D else { return false }
        let brace = source.range(of: "{", options: .backwards, range: NSRange(location: 0, length: prefixEnd))
        guard brace.location != NSNotFound else { return false }
        let commandEnd = SourcePairDeletion.skippingWhitespace(in: source, before: brace.location)
        return SourcePairDeletion.precedingTeXCommand(in: source, before: commandEnd)?.name == #"\begin"#
    }
}
