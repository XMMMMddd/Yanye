import Foundation

struct ManuscriptHeading: Identifiable {
    enum Level: Int {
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
    struct Component: Hashable {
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
            if heading.level != .abstract { ancestors.append(index) }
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
        pattern: #"\\\\|\\%|%[^\r\n]*|\\(?:begin|end)\{(?:abstract|document)\}|\\(?:part|chapter|section|subsection|subsubsection|paragraph|subparagraph)\*?(?:\[[^\]]*\])?\s*\{"#
    )
    private static let markup = try! NSRegularExpression(
        pattern: #"\\(?:documentclass|usepackage|label|ref|eqref|cite\w*|begin|end)\*?(?:\[[^\]]*\])?\{[^{}]*\}|\\[a-zA-Z@]+\*?|\\[^\s]|\$[^$]*\$"#
    )

    init(_ text: String, countWords: Bool = true) {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        var headings: [ManuscriptHeading] = []
        var bodyStart: Int?
        var bodyEnd = source.length
        var comments: [NSRange] = []
        Self.tokens.enumerateMatches(in: text, range: whole) { match, _, _ in
            guard let range = match?.range else { return }
            let token = source.substring(with: range)
            switch token {
            case _ where token.hasPrefix("%"): comments.append(range)
            case "\\begin{document}": bodyStart = NSMaxRange(range)
            case "\\end{document}": bodyEnd = range.location
            case "\\begin{abstract}":
                let body = NSRange(location: NSMaxRange(range), length: source.length - NSMaxRange(range))
                let first = source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: body)
                headings.append(ManuscriptHeading(title: "摘要", level: .abstract, offset: range.location, contentRange: first))
            case "\\end{abstract}": break
            case "\\\\", "\\%": break
            default:
                let command = String(token.dropFirst().prefix { $0.isLetter })
                guard let level = ManuscriptHeading.Level(command: command),
                      let content = Self.bracedRange(in: source, start: NSMaxRange(range)) else { return }
                let title = source.substring(with: content)
                    .replacingOccurrences(of: #"\\[A-Za-z]+|[{}]"#, with: "", options: .regularExpression)
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !title.isEmpty else { return }
                headings.append(ManuscriptHeading(title: title, level: level, offset: range.location, contentRange: content))
            }
        }
        self.headings = headings
        outline = ManuscriptOutline(headings)
        guard countWords else {
            words = 0
            return
        }
        let content = NSMutableString(string: text)
        for comment in comments.reversed() {
            content.replaceCharacters(in: comment, with: String(repeating: " ", count: comment.length))
        }
        let start = bodyStart ?? 0
        let body = content.substring(with: NSRange(location: start, length: max(0, bodyEnd - start)))
        let cleaned = Self.markup.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: (body as NSString).length), withTemplate: " ")
        var count = 0
        cleaned.enumerateSubstrings(in: cleaned.startIndex..<cleaned.endIndex, options: [.byWords, .localized]) { _, _, _, _ in
            count += 1
        }
        words = count
    }

    private static func bracedRange(in source: NSString, start: Int) -> NSRange? {
        var depth = 1
        var index = start
        while index < source.length {
            switch source.character(at: index) {
            case 92: index += 1
            case 123: depth += 1
            case 125:
                depth -= 1
                if depth == 0 {
                    return NSRange(location: start, length: index - start)
                }
            default: break
            }
            index += 1
        }
        return nil
    }
}
