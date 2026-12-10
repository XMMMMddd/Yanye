import Foundation

/// Normalizes the model's insertable derivation before it reaches the preview or source buffer.
enum AIWritingMathLayout {
    private static let mathToken = try! NSRegularExpression(pattern:
        #"\\(?:m?left|m?right)(?![A-Za-z])\s*(?:\\[A-Za-z]+|\\.|.)|\\(?:[A-Za-z]+|.)|[{}\[\]()&=<>%$]"#)
    private static let inlineLimit = 90

    static func format(_ fragment: String, supportsAligned: Bool, adjacentFormula: String? = nil) throws -> String {
        let text = fragment.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let map = TeXMathMap(text)
        let source = text as NSString
        if map.regions.isEmpty,
           text.range(of: #"\\(?:frac|sqrt|int|sum|lim|log|exp|lambda|theta|quad|to)\b|\^\{|_\{"#, options: .regularExpression) != nil {
            guard text.range(of: #"\p{Han}|\b[A-Za-z]{3,}\s+[A-Za-z]{3,}\b"#, options: .regularExpression) == nil else {
                throw AIWritingError.invalidReply
            }
            return display(text, punctuation: "", supportsAligned: supportsAligned)
        }

        var result = ""
        var offset = 0
        let repeatedEquation: [String] = adjacentFormula.map { formula in
            let map = TeXMathMap(formula)
            let body = map.regions.first.map { (formula as NSString).substring(with: $0.body) } ?? formula
            return equalsParts(in: body)
        } ?? []
        for region in map.regions {
            guard let closing = region.closing, ["$", "\\(", "$$", "\\["].contains(region.delimiter) else { continue }
            let body = displayBody(source.substring(with: region.body))
            guard !body.isEmpty else { continue }
            let end = NSMaxRange(closing)
            let preceding = source.substring(with: NSRange(location: offset, length: region.opening.location - offset))
            let trailing = source.substring(from: end)
            let startsFragment = region.opening.location == 0
            let isOnlyFormula = startsFragment && trailing.allSatisfy { $0.isWhitespace || ",，。.;；".contains($0) }
            let isLeadingEquation = startsFragment && trailing.drop(while: { $0 == " " || $0 == "\t" }).first
                .map { ",，。.;；".contains($0) } == true && !equalsOffsets(in: body).isEmpty
            guard region.isDisplay || isOnlyFormula || isLeadingEquation || body.utf16.count > inlineLimit else { continue }
            result += preceding
            if let last = result.last, !last.isNewline { result += "\n" }
            let suffix = trailing.drop(while: { $0 == " " || $0 == "\t" })
            var punctuation = ""
            if let first = suffix.first, let mark = ["，": ",", "。": ".", "；": ";", ",": ",", ".": ".", ";": ";"][first] {
                punctuation = mark
                offset = end + trailing.utf16.count - suffix.utf16.count + first.utf16.count
            } else {
                offset = end
            }
            result += display(body, punctuation: punctuation, supportsAligned: supportsAligned,
                              repeatedEquation: startsFragment ? repeatedEquation : [])
            // Preserve existing paragraph breaks. After a promoted equation, begin the prose on a new source line.
            let remainder = source.substring(from: offset)
            let next = remainder.drop(while: { $0 == " " || $0 == "\t" })
            if let first = next.first, !first.isNewline {
                result += "\n"
                offset += remainder.utf16.count - next.utf16.count
            }
        }
        return offset == 0 ? text : result + source.substring(from: offset)
    }

    private static func display(_ body: String, punctuation: String, supportsAligned: Bool, repeatedEquation: [String] = []) -> String {
        let lines = body.components(separatedBy: .newlines)
        let parts = lines.count == 1 && body.utf16.count > inlineLimit ? equalsParts(in: body) : []
        if parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }) {
            var sides = Array(parts.dropFirst())
            if repeatedEquation.count == 2,
               zip(parts.prefix(2), repeatedEquation).allSatisfy({ pair in
                   pair.0.replacingOccurrences(of: #"[\s.,]+$"#, with: "", options: .regularExpression)
                       == pair.1.replacingOccurrences(of: #"[\s.,]+$"#, with: "", options: .regularExpression)
               }) { sides.removeFirst() }
            let rows = sides.enumerated().map { index, side in
                let left = index == 0 ? parts[0] : ""
                if supportsAligned { return "    \(left.isEmpty ? "" : left + " ")&= \(side)" }
                let lhs = left.isEmpty ? "" : "\\displaystyle \(left) "
                return "    \(lhs)& \\displaystyle {}= \(side)"
            }
            let environment = supportsAligned ? "aligned" : "array"
            let columns = supportsAligned ? "" : "{rl}"
            if sides.count == 1 { return "\\[\n\(parts[0]) = \(sides[0])\(punctuation)\n\\]" }
            return "\\[\n  \\begin{\(environment)}\(columns)\n" + rows.joined(separator: " \\\\\n") + punctuation
                + "\n  \\end{\(environment)}\n\\]"
        }
        // A trailing TeX comment would swallow punctuation appended on the same line.
        let ending = punctuation.isEmpty || body.range(of: #"(?<!\\)%[^\r\n]*$"#, options: .regularExpression) == nil
            ? punctuation : "\n" + punctuation
        return "\\[\n" + body + ending + "\n\\]"
    }

    private static func equalsParts(in body: String) -> [String] {
        let offsets = equalsOffsets(in: body)
        guard !offsets.isEmpty else { return [] }
        let source = body as NSString
        let ends = offsets + [source.length]
        let starts = [0] + offsets.map { $0 + 1 }
        return zip(starts, ends).map { lower, upper in
            source.substring(with: NSRange(location: lower, length: upper - lower))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func displayBody(_ source: String) -> String {
        // Remove padding on the delimiter lines without stripping indentation
        // from the first row of an existing aligned environment.
        let lines = source.components(separatedBy: "\n")
        let content = lines.drop(while: { $0.allSatisfy(\.isWhitespace) }).reversed()
            .drop(while: { $0.allSatisfy(\.isWhitespace) }).reversed()
        if content.count == 1, let line = content.first { return line.trimmingCharacters(in: .whitespaces) }
        return content.joined(separator: "\n")
    }

    private static func equalsOffsets(in body: String) -> [Int] {
        let source = body as NSString
        var groups = [String]()
        var offsets = [Int]()
        for match in mathToken.matches(in: body, range: NSRange(location: 0, length: source.length)) {
            let token = source.substring(with: match.range)
            let command = token.hasPrefix("\\") ? token.dropFirst().prefix(while: \.isLetter) : ""
            if command == "left" || command == "mleft" {
                groups.append("right")
            } else if command == "right" || command == "mright" {
                guard groups.popLast() == "right" else { return [] }
            } else if let closer = ["(": ")", "[": "]", "{": "}"][token] {
                groups.append(closer)
            } else if [")", "]", "}"].contains(token) {
                guard groups.popLast() == token else { return [] }
            } else if ["\\begin", "\\end", "\\\\", "&", "%", "$"].contains(token) {
                return []
            } else if groups.isEmpty, ["<", ">", "\\le", "\\ge", "\\leq", "\\geq", "\\neq", "\\ne", "\\equiv", "\\approx"].contains(token) {
                return []
            } else if groups.isEmpty, token == "=" {
                let index = match.range.location
                if index > 0, [58, 61].contains(source.character(at: index - 1)) { return [] }
                offsets.append(index)
            }
        }
        return groups.isEmpty ? offsets : []
    }
}
