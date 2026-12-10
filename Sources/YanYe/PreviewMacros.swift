import Foundation

/// The subset of project definitions that a local math preview can pass to KaTeX as data.
struct PreviewMacroDefinition: Hashable {
    let replacement: String
    let arguments: Int
}

struct PreviewMacroSource {
    private enum Entry {
        case definition(name: String, replacement: String, arguments: Int, fallback: Bool)
        case include(name: String, suffix: String)
    }

    private let entries: [Entry]
    private static let commands = try! NSRegularExpression(
        pattern: #"\\\\|\\(newcommand|renewcommand|providecommand|DeclareRobustCommand|DeclareMathOperator)\b(\*)?\s*(?:\{\s*(\\[A-Za-z@]+)\s*\}|(\\[A-Za-z@]+))\s*(?:\[\s*([0-9])\s*\]\s*)?(\{)|\\(NewDocumentCommand|RenewDocumentCommand|ProvideDocumentCommand|DeclareDocumentCommand)\b\*?\s*(?:\{\s*(\\[A-Za-z@]+)\s*\}|(\\[A-Za-z@]+))\s*\{\s*([m\s]*)\}\s*(\{)|\\([egx]?def)\b\s*(\\[A-Za-z@]+)\s*((?:#[1-9]\s*)*)(\{)|\\(input|include|subfile|usepackage|RequirePackage|documentclass|LoadClass)\s*(?:\[[^\]]*\]\s*)?\{([^{}\r\n]+)\}"#
    )
    private static let definitionHeaders = try! NSRegularExpression(
        pattern: #"\\\\|\\(?:newcommand|renewcommand|providecommand|DeclareRobustCommand|DeclareMathOperator)\b\*?\s*(?:\{\s*\\[A-Za-z@]+\s*\}|\\[A-Za-z@]+)(?:\s*\[[^\]\r\n]*\]){0,2}\s*(\{)|\\(?:NewDocumentCommand|RenewDocumentCommand|ProvideDocumentCommand|DeclareDocumentCommand)\b\*?\s*(?:\{\s*\\[A-Za-z@]+\s*\}|\\[A-Za-z@]+)\s*\{[^{}\r\n]*\}\s*(\{)|\\(?:newenvironment|renewenvironment)\b\*?\s*\{[^{}\r\n]+\}(?:\s*\[[^\]\r\n]*\]){0,2}\s*(\{)|\\(?:[egx]?def)\b\s*\\[A-Za-z@]+(?:\s*#[1-9])*\s*(\{)|\\let\b\s*\\[A-Za-z@]+\s*=?\s*\\[A-Za-z@]+"#
    )

