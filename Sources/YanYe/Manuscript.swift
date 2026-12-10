import Foundation

struct ManuscriptHeading: Identifiable {
    enum Level: Int, Codable {
        case abstract, part, chapter, section, subsection, subsubsection, paragraph, subparagraph

        init?(command: String) {
            switch command {
            case "part": self = .part
            case "chapter": self = .chapter
            case "section": self = .section
            case "subsection": self = .subsection
            case "subsubsection": self = .subsubsection
            case "paragraph": self = .paragraph
            case "subparagraph": self = .subparagraph
            default: return nil
            }
        }
    }

    let title: String
    let level: Level
    let offset: Int
    let contentRange: NSRange
    var id: Int { offset }
}

struct ManuscriptOutline {
    struct Component: Hashable, Codable {
        let level: ManuscriptHeading.Level
        let title: String
        var occurrence = 0
    }

    typealias Key = [Component]

    struct Row: Identifiable {
        let heading: ManuscriptHeading
        let id: Key
        let index: Int
        var end: Int

        var depth: Int { id.count - 1 }
        var hasChildren: Bool { end > index + 1 }
    }

    let rows: [Row]

    init(_ headings: [ManuscriptHeading]) {
        var rows: [Row] = []
        var ancestors: [Int] = []
        var occurrences: [Key: Int] = [:]
        for (index, heading) in headings.enumerated() {
            while let last = ancestors.last, rows[last].heading.level.rawValue >= heading.level.rawValue {
                rows[last].end = index
                ancestors.removeLast()
            }
            let parent = ancestors.last.map { rows[$0].id } ?? []
            let component = Component(level: heading.level, title: heading.title)
            let base = parent + [component]
            let occurrence = occurrences[base, default: 0]
            occurrences[base] = occurrence + 1
            let key = parent + [Component(level: heading.level, title: heading.title, occurrence: occurrence)]
            rows.append(Row(heading: heading, id: key, index: index, end: index + 1))
            ancestors.append(index)
        }
        for branch in ancestors { rows[branch].end = rows.count }
        self.rows = rows
    }

    func visibleRows(collapsed: Set<Key>) -> [Row] {
        var result: [Row] = []
        var index = 0
        while index < rows.count {
            let row = rows[index]
            result.append(row)
            index = collapsed.contains(row.id) ? row.end : index + 1
        }
        return result
    }
}

struct Manuscript {
    let headings: [ManuscriptHeading]
    let outline: ManuscriptOutline
    let words: Int

    private static let tokens = try! NSRegularExpression(
        pattern: #"\\\\|\\(begin|end)\s*\{(abstract|document)\}|\\(part|chapter|section|subsection|subsubsection|paragraph|subparagraph)\*?\s*(?:\[[^\]]*\]\s*)?\{"#
    )
    private static let markup = try! NSRegularExpression(
        pattern: #"\\(?:documentclass|usepackage|label|ref|eqref|cite\w*|begin|end)\*?(?:\[[^\]]*\])?\{[^{}]*\}|\\[a-zA-Z@]+\*?|\\[^\s]|\$[^$]*\$"#
    )

    init(_ text: String, countWords: Bool = true) {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        let (code, ignoredRanges) = TeXStructure.maskedSource(text)
        let masked = code as NSString
        var definitions = PreviewMacroSource.definitionRanges(in: code).makeIterator()
        var definition = definitions.next()
        var headings: [ManuscriptHeading] = []
        var bodyStart: Int?
        var bodyEnd: Int?
        var titleEnd = 0
        Self.tokens.enumerateMatches(in: code, range: whole) { match, _, _ in
            guard let match, match.range.location >= titleEnd else { return }
            let offset = match.range.location
            while let range = definition, NSMaxRange(range) <= offset { definition = definitions.next() }
            if let definition, NSLocationInRange(offset, definition) { return }

            if match.range(at: 1).location != NSNotFound {
                let opening = masked.substring(with: match.range(at: 1)) == "begin"
                let environment = masked.substring(with: match.range(at: 2))
                if environment == "document" {
                    if opening, bodyStart == nil {
                        bodyStart = NSMaxRange(match.range)
                        bodyEnd = nil
                    } else if !opening, bodyEnd == nil {
                        bodyEnd = offset
                    }
                } else if opening {
                    let start = NSMaxRange(match.range)
                    let body = NSRange(location: start, length: source.length - start)
                    let first = source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: body)
                    headings.append(ManuscriptHeading(title: "摘要", level: .abstract, offset: offset, contentRange: first))
                }
                return
            }

            let command = match.range(at: 3)
            let start = NSMaxRange(match.range)
            guard command.location != NSNotFound,
                  let level = ManuscriptHeading.Level(command: masked.substring(with: command)),
                  let end = PreviewMacroSource.closingBrace(in: masked, bodyStart: start) else { return }
            titleEnd = end + 1
            let content = NSRange(location: start, length: end - start)
            let title = masked.substring(with: content)
                .replacingOccurrences(of: #"\\[A-Za-z]+|[{}]"#, with: "", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !title.isEmpty else { return }
            headings.append(ManuscriptHeading(title: title, level: level, offset: offset, contentRange: content))
        }
        let start = bodyStart ?? 0
        let end = bodyEnd ?? source.length
        self.headings = headings.filter { $0.offset >= start && $0.offset < end }
        outline = ManuscriptOutline(self.headings.filter {
            [.section, .subsection, .subsubsection].contains($0.level)
        })
        guard countWords else {
            words = 0
            return
        }
        let content = NSMutableString(string: text)
        for comment in ignoredRanges where source.character(at: comment.location) == 37 {
            content.replaceCharacters(in: comment, with: String(repeating: " ", count: comment.length))
        }
        let body = content.substring(with: NSRange(location: start, length: end - start))
        let cleaned = Self.markup.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length), withTemplate: " ")
        var count = 0
        cleaned.enumerateSubstrings(in: cleaned.startIndex..<cleaned.endIndex, options: [.byWords, .localized]) { _, _, _, _ in
            count += 1
        }
        words = count
    }
}
