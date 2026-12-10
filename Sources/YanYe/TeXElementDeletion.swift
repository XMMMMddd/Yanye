import Foundation

enum TeXElementDeletion {
    enum Direction { case backward, forward }

    struct Edit {
        let range: NSRange
        let replacement: String
        var caretOffset: Int = 0
    }

    private static let mathArgumentCounts = [
        "\\cfrac": 2, "\\genfrac": 6, "\\dbinom": 2, "\\tbinom": 2,
        "\\overset": 2, "\\underset": 2, "\\stackrel": 2, "\\prescript": 3,
        "\\cancelto": 2, "\\cancel": 1, "\\bcancel": 1, "\\xcancel": 1,
        "\\vec": 1, "\\tilde": 1, "\\widetilde": 1, "\\widehat": 1,
        "\\dot": 1, "\\ddot": 1, "\\overbrace": 1, "\\underbrace": 1,
        "\\boxed": 1, "\\phantom": 1, "\\hphantom": 1, "\\vphantom": 1,
        "\\mathsf": 1, "\\mathtt": 1, "\\mathfrak": 1, "\\mathscr": 1,
        "\\bm": 1, "\\mbox": 1, "\\fbox": 1, "\\colorbox": 2, "\\fcolorbox": 3,
    ]
    private static let sizingCommands = ["\\left": "\\right", "\\bigl": "\\bigr", "\\Bigl": "\\Bigr",
                                         "\\biggl": "\\biggr", "\\Biggl": "\\Biggr"]
    private static let delimiterTokens = ["(", ")", "[", "]", "|", ".", "/", "<", ">", #"\{"#, #"\}"#, #"\|"#,
                                          #"\langle"#, #"\rangle"#, #"\lvert"#, #"\rvert"#, #"\lVert"#, #"\rVert"#,
                                          #"\lfloor"#, #"\rfloor"#, #"\lceil"#, #"\rceil"#, #"\vert"#, #"\Vert"#]
    private static let delimiterSyntax: NSRegularExpression = {
        let names = (Array(sizingCommands.keys) + Array(sizingCommands.values))
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let delimiters = delimiterTokens.map { token in
            NSRegularExpression.escapedPattern(for: token) + (token.count > 2 ? #"(?![A-Za-z@])"# : "")
        }.joined(separator: "|")
        let sizing = "(?:(\(names))|" + #"\\(?:middle|[bB]igg?m?))"#
        return try! NSRegularExpression(pattern: sizing + "(?![A-Za-z@])\\s*(?:\(delimiters))|" + #"\\(?:[A-Za-z@]+|[^\r\n])|[{}\[\]]"#)
    }()
    private static let selectionTokens = try! NSRegularExpression(pattern: #"[\\{}\[\]^_]"#)

    typealias MathBody = (code: NSString, range: NSRange)

    static func edit(in source: NSString, selection: NSRange, direction: Direction,
                     mathBodyAt: (Int) -> MathBody?,
                     projectArgumentCount: (String) -> Int?) -> Edit? {
        guard selection.location <= source.length, selection.length <= source.length - selection.location else { return nil }
        if selection.length == 0 || source.substring(with: selection).allSatisfy(\.isWhitespace) {
            let left = SourcePairDeletion.skippingWhitespace(in: source, before: selection.location)
            let right = SourcePairDeletion.skippingWhitespace(in: source, after: NSMaxRange(selection))
            if left > 0, right < source.length {
                if let pair = sizedPair(touching: left - 1, in: source, command: command(touching: left - 1, in: source),
                                        mathBodyAt: mathBodyAt), NSMaxRange(pair.opening) == left, pair.closing.location == right {
                    return removal(in: source, from: pair.opening.location, to: endOfScripts(in: source, after: NSMaxRange(pair.closing)))
                }
                if counterpart(of: source.character(at: left - 1)) == source.character(at: right),
                   let range = elementRange(touching: left - 1, in: source, mathBodyAt: mathBodyAt,
                                            projectArgumentCount: projectArgumentCount) {
                    return removal(in: source, from: range.location, to: NSMaxRange(range))
                }
            }
        }

        if selection.length == 0 {
            let offset = direction == .backward ? selection.location - 1 : selection.location
            guard offset >= 0, offset < source.length else { return nil }
            let start = source.rangeOfComposedCharacterSequence(at: offset).location
            guard let range = elementRange(touching: start, in: source, mathBodyAt: mathBodyAt,
                                            projectArgumentCount: projectArgumentCount) else { return nil }
            return removal(in: source, from: range.location, to: NSMaxRange(range))
        }

        // A selection can cut a command or a script token at either edge, or cross a group boundary inside it.
        var range: NSRange?
        var coveredEnd = selection.location
        func includeElement(touching offset: Int) {
            guard offset >= coveredEnd,
                  let element = elementRange(touching: offset, in: source, mathBodyAt: mathBodyAt,
                                              projectArgumentCount: projectArgumentCount) else { return }
            range = NSUnionRange(range ?? selection, element)
            coveredEnd = NSMaxRange(element)
        }
        includeElement(touching: selection.location)
        Self.selectionTokens.enumerateMatches(in: source as String, range: selection) { match, _, stop in
            if let match { includeElement(touching: match.range.location) }
            if coveredEnd >= NSMaxRange(selection) { stop.pointee = true }
        }
        includeElement(touching: NSMaxRange(selection) - 1)
        guard let range else { return nil }
        return removal(in: source, from: range.location, to: NSMaxRange(range))
    }

    private static func elementRange(touching offset: Int, in source: NSString,
                                     mathBodyAt: (Int) -> MathBody?,
                                     projectArgumentCount: (String) -> Int?) -> NSRange? {
        let command = command(touching: offset, in: source)
        if let pair = sizedPair(touching: offset, in: source, command: command, mathBodyAt: mathBodyAt) {
            let end = endOfScripts(in: source, after: NSMaxRange(pair.closing))
            return NSRange(location: pair.opening.location, length: end - pair.opening.location)
        }
        if let group = group(touching: offset, in: source),
           let range = elementRange(for: group, in: source, projectArgumentCount: projectArgumentCount) {
            return range
        }
        let token = source.character(at: offset)
        if token == 0x5B || token == 0x5D, !TeXStructure.isEscaped(in: source, at: offset),
           let body = mathBodyAt(offset), let pair = delimiterPair(touching: offset, in: body, kind: .plain) {
            let opening = pair.opening.location
            let before = SourcePairDeletion.skippingWhitespace(in: source, before: opening)
            let start = scriptStart(in: source, before: before) ?? opening
            let end = endOfScripts(in: source, after: NSMaxRange(pair.closing))
            return NSRange(location: start, length: end - start)
        }
        if let command, let range = commandRange(command, targeting: nil, in: source, projectArgumentCount: projectArgumentCount) {
            return range
        }
        let tokenStart = command?.range.location ?? controlSymbolStart(in: source, at: offset)
        if let script = scriptStart(in: source, before: offset + 1)
                ?? scriptStart(in: source, before: SourcePairDeletion.skippingWhitespace(in: source, before: tokenStart)) {
            let start = SourcePairDeletion.skippingWhitespace(in: source, after: script + 1)
            if start < source.length, let end = scriptArgumentEnd(in: source, at: start),
               offset < end, source.character(at: start) == 0x7B || mathBodyAt(script).map({ end <= NSMaxRange($0.range) }) == true {
                return NSRange(location: script, length: end - script)
            }
        }
        return nil
    }

    private static func group(touching offset: Int, in source: NSString) -> NSRange? {
        let token = source.character(at: offset)
        if counterpart(of: token) != nil, let end = matchingBracket(in: source, at: offset, step: 1) {
            return NSRange(location: offset, length: end - offset + 1)
        }
        if token == 0x7D || token == 0x5D, let start = matchingBracket(in: source, at: offset, step: -1) {
            return NSRange(location: start, length: offset - start + 1)
        }
        return nil
    }

    private static func elementRange(for group: NSRange, in source: NSString,
                                     projectArgumentCount: (String) -> Int?) -> NSRange? {
        let opening = group.location
        let beforeGroup = SourcePairDeletion.skippingWhitespace(in: source, before: opening)
        let isOptional = source.character(at: opening) == 0x5B
        if !isOptional, let script = scriptStart(in: source, before: beforeGroup) {
            return NSUnionRange(NSRange(location: script, length: 1), group)
        }
        if let command = owner(ofGroupAt: opening, in: source) {
            return commandRange(command, targeting: group, in: source, projectArgumentCount: projectArgumentCount)
        }
        guard !isOptional else { return nil }
        let end = endOfScripts(in: source, after: NSMaxRange(group))
        return NSRange(location: opening, length: end - opening)
    }

    private static func commandRange(_ command: (name: String, range: NSRange), targeting group: NSRange?,
                                     in source: NSString, projectArgumentCount: (String) -> Int?) -> NSRange? {
        let name = command.name
        let baseName = name.hasSuffix("*") ? String(name.dropLast()) : name
        if baseName == "\\item", let group, source.character(at: group.location) == 0x5B,
           group.location == SourcePairDeletion.skippingWhitespace(in: source, after: NSMaxRange(command.range)) {
            return group
        }
        guard let count = mathArgumentCounts[baseName] ?? TeXCompletion.argumentCount(for: name)
                ?? TeXCompletion.argumentCount(for: baseName) ?? projectArgumentCount(baseName), count > 0 else { return nil }
        let arguments = arguments(in: source, after: NSMaxRange(command.range), required: count,
                                  allowsTrailingOptions: ["\\newcommand", "\\renewcommand", "\\newenvironment", "\\newtheorem"].contains(baseName))
        guard let last = arguments.last, group.map(arguments.contains) ?? true else { return nil }
        if let group, source.character(at: group.location) == 0x5B,
           arguments.contains(where: { source.character(at: $0.location) == 0x7B }) {
            // A supplied option can be omitted while the command keeps its required arguments.
            return group
        }
        let end = endOfScripts(in: source, after: NSMaxRange(last))
        return NSRange(location: command.range.location, length: end - command.range.location)
    }

    private static func command(touching offset: Int, in source: NSString) -> (name: String, range: NSRange)? {
        let start: Int
        if source.character(at: offset) == 0x5C {
            start = offset
        } else {
            guard let command = SourcePairDeletion.precedingTeXCommand(in: source, before: offset + 1),
                  command.name.hasPrefix("\\") else { return nil }
            start = command.range.location
        }
        guard var end = controlWordEnd(in: source, at: start) else { return nil }
        if end < source.length, source.character(at: end) == 0x2A { end += 1 }
        let range = NSRange(location: start, length: end - start)
        return (source.substring(with: range), range)
    }

    private static func owner(ofGroupAt opening: Int, in source: NSString) -> (name: String, range: NSRange)? {
        var end = SourcePairDeletion.skippingWhitespace(in: source, before: opening)
        // LaTeX macros have up to nine parameters. Stop at the first command or other token.
        for _ in 0...9 {
            if let command = SourcePairDeletion.precedingTeXCommand(in: source, before: end), command.name.hasPrefix("\\") {
                return command
            }
            guard end > 0, [0x7D, 0x5D].contains(source.character(at: end - 1)),
                  let start = matchingBracket(in: source, at: end - 1, step: -1) else { break }
            end = SourcePairDeletion.skippingWhitespace(in: source, before: start)
        }
        return nil
    }

    private static func arguments(in source: NSString, after offset: Int, required: Int,
                                  allowsTrailingOptions: Bool) -> [NSRange] {
        var result: [NSRange] = []
        var end = offset
        var mandatory = 0
        while result.count < required + 4 {
            let start = SourcePairDeletion.skippingWhitespace(in: source, after: end)
            guard start < source.length, let closing = counterpart(of: source.character(at: start)),
                  mandatory < required || (allowsTrailingOptions && closing == 0x5D),
                  let last = matchingBracket(in: source, at: start, step: 1) else { break }
            if closing == 0x7D { mandatory += 1 }
            end = last + 1
            result.append(NSRange(location: start, length: end - start))
        }
        return result
    }

    private static func scriptStart(in source: NSString, before offset: Int) -> Int? {
        guard offset > 0, [0x5E, 0x5F].contains(source.character(at: offset - 1)),
              !TeXStructure.isEscaped(in: source, at: offset - 1) else { return nil }
        return offset - 1
    }

    private static func endOfScripts(in source: NSString, after offset: Int) -> Int {
        var end = offset
        while end < source.length {
            let next = SourcePairDeletion.skippingWhitespace(in: source, after: end)
            guard next < source.length else { break }
            let token = source.character(at: next)
            if token == 0x27 {
                end = next + 1
            } else if token == 0x5E || token == 0x5F {
                let start = SourcePairDeletion.skippingWhitespace(in: source, after: next + 1)
                guard start < source.length, let target = scriptArgumentEnd(in: source, at: start) else { break }
                end = target
            } else {
                break
            }
        }
        return end
    }

    private static func scriptArgumentEnd(in source: NSString, at start: Int) -> Int? {
        switch source.character(at: start) {
        case 0x7B:
            return matchingBracket(in: source, at: start, step: 1).map { $0 + 1 }
        case 0x5C:
            return controlWordEnd(in: source, at: start) ?? (start + 1 < source.length ? start + 2 : nil)
        case 0x24, 0x25, 0x26, 0x5E, 0x5F, 0x7D:
            return nil
        default:
            return NSMaxRange(source.rangeOfComposedCharacterSequence(at: start))
        }
    }

    private static func controlWordEnd(in source: NSString, at start: Int) -> Int? {
        guard start < source.length, source.character(at: start) == 0x5C,
              !TeXStructure.isEscaped(in: source, at: start) else { return nil }
        var end = start + 1
        while end < source.length {
            let token = source.character(at: end)
            guard (0x41...0x5A).contains(token) || (0x61...0x7A).contains(token) || token == 0x40 else { break }
            end += 1
        }
        return end > start + 1 ? end : nil
    }

    private static func controlSymbolStart(in source: NSString, at offset: Int) -> Int {
        TeXStructure.isEscaped(in: source, at: offset) ? offset - 1 : offset
    }

    private static func sizedPair(touching offset: Int, in source: NSString, command: (name: String, range: NSRange)?,
                                  mathBodyAt: (Int) -> MathBody?) -> (opening: NSRange, closing: NSRange)? {
        func isSizingCommand(_ name: String) -> Bool {
            sizingCommands[name] != nil || sizingCommands.values.contains(name)
        }
        if command.map({ isSizingCommand($0.name) }) != true {
            let start = command?.range.location ?? controlSymbolStart(in: source, at: offset)
            guard command.map({ delimiterTokens.contains($0.name) }) ?? delimiterTokens.contains(where: {
                $0.utf16.first == source.character(at: start)
            }), let prefix = SourcePairDeletion.precedingTeXCommand(in: source,
                before: SourcePairDeletion.skippingWhitespace(in: source, before: start)),
                isSizingCommand(prefix.name) else { return nil }
        }
        guard let body = mathBodyAt(offset) else { return nil }
        return delimiterPair(touching: offset, in: body, kind: .sized)
    }

    private enum DelimiterKind { case sized, plain }

    private static func delimiterPair(touching offset: Int, in body: MathBody,
                                      kind: DelimiterKind) -> (opening: NSRange, closing: NSRange)? {
        var openings: [(range: NSRange, closer: String, depth: Int)] = []
        var braceDepth = 0
        var pair: (NSRange, NSRange)?
        delimiterSyntax.enumerateMatches(in: body.code as String, range: body.range) { match, _, stop in
            guard let match else { return }
            let token = body.code.substring(with: match.range)
            if token == "{" {
                braceDepth += 1
                return
            }
            if token == "}" {
                while let opening = openings.last, opening.depth == braceDepth { openings.removeLast() }
                braceDepth = max(0, braceDepth - 1)
                return
            }
            let delimiter: String
            let closer: String?
            switch kind {
            case .plain:
                guard token == "[" || token == "]" else { return }
                delimiter = token
                closer = token == "[" ? "]" : nil
            case .sized:
                let name = match.range(at: 1)
                guard name.location != NSNotFound else { return }
                delimiter = body.code.substring(with: name)
                closer = sizingCommands[delimiter]
            }
            if let closer {
                openings.append((match.range, closer, braceDepth))
            } else if let opening = openings.last, opening.depth == braceDepth, opening.closer == delimiter {
                openings.removeLast()
                if NSLocationInRange(offset, opening.range) || NSLocationInRange(offset, match.range) {
                    pair = (opening.range, match.range)
                    stop.pointee = true
                }
            }
        }
        return pair
    }

    private static func counterpart(of opening: unichar) -> unichar? {
        switch opening {
        case 0x7B: 0x7D // {}
        case 0x5B: 0x5D // []
        default: nil
        }
    }

    private static func matchingBracket(in source: NSString, at index: Int, step: Int) -> Int? {
        let opening = source.character(at: index)
        let closing: unichar
        switch opening {
        case 0x7B: closing = 0x7D
        case 0x7D: closing = 0x7B
        case 0x5B: closing = 0x5D
        case 0x5D: closing = 0x5B
        default: return nil
        }
        guard !TeXStructure.isEscaped(in: source, at: index) else { return nil }
        let square = opening == 0x5B || opening == 0x5D
        let braceOpening: unichar = step > 0 ? 0x7B : 0x7D
        let braceClosing: unichar = step > 0 ? 0x7D : 0x7B
        var braceDepth = 0
        var depth = 1
        var cursor = index + step
        while cursor >= 0, cursor < source.length {
            let token = source.character(at: cursor)
            if !TeXStructure.isEscaped(in: source, at: cursor) {
                if square, token == braceOpening { braceDepth += 1 }
                if square, token == braceClosing {
                    guard braceDepth > 0 else { return nil }
                    braceDepth -= 1
                }
                if braceDepth == 0 {
                    if token == opening { depth += 1 }
                    if token == closing { depth -= 1 }
                    if depth == 0 { return cursor }
                }
            }
            cursor += step
        }
        return nil
    }

    private static func removal(in source: NSString, from start: Int, to end: Int) -> Edit {
        let range = NSRange(location: start, length: end - start)
        guard start > 0, end < source.length else { return Edit(range: range, replacement: "") }
        let left = source.character(at: start - 1)
        let right = source.character(at: end)
        if left == 0x24, right == 0x24 {
            let isDisplay = start >= 2 && end + 1 < source.length
                && source.character(at: start - 2) == 0x24 && source.character(at: end + 1) == 0x24
            return Edit(range: range, replacement: isDisplay ? "\n\n" : " ", caretOffset: isDisplay ? 1 : 0)
        }
        let letter = (0x41...0x5A).contains(right) || (0x61...0x7A).contains(right) || right == 0x40
        let previousCommand = SourcePairDeletion.precedingTeXCommand(in: source, before: start)?.name
        let joinsCommandName = letter && previousCommand?.hasPrefix("\\") == true && previousCommand?.hasSuffix("*") == false
        return Edit(range: range, replacement: joinsCommandName ? " " : "")
    }
}
