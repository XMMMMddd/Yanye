import Foundation

enum TeXStructure {
    struct Diagnostic: Equatable, Identifiable {
        let offset: Int
        let length: Int
        let message: String
        var id: Int { offset }
    }

    private static let ignored = try! NSRegularExpression(
        pattern: #"(?s)\\\\|\\%|%[^\r\n]*|\\verb\*?([^\sA-Za-z]).*?\1|\\begin\{(verbatim\*?|Verbatim|lstlisting|minted|comment)\}.*?(?:\\end\{\2\}|$)"#
    )
    private static let comments = try! NSRegularExpression(pattern: #"\\\\|\\%|(%[^\r\n]*)"#)
    private static let structure = try! NSRegularExpression(
        pattern: #"\\\\|\\[{}]|\\(begin|end)\s*\{([^{}\r\n]+)\}|[{}]"#
    )

    private static let documentClass = try! NSRegularExpression(
        pattern: #"\\documentclass(?:\s*\[[^\]\r\n]*\])?\s*\{"#
    )
    private static let includeCommands = try! NSRegularExpression(
        pattern: #"\\(input|include|subfile)\s*\{([^{}\r\n]+)\}"#
    )

    static func hasComment(_ line: String) -> Bool {
        comments.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length))
            .contains { $0.range(at: 1).location != NSNotFound }
    }

    static func hasDocumentClass(in text: String) -> Bool {
        // \documentclass must appear in the preamble; capping large files avoids scanning huge tables.
        let sample = text.utf8.count > 131_072 ? String(text.prefix(65_536)) : text
        let input = code(in: sample)
        return documentClass.firstMatch(in: input, range: NSRange(location: 0, length: (input as NSString).length)) != nil
    }

    static func includedTeXTargets(in text: String) -> [String] {
        let input = code(in: text)
        let source = input as NSString
        return includeCommands.matches(in: input, range: NSRange(location: 0, length: source.length)).compactMap { match in
            guard match.range(at: 2).location != NSNotFound else { return nil }
            let target = source.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            return target.isEmpty ? nil : target
        }
    }

    static func code(in text: String) -> String {
        maskedSource(text).code
    }

    static func isEscaped(in source: NSString, at offset: Int) -> Bool {
        var start = offset
        while start > 0, source.character(at: start - 1) == 92 { start -= 1 }
        return (offset - start) % 2 == 1
    }

    static func controlWordStart(in source: NSString, endingAt offset: Int) -> Int? {
        var start = offset
        while start > 0, isControlWordLetter(source.character(at: start - 1)) { start -= 1 }
        guard start > 0, start < offset, source.character(at: start - 1) == 92,
              !isEscaped(in: source, at: start - 1) else { return nil }
        return start - 1
    }

    static func protectsLiteralInput(_ key: String, in source: NSString, at offset: Int) -> Bool {
        if key == "\\" { return true }
        if offset > 0, source.character(at: offset - 1) == 92, isEscaped(in: source, at: offset) { return true }
        guard let first = key.utf16.first, isControlWordLetter(first) else { return false }
        return controlWordStart(in: source, endingAt: offset) != nil
    }

    private static func isControlWordLetter(_ character: unichar) -> Bool {
        character == 64 || UnicodeScalar(character).map(CharacterSet.letters.contains) == true
    }

    static func maskedSource(_ text: String) -> (code: String, ignoredRanges: [NSRange]) {
        let input = NSMutableString(string: text)
        var ranges: [NSRange] = []
        for match in ignored.matches(in: text, range: NSRange(location: 0, length: input.length)).reversed() {
            let token = input.substring(with: match.range)
            if token.hasPrefix("%") || token.hasPrefix("\\verb") || token.hasPrefix("\\begin") {
                ranges.append(match.range)
                let masked = token.utf16.map { [10, 13].contains($0) ? $0 : 32 }
                input.replaceCharacters(in: match.range, with: String(decoding: masked, as: UTF16.self))
            }
        }
        return (input as String, ranges)
    }

    static func unclosedEnvironment(in text: String) -> String? {
        let input = code(in: text)
        let source = input as NSString
        var stack: [String] = []
        for match in structure.matches(in: input, range: NSRange(location: 0, length: source.length))
            where match.range(at: 1).location != NSNotFound {
            let name = source.substring(with: match.range(at: 2))
            if source.substring(with: match.range(at: 1)) == "begin" {
                stack.append(name)
            } else if let index = stack.lastIndex(of: name) {
                stack.removeSubrange(index...)
            }
        }
        return stack.last
    }

    static func diagnostics(in text: String) -> [Diagnostic] {
        let input = code(in: text)
        let source = input as NSString
        let range = NSRange(location: 0, length: source.length)
        var braces: [Int] = []
        var environments: [(name: String, range: NSRange)] = []
        var issues: [Diagnostic] = []
        for match in structure.matches(in: input, range: range) {
            if match.range.length == 1 {
                let char = source.character(at: match.range.location)
                if char == 123 {
                    braces.append(match.range.location)
                } else if char == 125, braces.popLast() == nil {
                    issues.append(Diagnostic(offset: match.range.location, length: 1, message: "这个右花括号缺少配对的 {"))
                }
                continue
            }
            guard match.range(at: 1).location != NSNotFound else { continue }
            let name = source.substring(with: match.range(at: 2))
            if source.character(at: match.range(at: 1).location) == 98 {
                environments.append((name, match.range))
            } else if let expected = environments.last {
                if expected.name == name {
                    environments.removeLast()
                } else {
                    issues.append(Diagnostic(offset: match.range.location, length: match.range.length,
                                             message: "环境应以 \\end{\(expected.name)} 结束"))
                    if let matching = environments.lastIndex(where: { $0.name == name }) {
                        environments.removeSubrange(matching...)
                    } else {
                        environments.removeLast()
                    }
                }
            }
            // An isolated \end may close an environment opened in a different project file.
        }
        if let offset = braces.last {
            issues.append(Diagnostic(offset: offset, length: 1, message: "这个左花括号缺少配对的 }"))
        }
        if let document = environments.first(where: { $0.name == "document" }) {
            let opening = environments.last ?? document
            issues.append(Diagnostic(offset: opening.range.location, length: opening.range.length,
                                     message: "环境缺少 \\end{\(opening.name)}"))
        }
        return Array(issues.sorted { $0.offset < $1.offset }.prefix(50))
    }
}