    init(in code: String) {
        let source = code as NSString
        let whole = NSRange(location: 0, length: source.length)
        var entries: [Entry] = []
        var previousBodyEnd = 0
        for match in Self.commands.matches(in: code, range: whole) where match.range.location >= previousBodyEnd {
            if match.range(at: 1).location != NSNotFound {
                let kind = source.substring(with: match.range(at: 1))
                let name = source.substring(with: match.range(at: match.range(at: 3).location == NSNotFound ? 4 : 3))
                let arguments = match.range(at: 5).location == NSNotFound ? 0 : (Int(source.substring(with: match.range(at: 5))) ?? 0)
                let start = NSMaxRange(match.range)
                guard let end = Self.closingBrace(in: source, bodyStart: start) else { continue }
                previousBodyEnd = end + 1
                let body = source.substring(with: NSRange(location: start, length: end - start))
                let replacement: String
                if kind == "DeclareMathOperator" {
                    let star = match.range(at: 2).location == NSNotFound ? "" : "*"
                    replacement = "\\operatorname\(star){\(body)}"
                } else {
                    replacement = body
                }
                entries.append(.definition(name: name, replacement: replacement, arguments: kind == "DeclareMathOperator" ? 0 : arguments, fallback: kind == "providecommand"))
            } else if match.range(at: 7).location != NSNotFound {
                let name = source.substring(with: match.range(at: match.range(at: 8).location == NSNotFound ? 9 : 8))
                let argSpec = source.substring(with: match.range(at: 10))
                let arguments = argSpec.filter { $0 == "m" }.count
                let start = NSMaxRange(match.range)
                guard let end = Self.closingBrace(in: source, bodyStart: start) else { continue }
                previousBodyEnd = end + 1
                let body = source.substring(with: NSRange(location: start, length: end - start))
                entries.append(.definition(name: name, replacement: body, arguments: arguments, fallback: false))
            } else if match.range(at: 12).location != NSNotFound {
                let name = source.substring(with: match.range(at: 13))
                let params = source.substring(with: match.range(at: 14)).filter { !$0.isWhitespace }
                let arguments = params.count / 2
                let expected = (0..<arguments).map { "#\($0 + 1)" }.joined()
                guard params == expected else { continue }
                let start = NSMaxRange(match.range)
                guard let end = Self.closingBrace(in: source, bodyStart: start) else { continue }
                previousBodyEnd = end + 1
                let body = source.substring(with: NSRange(location: start, length: end - start))
                entries.append(.definition(name: name, replacement: body, arguments: arguments, fallback: false))
            } else if match.range(at: 16).location != NSNotFound {
                let kind = source.substring(with: match.range(at: 16))
                let suffix: String
                switch kind {
                case "usepackage", "RequirePackage": suffix = "sty"
                case "documentclass", "LoadClass": suffix = "cls"
                default: suffix = "tex"
                }
                for name in source.substring(with: match.range(at: 17)).split(separator: ",") {
                    let path = name.trimmingCharacters(in: .whitespaces)
                    if !path.isEmpty { entries.append(.include(name: path, suffix: suffix)) }
                }
            }
        }
        self.entries = entries
    }

    static func closingBrace(in source: NSString, bodyStart: Int) -> Int? {
        var depth = 1
        var offset = bodyStart
        while offset < source.length {
            switch source.character(at: offset) {
            case 123: depth += 1
            case 125:
                depth -= 1
                if depth == 0 { return offset }
            case 92: offset += 1
            default: break
            }
            offset += 1
        }
        return nil
    }

