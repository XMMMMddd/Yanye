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

    static func hasComment(_ line: String) -> Bool {
        comments.matches(in: line, range: NSRange(location: 0, length: (line as NSString).length))
            .contains { $0.range(at: 1).location != NSNotFound }
    }

    static func code(in text: String) -> String {
        maskedSource(text).code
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
            let token = source.substring(with: match.range)
            if token == "{" { braces.append(match.range.location) }
            if token == "}", braces.popLast() == nil {
                issues.append(Diagnostic(offset: match.range.location, length: 1, message: "这个右花括号缺少配对的 {"))
            }
            guard match.range(at: 1).location != NSNotFound else { continue }
            let name = source.substring(with: match.range(at: 2))
            if token.hasPrefix("\\begin") {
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