    static func definitionRanges(in code: String) -> [NSRange] {
        let source = code as NSString
        let whole = NSRange(location: 0, length: source.length)
        var ranges: [NSRange] = []
        var previousEnd = 0
        for match in definitionHeaders.matches(in: code, range: whole) where match.range.location >= previousEnd {
            let braceRange = [1, 2, 3, 4].lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }
            if let braceRange {
                guard var end = closingBrace(in: source, bodyStart: NSMaxRange(braceRange)) else { continue }
                if match.range(at: 3).location != NSNotFound {
                    var second = end + 1
                    while second < source.length && [32, 9, 10, 13].contains(source.character(at: second)) { second += 1 }
                    if second < source.length, source.character(at: second) == 123,
                       let secondEnd = closingBrace(in: source, bodyStart: second + 1) {
                        end = secondEnd
                    }
                }
                previousEnd = end + 1
                ranges.append(NSRange(location: match.range.location, length: previousEnd - match.range.location))
            } else if match.range.length > 2 {
                previousEnd = NSMaxRange(match.range)
                ranges.append(match.range)
            }
        }
        return ranges
    }

    private static func dependencyKey(for name: String, suffix: String, in file: String, files: [String: Self]) -> String? {
        let base = URL(fileURLWithPath: "/", isDirectory: true)
        let path = (name as NSString).pathExtension.isEmpty ? name + "." + suffix : name
        let folder = (file as NSString).deletingLastPathComponent
        let candidates = [(folder as NSString).appendingPathComponent(path), path]
        let keys = candidates.map { candidate in
            String(URL(fileURLWithPath: candidate, relativeTo: base).standardizedFileURL.path.dropFirst())
        }
        return keys.first(where: { files[$0] != nil })
    }

    static func resolveDefinitions(in files: [String: Self], root: String?, active: String) -> [String: PreviewMacroDefinition] {
        var result: [String: PreviewMacroDefinition] = [:]
        var visited = Set<String>()

        func visit(_ file: String) {
            guard let source = files[file], visited.insert(file).inserted else { return }
            for entry in source.entries {
                switch entry {
                case .definition(let name, let replacement, let arguments, let fallback):
                    if !fallback || result[name] == nil {
                        result[name] = PreviewMacroDefinition(replacement: replacement, arguments: arguments)
                    }
                case .include(let name, let suffix):
                    if let dependency = dependencyKey(for: name, suffix: suffix, in: file, files: files) {
                        visit(dependency)
                    }
                }
            }
        }

        if let root, root != active {
            visit(root)
        } else {
            var includers: [String: [String]] = [:]
            for (file, source) in files {
                for case .include(let name, let suffix) in source.entries {
                    if let dependency = dependencyKey(for: name, suffix: suffix, in: file, files: files) {
                        includers[dependency, default: []].append(file)
                    }
                }
            }
            var seen = Set<String>()
            var ancestors: [String] = []
            func findRoots(from child: String) {
                guard seen.insert(child).inserted else { return }
                let parents = (includers[child] ?? []).sorted()
                if parents.isEmpty {
                    if child != active { ancestors.append(child) }
                } else {
                    for parent in parents { findRoots(from: parent) }
                }
            }
            findRoots(from: active)
            for ancestor in ancestors { visit(ancestor) }
            if let root { visit(root) }
        }
        visit(active)
        return result
    }

    static func resolve(in files: [String: Self], root: String?, active: String) -> [String: String] {
        resolveDefinitions(in: files, root: root, active: active).mapValues(\.replacement)
    }
}

struct PreviewFormula: Hashable {
    let expression: String
    let macros: [String: String]
    var scriptArguments: [String: Any] { ["expression": expression, "macros": macros] }

    private static let commands = try! NSRegularExpression(pattern: #"\\\\|\\[A-Za-z@]+"#)

    init(_ expression: String, definitions: [String: String]) {
        self.expression = expression
        var needed: [String: String] = [:]
        if !definitions.isEmpty {
            func includeCommands(in text: String) {
                let input = text as NSString
                for match in Self.commands.matches(in: text, range: NSRange(location: 0, length: input.length)) {
                    let name = input.substring(with: match.range)
                    guard needed[name] == nil, let replacement = definitions[name] else { continue }
                    needed[name] = replacement
                    includeCommands(in: replacement)
                }
            }
            includeCommands(in: expression)
        }
        macros = needed
    }
}

struct PreviewInlineFormula {
    let range: NSRange
    let body: NSRange
    let formula: PreviewFormula
}

enum PreviewMacroInline {
    private static let commandUsage = try! NSRegularExpression(pattern: #"\\\\|\\([A-Za-z@]+)(?![A-Za-z@])"#)
    private static let opaqueCommands = try! NSRegularExpression(
        pattern: #"\\\\|\\(?:label|ref|eqref|autoref|cref|Cref|pageref|cite[a-zA-Z*]*|supercite|autocite|textcite|parencite|nocite|bibliography|addbibresource|input|include|subfile|usepackage|RequirePackage|documentclass|LoadClass|includegraphics|url|href)\b\*?(?:\s*\[[^\]\r\n]*\])*\s*\{"#
    )
    private static let beginMath = try! NSRegularExpression(pattern: #"^\s*\{\s*math\s*\}"#)
    private static let endMath = try! NSRegularExpression(pattern: #"\\end\s*\{\s*math\s*\}"#)
    private static let wrappers = Set(["\\mbox", "\\text", "\\textrm", "\\textsf", "\\texttt", "\\textbf", "\\textit", "\\emph"])

    static func inlineItems(in map: TeXMathMap, definitions: [String: PreviewMacroDefinition], maxLength: Int = 2048) -> [PreviewInlineFormula] {
        let length = map.code.length
        var items: [PreviewInlineFormula] = []
        let raw = map.regions.contains(where: { !$0.isDisplay && $0.closing != nil }) ? definitions.mapValues(\.replacement) : [:]
        for region in map.regions where !region.isDisplay {
            guard let closing = region.closing else { continue }
            let range = NSUnionRange(region.opening, closing)
            guard NSMaxRange(range) <= length else { continue }
            let expression = region.expression(in: map.code).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expression.isEmpty, expression.utf16.count <= maxLength else { continue }
            items.append(PreviewInlineFormula(range: range, body: region.body, formula: PreviewFormula(expression, definitions: raw)))
        }
        let macroItems = macroMatches(in: map, definitions: definitions, maxLength: maxLength)
        if macroItems.isEmpty { return items }
        items.append(contentsOf: macroItems)
        items.sort { $0.range.location < $1.range.location }
        return items
    }

    static func macroMatches(in map: TeXMathMap, definitions: [String: PreviewMacroDefinition], maxLength: Int = 2048) -> [PreviewInlineFormula] {
        guard !definitions.isEmpty else { return [] }
        let (specs, mathDefinitions) = resolvedInlineSpecs(from: definitions)
        guard !specs.isEmpty else { return [] }

        let code = map.code
        let text = code as String
        let excluded = excludedProseRanges(in: map)
        var exclusionIndex = 0
        var minimumLocation = 0
        var items: [PreviewInlineFormula] = []
        let whole = NSRange(location: 0, length: code.length)

        for match in commandUsage.matches(in: text, range: whole) {
            let start = match.range.location
            guard start >= minimumLocation, match.range(at: 1).location != NSNotFound else { continue }
            while exclusionIndex < excluded.count && NSMaxRange(excluded[exclusionIndex]) <= start {
                exclusionIndex += 1
            }
            if exclusionIndex < excluded.count && NSLocationInRange(start, excluded[exclusionIndex]) {
                continue
            }

            let name = "\\" + code.substring(with: match.range(at: 1))
            guard let argCount = specs[name] else { continue }
            var end = NSMaxRange(match.range)
            var expressionEnd = end

            if argCount == 0 {
                if end + 1 < code.length, code.character(at: end) == 123, code.character(at: end + 1) == 125 {
                    end += 2
                } else if end + 1 < code.length, code.character(at: end) == 92, isASCIIWhitespace(code.character(at: end + 1)) {
                    end += 1
                }
            } else {
                var valid = true
                for _ in 0..<argCount {
                    while end < code.length && isASCIIWhitespace(code.character(at: end)) { end += 1 }
                    guard end < code.length, code.character(at: end) == 123,
                          let close = PreviewMacroSource.closingBrace(in: code, bodyStart: end + 1) else {
                        valid = false
                        break
                    }
                    end = close + 1
                }
                guard valid else { continue }
                expressionEnd = end
                if end + 1 < code.length, code.character(at: end) == 92, isASCIIWhitespace(code.character(at: end + 1)) {
                    end += 1
                }
            }

            let range = NSRange(location: start, length: end - start)
            // Keep both endpoints of `body` strictly inside `range` so cursor entry triggers editing.
            let bodyEnd = argCount == 0 && end > expressionEnd ? expressionEnd : end - 1
            let body = NSRange(location: start + 1, length: max(0, bodyEnd - (start + 1)))
            let expression = argCount == 0 ? name : code.substring(with: NSRange(location: start, length: expressionEnd - start))
            guard expression.utf16.count <= maxLength else { continue }
            items.append(PreviewInlineFormula(range: range, body: body, formula: PreviewFormula(expression, definitions: mathDefinitions)))
            minimumLocation = end
        }
        return items
    }

    static func resolvedInlineSpecs(from definitions: [String: PreviewMacroDefinition]) -> (specs: [String: Int], mathDefinitions: [String: String]) {
        var specs: [String: Int] = [:]
        var mathDefinitions = definitions.mapValues(\.replacement)
        for (name, definition) in definitions {
            var visited: Set<String> = [name]
            if let converted = convertToMath(body: definition.replacement, definitions: definitions, visited: &visited) {
                specs[name] = definition.arguments
                mathDefinitions[name] = converted
            }
        }
        return (specs, mathDefinitions)
    }

    static func convertToMath(body: String, definitions: [String: PreviewMacroDefinition], visited: inout Set<String>) -> String? {
        let source = body as NSString
        let length = source.length
        var output = ""
        var textBuffer = ""
        var hasMath = false

        func flushText(final: Bool = false) {
            guard !textBuffer.isEmpty else { return }
            if !textBuffer.allSatisfy(\.isWhitespace) || (hasMath && !output.isEmpty && !final) {
                output += "\\text{\(textBuffer)}"
            }
            textBuffer = ""
        }

        var index = 0
        while index < length {
            let char = source.character(at: index)
            if char == 92 {
                if index + 1 >= length {
                    textBuffer += "\\"
                    index += 1
                    continue
                }
                let next = source.character(at: index + 1)
                if next == 92 || next == 36 {
                    textBuffer += source.substring(with: NSRange(location: index, length: 2))
                    index += 2
                } else if next == 40 {
                    if let close = findClosingParenMath(in: source, from: index + 2) {
                        flushText()
                        output += source.substring(with: NSRange(location: index + 2, length: close - (index + 2)))
                        hasMath = true
                        index = close + 2
                    } else {
                        textBuffer += "\\("
                        index += 2
                    }
                } else if isCommandLetter(next) {
                    var commandEnd = index + 2
                    while commandEnd < length && isCommandLetter(source.character(at: commandEnd)) { commandEnd += 1 }
                    let command = source.substring(with: NSRange(location: index, length: commandEnd - index))
                    if command == "\\xspace" {
                        index = commandEnd
                    } else if command == "\\ensuremath" {
                        var brace = commandEnd
                        while brace < length && isASCIIWhitespace(source.character(at: brace)) { brace += 1 }
                        if brace < length, source.character(at: brace) == 123,
                           let close = PreviewMacroSource.closingBrace(in: source, bodyStart: brace + 1) {
                            flushText()
                            output += source.substring(with: NSRange(location: brace + 1, length: close - (brace + 1)))
                            hasMath = true
                            index = close + 1
                        } else {
                            textBuffer += command
                            index = commandEnd
                        }
                    } else if command == "\\begin",
                              let open = beginMath.firstMatch(in: body, range: NSRange(location: commandEnd, length: length - commandEnd)),
                              let close = endMath.firstMatch(in: body, range: NSRange(location: NSMaxRange(open.range), length: length - NSMaxRange(open.range))) {
                        let innerStart = NSMaxRange(open.range)
                        flushText()
                        output += source.substring(with: NSRange(location: innerStart, length: close.range.location - innerStart))
                        hasMath = true
                        index = NSMaxRange(close.range)
                    } else if wrappers.contains(command) {
                        var brace = commandEnd
                        while brace < length && isASCIIWhitespace(source.character(at: brace)) { brace += 1 }
                        if brace < length, source.character(at: brace) == 123,
                           let close = PreviewMacroSource.closingBrace(in: source, bodyStart: brace + 1) {
                            let argument = source.substring(with: NSRange(location: brace + 1, length: close - (brace + 1)))
                            if let converted = convertToMath(body: argument, definitions: definitions, visited: &visited) {
                                flushText()
                                output += converted
                                hasMath = true
                            } else {
                                textBuffer += source.substring(with: NSRange(location: index, length: close + 1 - index))
                            }
                            index = close + 1
                        } else {
                            textBuffer += command
                            index = commandEnd
                        }
                    } else if let target = definitions[command], target.arguments == 0, !visited.contains(command) {
                        visited.insert(command)
                        let converted = convertToMath(body: target.replacement, definitions: definitions, visited: &visited)
                        visited.remove(command)
                        if let converted {
                            flushText()
                            output += converted
                            hasMath = true
                            index = commandEnd
                            if index + 1 < length, source.character(at: index) == 123, source.character(at: index + 1) == 125 {
                                index += 2
                            }
                        } else {
                            textBuffer += command
                            index = commandEnd
                        }
                    } else {
                        textBuffer += command
                        index = commandEnd
                    }
                } else {
                    textBuffer += source.substring(with: NSRange(location: index, length: 2))
                    index += 2
                }
            } else if char == 36 {
                if index + 1 < length && source.character(at: index + 1) == 36 {
                    textBuffer += "$$"
                    index += 2
                } else if let close = findUnescapedDollar(in: source, from: index + 1) {
                    flushText()
                    output += source.substring(with: NSRange(location: index + 1, length: close - (index + 1)))
                    hasMath = true
                    index = close + 1
                } else {
                    textBuffer += "$"
                    index += 1
                }
            } else if char == 123, index + 1 < length, source.character(at: index + 1) == 125 {
                index += 2
            } else {
                var end = index + 1
                while end < length {
                    let next = source.character(at: end)
                    if next == 92 || next == 36 || next == 123 { break }
                    end += 1
                }
                textBuffer += source.substring(with: NSRange(location: index, length: end - index))
                index = end
            }
        }

        guard hasMath else { return nil }
        flushText(final: true)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func excludedProseRanges(in map: TeXMathMap) -> [NSRange] {
        let code = map.code
        let text = code as String
        var ranges = PreviewMacroSource.definitionRanges(in: text)
        for region in map.regions {
            let end = region.closing.map(NSMaxRange) ?? code.length
            ranges.append(NSRange(location: region.opening.location, length: end - region.opening.location))
        }
        var opaqueEnd = 0
        for match in opaqueCommands.matches(in: text, range: NSRange(location: 0, length: code.length))
            where match.range.location >= opaqueEnd && match.range.length > 2 {
            guard let close = PreviewMacroSource.closingBrace(in: code, bodyStart: NSMaxRange(match.range)) else { continue }
            opaqueEnd = close + 1
            ranges.append(NSRange(location: match.range.location, length: opaqueEnd - match.range.location))
        }
        guard !ranges.isEmpty else { return [] }
        ranges.sort { $0.location < $1.location }
        var merged: [NSRange] = [ranges[0]]
        for range in ranges.dropFirst() {
            if range.location <= NSMaxRange(merged[merged.count - 1]) {
                merged[merged.count - 1] = NSUnionRange(merged[merged.count - 1], range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func findUnescapedDollar(in source: NSString, from start: Int) -> Int? {
        var offset = start
        while offset < source.length {
            switch source.character(at: offset) {
            case 92: offset += 2
            case 36: return offset
            default: offset += 1
            }
        }
        return nil
    }

    private static func findClosingParenMath(in source: NSString, from start: Int) -> Int? {
        var offset = start
        while offset < source.length {
            if source.character(at: offset) == 92 {
                if offset + 1 < source.length && source.character(at: offset + 1) == 41 { return offset }
                offset += 2
            } else {
                offset += 1
            }
        }
        return nil
    }

    private static func isCommandLetter(_ char: unichar) -> Bool {
        (char >= 65 && char <= 90) || (char >= 97 && char <= 122) || char == 64
    }

    private static func isASCIIWhitespace(_ char: unichar) -> Bool {
        char == 32 || char == 9 || char == 10 || char == 13
    }
}
