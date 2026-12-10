import PDFKit

/// Aligns the source around a caret with the text layer of nearby PDF pages.
/// TeX that renders as a unit (inline math, references and citations) occupies
/// one source span; its PDF range is bounded by the surrounding text.
struct PDFSyncText {
    struct Token {
        let range: NSRange
        let value: String?
        let body: NSRange?
        let display: Bool

        init(range: NSRange, value: String?, body: NSRange? = nil, display: Bool = false) {
            self.range = range
            self.value = value
            self.body = body
            self.display = display
        }

        var weight: Int {
            value?.first?.isPunctuation == true ? 1 : 3
        }
    }

    struct Match {
        let range: NSRange
        let score: Int
    }

    struct SourceMatch {
        let caret: Int
        let range: NSRange
    }

    private static let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted

    struct PageText {
        let text: NSString
        fileprivate let tokens: [Token]

        init(_ text: String) {
            self.text = text as NSString
            tokens = PDFSyncText.words(in: text, range: NSRange(location: 0, length: self.text.length))
        }

        private init(text: NSString, tokens: [Token]) {
            self.text = text
            self.tokens = tokens
        }

        fileprivate func around(_ offset: Int) -> PageText? {
            guard (0..<text.length).contains(offset), !tokens.isEmpty else { return nil }
            let closest = tokens.firstIndex { NSMaxRange($0.range) > offset } ?? tokens.count - 1
            return PageText(text: text, tokens: Array(tokens[max(0, closest - 64)..<min(tokens.count, closest + 65)]))
        }
    }

    struct ReverseQuery {
        private let page: PageText
        private let previous: PageText?
        private let next: PageText?
        private let character: Int
        private let clicked: Token?
        private static let makeTitle = try! NSRegularExpression(pattern: #"\\\\|\\(maketitle)(?![A-Za-z@])"#)
        private static let titleFields = try! NSRegularExpression(
            pattern: #"\\\\|\\(title|author|date)(?:\s*\[[^\]\r\n]*\])?\s*\{"#
        )
        private static let landscapeEnvironment = try! NSRegularExpression(
            pattern: #"\\\\|\\(begin|end)\s*\{landscape\}"#
        )

        init?(page: PageText, character: Int, previous: PageText? = nil, next: PageText? = nil) {
            guard let nearby = page.around(character) else { return nil }
            self.page = nearby
            self.previous = nearby.tokens.first?.range == page.tokens.first?.range ? previous : nil
            self.next = nearby.tokens.last?.range == page.tokens.last?.range ? next : nil
            self.character = character
            clicked = nearby.tokens.first { NSLocationInRange(character, $0.range) }
        }

        init?(page: PageText, clickedAt point: CGPoint, on pdfPage: PDFPage,
              previous: PageText? = nil, next: PageText? = nil) {
            // A selection reports indices in page.string. PDFKit's character hit index
            // can use different offsets when the text layer inserts spaces or line breaks.
            func hit(in selection: PDFSelection?) -> Int? {
                guard let selection else { return nil }
                var closest: (index: Int, distance: CGFloat)?
                for index in 0..<selection.numberOfTextRanges(on: pdfPage) {
                    let range = selection.range(at: index, on: pdfPage)
                    guard range.location != NSNotFound, NSMaxRange(range) <= page.text.length else { continue }
                    var offset = range.location
                    while offset < NSMaxRange(range) {
                        let glyph = page.text.rangeOfComposedCharacterSequence(at: offset)
                        if let bounds = pdfPage.selection(for: glyph)?.bounds(for: pdfPage), !bounds.isEmpty,
                           bounds.insetBy(dx: -0.5, dy: -1).contains(point) {
                            let distance = hypot(bounds.midX - point.x, bounds.midY - point.y)
                            if distance < (closest?.distance ?? .infinity) { closest = (glyph.location, distance) }
                        }
                        offset = NSMaxRange(glyph)
                    }
                }
                return closest?.index
            }
            guard let character = hit(in: pdfPage.selectionForWord(at: point))
                ?? hit(in: pdfPage.selectionForLine(at: point)) else { return nil }
            self.init(page: page, character: character, previous: previous, next: next)
        }

        func match(near line: NSRange, math: TeXMathMap, macros: [String: String]) -> SourceMatch? {
            let text = math.code
            let code = text as String
            if Self.makeTitle.matches(in: code, range: line).contains(where: { $0.range(at: 1).location != NSNotFound }) {
                // SyncTeX points to \maketitle, which typesets arguments declared earlier in the file.
                let declarations = NSRange(location: 0, length: line.location)
                var fields: [String: NSRange] = [:]
                for match in Self.titleFields.matches(in: code, range: declarations) {
                    let command = match.range(at: 1)
                    guard command.location != NSNotFound else { continue }
                    let opening = NSMaxRange(match.range) - 1
                    let end = PDFSyncText.argumentEnd(in: text, from: opening, limit: line.location)
                    guard end > opening + 1 else { continue }
                    fields[text.substring(with: command)] = NSRange(location: opening + 1, length: end - opening - 2)
                }
                let tokens = ["title", "author", "date"].compactMap { fields[$0] }.flatMap {
                    PDFSyncText.sourceWords(in: text, range: $0, math: math, macros: macros)
                }
                if let match = bestMatch(in: tokens, near: declarations, candidates: declarations, text: text) {
                    return match
                }
            }
            if let landscape = Self.landscapeBody(at: line, in: text) {
                // The rotated output box can make SyncTeX report the environment's closing line for the whole page.
                let tokens = PDFSyncText.sourceWords(in: text, range: landscape, math: math, macros: macros)
                return bestMatch(in: tokens, near: line, candidates: landscape, text: text, requiresLiteral: true)
            }
            let lines = Self.nearbyLines(line, in: text)
            let context = Self.nearbyLines(lines, in: text, count: 4)
            let tokens = PDFSyncText.sourceWords(in: text, range: context, math: math, macros: macros)
            return bestMatch(in: tokens, near: line, candidates: lines, text: text)
        }

        static func closesLandscape(_ line: String) -> Bool {
            guard line.contains("landscape") else { return false }
            let code = TeXStructure.code(in: line) as NSString
            return landscapeEnd(at: NSRange(location: 0, length: code.length), in: code) != nil
        }

        private static func landscapeEnd(at line: NSRange, in text: NSString) -> NSTextCheckingResult? {
            guard text.substring(with: line).contains("landscape") else { return nil }
            return landscapeEnvironment.matches(in: text as String, range: line).first {
                $0.range(at: 1).location != NSNotFound && text.substring(with: $0.range(at: 1)) == "end"
            }
        }

        private static func landscapeBody(at line: NSRange, in text: NSString) -> NSRange? {
            guard let end = landscapeEnd(at: line, in: text) else { return nil }
            let before = NSRange(location: 0, length: end.range.location)
            guard let begin = landscapeEnvironment.matches(in: text as String, range: before).last(where: {
                $0.range(at: 1).location != NSNotFound
            }), text.substring(with: begin.range(at: 1)) == "begin" else { return nil }
            let start = NSMaxRange(begin.range)
            return NSRange(location: start, length: end.range.location - start)
        }

        private func bestMatch(in tokens: [Token], near line: NSRange, candidates: NSRange, text: NSString,
                               requiresLiteral: Bool = false) -> SourceMatch? {
            var matches: [(token: Token, formulaWord: Token?, score: Int)] = []
            for index in tokens.indices {
                let token = tokens[index]
                guard !token.display, NSIntersectionRange(token.range, candidates).length > 0,
                      token.value == nil || token.value == clicked?.value else { continue }
                let formulaWord = token.body.flatMap { word(in: $0, text: text) }
                if requiresLiteral, token.value == nil, formulaWord == nil { continue }
                let literal = formulaWord?.value.flatMap { $0.contains(where: \.isNumber) ? $0 : nil }
                let query = PDFSyncText(words: tokens, focus: index, literal: literal)
                guard let evidence = query.matches(on: page, previous: previous, next: next, containing: character)
                    .map(\.score).max() else { continue }
                let onLine = NSIntersectionRange(line, token.range).length > 0
                // SyncTeX gives the locality. Crossing its line requires stronger text evidence.
                let minimum = onLine ? (token.value == nil ? 6 : 2) : 12
                guard evidence >= minimum else { continue }
                matches.append((token, formulaWord, evidence + (onLine ? 2 : 0)))
            }
            // Repeated anchors can make an inferred span cover neighboring prose.
            // Prefer candidates that actually contain the clicked word or number.
            let exact = matches.filter { $0.token.value != nil || $0.formulaWord != nil }
            let ranked = (exact.isEmpty ? matches : exact).sorted { $0.score > $1.score }
            guard let best = ranked.first,
                  ranked.dropFirst().first.map({ best.score - $0.score >= 2 }) ?? true else { return nil }
            if let body = best.token.body {
                if let word = best.formulaWord {
                    return SourceMatch(caret: word.range.location, range: word.range)
                }
                let first = text.rangeOfCharacter(from: PDFSyncText.nonWhitespace, options: [], range: body)
                let caret = first.location == NSNotFound ? body.location : first.location
                return SourceMatch(caret: caret, range: best.token.range)
            }
            return SourceMatch(caret: best.token.range.location, range: best.token.range)
        }

        private func word(in body: NSRange, text: NSString) -> Token? {
            guard let value = clicked?.value else { return nil }
            let matches = PDFSyncText.words(in: text as String, range: body).filter { $0.value == value }
            guard matches.count == 1, let match = matches.first else { return nil }
            let start = match.range.location
            let command = start > body.location && text.character(at: start - 1) == 92
            let range = command ? NSRange(location: start - 1, length: match.range.length + 1) : match.range
            return Token(range: range, value: value)
        }

        private static func nearbyLines(_ range: NSRange, in text: NSString, count: Int = 5) -> NSRange {
            var lower = range.location
            var upper = NSMaxRange(range)
            for _ in 0..<count {
                if lower > 0 { lower = text.lineRange(for: NSRange(location: lower - 1, length: 0)).location }
                if upper < text.length { upper = NSMaxRange(text.lineRange(for: NSRange(location: upper, length: 0))) }
            }
            return NSRange(location: lower, length: upper - lower)
        }
    }

    private static let number = #"[-+−]?(?:\p{Nd}{1,3}(?:[,  ]\p{Nd}{3})+(?!\p{Nd})|\p{Nd}+)(?:\.\p{Nd}+)?|[-+−]?\.\p{Nd}+"#
    private static let word = #"\p{Han}|(?:(?!\p{Han})[\p{L}\p{M}])+(?:-\h*\R\h*(?:(?!\p{Han})[\p{L}\p{M}])+)*"#
    private static let punctuation = #"[().,;:!?%\[\]，。；：！？（）【】]"#
    private static let tokens = try! NSRegularExpression(pattern: number + "|" + word + "|" + punctuation)
    private static let wrappedHyphen = try! NSRegularExpression(pattern: #"-\h*\R\h*"#)
    private static let blankLine = try! NSRegularExpression(pattern: #"\R\h*\R"#)
    private static let controls = try! NSRegularExpression(
        pattern: #"\\([A-Za-z@]+)\*?(?:\h*\[[^\]\r\n]*\])*|\\([%&$_{}#])|\\."#
    )
    private static let metadata: Set<String> = [
        "begin", "end", "label", "index", "documentclass", "usepackage", "bibliography",
        "addbibresource", "includegraphics", "input", "include", "subfile"
    ]
    private static let references: Set<String> = [
        "ref", "eqref", "pageref", "autoref", "nameref", "cref", "Cref",
        "cite", "parencite", "textcite", "supercite", "autocite", "citep", "citet", "nocite"
    ]

    private let before: [Token]
    private let focus: Token
    private let after: [Token]
    private let literal: String?
    private let heading: [String]

    init?(source: String, caret: Int, math: TeXMathMap?, macros: [String: String], title: NSRange? = nil) {
        guard math?.isIgnored(at: caret) != true else { return nil }
        let text = math?.code ?? source as NSString
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let start = max(0, caret - 8_192)
        let end = min(text.length, caret + 8_192)
        let blanks = Self.blankLine.matches(in: text as String, range: NSRange(location: start, length: end - start))
        let lower = blanks.last { NSMaxRange($0.range) <= caret }.map { NSMaxRange($0.range) } ?? start
        let upper = blanks.first { $0.range.location > caret }?.range.location ?? end
        let paragraph = NSRange(location: lower, length: upper - lower)

        let words = Self.sourceWords(in: text, range: paragraph, math: math, macros: macros)
        let index: Int?
        var heading: [String] = []
        if let title {
            let inside = words.indices.filter { NSIntersectionRange(title, words[$0].range).length > 0 }
            let visible = inside.compactMap { words[$0].value }
            if visible.count == inside.count, !visible.isEmpty {
                index = inside.first
                heading = visible
            } else {
                index = inside.first { words[$0].value?.first?.isLetter == true } ?? inside.first
            }
        } else {
            index = words.firstIndex { NSLocationInRange(caret, $0.range) }
                ?? words.lastIndex { NSMaxRange($0.range) == caret }
                ?? words.indices.filter { NSIntersectionRange(words[$0].range, line).length > 0 }.min {
                    Self.distance(caret, to: words[$0].range) < Self.distance(caret, to: words[$1].range)
                }
        }
        guard let index else { return nil }

        let literal: String?
        // A long or transformed equation can still contain a literal value under the caret.
        // Match it only within the contextual span, or use it with independent context evidence.
        if let body = words[index].body {
            let raw = Self.words(in: text as String, range: body)
            let position = min(max(body.location, caret), NSMaxRange(body))
            let token = raw.first { NSLocationInRange(position, $0.range) }
                ?? raw.first { NSMaxRange($0.range) == position }
                ?? (raw.count == 1 ? raw.first : nil)
            literal = token?.value.flatMap { $0.contains(where: \.isNumber) ? $0 : nil }
        } else {
            literal = nil
        }
        self.init(words: words, focus: index, literal: literal, heading: heading)
    }

    private init(words: [Token], focus index: Int, literal: String?, heading: [String] = []) {
        focus = words[index]
        before = Array(words[..<index].suffix(20))
        after = Array(words[(index + max(1, heading.count))...].prefix(20))
        self.literal = literal
        self.heading = heading
    }

    func matches(on page: PageText, previous: PageText?, next: PageText?, containing character: Int? = nil) -> [Match] {
        func includes(_ range: NSRange) -> Bool {
            character.map { NSLocationInRange($0, range) } ?? true
        }
        let words = page.tokens
        let precedingPage = Array(previous?.tokens.suffix(40) ?? [])
        let followingPage = Array(next?.tokens.prefix(40) ?? [])
        let stream = precedingPage + words + followingPage
        let start = precedingPage.count
        let end = start + words.count
        let leading = Array(Self.contextScores(before, in: stream)[start...end])
        let backwards = Self.contextScores(Array(after.reversed()), in: Array(stream.reversed()))
        let trailing = Array(Array(backwards.reversed())[start...end])

        if let first = heading.first {
            return words.indices.compactMap { index in
                let end = index + heading.count
                guard words[index].value == first, end <= words.count,
                      zip(words[index..<end], heading).allSatisfy({ $0.value == $1 }) else { return nil }
                let range = NSUnionRange(words[index].range, words[end - 1].range)
                let evidence = min(24, max(8, heading.count * 5))
                return Match(range: range, score: leading[index] + trailing[end] + evidence)
            }
        }

        if let value = focus.value {
            return words.indices.compactMap { index in
                guard words[index].value == value, includes(words[index].range) else { return nil }
                return Match(range: words[index].range, score: leading[index] + trailing[index + 1])
            }
        }

        var spans: [Match] = []
        if let left = before.last?.value, let next = after.first?.value {
            for boundary in words.indices where words[boundary].value == left && leading[boundary + 1] > 0 {
                let start = NSMaxRange(words[boundary].range)
                if let character, start > character { break }
                for end in (boundary + 1)..<min(words.count, boundary + 33) {
                    let stop = words[end].range.location
                    if stop - start > 240 { break }
                    guard words[end].value == next, trailing[end] > 0, stop > start else { continue }
                    let between = NSRange(location: start, length: stop - start)
                    guard includes(between) else { continue }
                    let first = page.text.rangeOfCharacter(from: Self.nonWhitespace, options: [], range: between)
                    guard first.location != NSNotFound else { continue }
                    let last = page.text.rangeOfCharacter(from: Self.nonWhitespace, options: .backwards, range: between)
                    let units = words[(boundary + 1)..<end]
                    let exact = literal.map { value in units.filter { $0.value == value } } ?? []
                    let range = exact.count == 1 ? exact[0].range : NSUnionRange(first, last)
                    guard includes(range) else { continue }
                    let score = leading[boundary + 1] + trailing[end] - max(0, units.count - 8)
                        - (literal != nil && exact.isEmpty ? 4 : 0)
                    spans.append(Match(range: range, score: score))
                }
            }
        }

        if let literal {
            for index in words.indices where words[index].value == literal && includes(words[index].range) {
                spans.append(Match(range: words[index].range, score: leading[index] + trailing[index + 1]))
            }
        }
        return spans
    }

    private static func sourceWords(in text: NSString, range: NSRange, math: TeXMathMap?,
                                    macros: [String: String]) -> [Token] {
        let spans = (math?.regions ?? []).compactMap { region -> Token? in
            guard let closing = region.closing else { return nil }
            let whole = NSUnionRange(region.opening, closing)
            guard NSIntersectionRange(whole, range).length > 0 else { return nil }
            return Token(range: whole, value: nil, body: region.body, display: region.isDisplay)
        }
        return (sourceTokens(in: text, range: range, excluding: spans, macros: macros) + spans)
            .sorted { $0.range.location < $1.range.location }
    }

    /// Local sequence alignment gives evidence on each side of every PDF token
    /// boundary. It can cross a citation, a rendered equation, or an altered word.
    private static func contextScores(_ context: [Token], in page: [Token]) -> [Int] {
        var scores = Array(repeating: 0, count: page.count + 1)
        for word in context {
            var row = Array(repeating: 0, count: scores.count)
            for (index, next) in page.enumerated() {
                let equal = word.value != nil && word.value == next.value
                row[index + 1] = max(0, scores[index] + (equal ? word.weight : -3),
                                     scores[index + 1] - (word.value == nil ? 0 : word.weight),
                                     row[index] - next.weight)
            }
            scores = row
        }
        return scores
    }

    private static func distance(_ caret: Int, to range: NSRange) -> Int {
        max(range.location - caret, caret - NSMaxRange(range), 0)
    }

    private static func words(in text: String, range: NSRange) -> [Token] {
        let input = text as NSString
        return tokens.matches(in: text, range: range).map { match in
            let raw = input.substring(with: match.range).precomposedStringWithCompatibilityMapping.lowercased()
            let length = NSRange(location: 0, length: raw.utf16.count)
            var value = wrappedHyphen.stringByReplacingMatches(in: raw, range: length, withTemplate: "")
            if value.contains(where: \.isNumber) {
                value = value.replacingOccurrences(of: "−", with: "-")
                    .replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
            }
            return Token(range: match.range, value: value)
        }
    }

    private static func sourceTokens(in text: NSString, range: NSRange, excluding math: [Token],
                                     macros: [String: String]) -> [Token] {
        let code = text as String
        var excluded = math.map(\.range)
        var result: [Token] = []
        var consumed = range.location
        for match in controls.matches(in: code, range: range) where match.range.location >= consumed {
            guard !math.contains(where: { NSLocationInRange(match.range.location, $0.range) }) else { continue }
            let command = match.range(at: 1)
            var end = NSMaxRange(match.range)
            if command.location != NSNotFound {
                let name = text.substring(with: command)
                let opaque = references.contains(name) || macros["\\" + name] != nil
                if opaque || metadata.contains(name) {
                    end = argumentEnd(in: text, from: end, limit: NSMaxRange(range))
                }
                if opaque && name != "nocite" {
                    result.append(Token(range: NSRange(location: match.range.location, length: end - match.range.location), value: nil))
                }
            } else if match.range(at: 2).location != NSNotFound {
                result.append(Token(range: match.range, value: text.substring(with: match.range(at: 2))))
            }
            consumed = end
            excluded.append(NSRange(location: match.range.location, length: end - match.range.location))
        }

        var start = range.location
        for exclusion in excluded.sorted(by: { $0.location < $1.location }) {
            let end = max(range.location, exclusion.location)
            if end > start {
                result += words(in: code, range: NSRange(location: start, length: end - start))
            }
            start = max(start, min(NSMaxRange(range), NSMaxRange(exclusion)))
        }
        if start < NSMaxRange(range) {
            result += words(in: code, range: NSRange(location: start, length: NSMaxRange(range) - start))
        }
        return result
    }

    private static func argumentEnd(in text: NSString, from offset: Int, limit: Int) -> Int {
        var start = offset
        while start < limit, text.character(at: start) == 32 || text.character(at: start) == 9 { start += 1 }
        guard start < limit, text.character(at: start) == 123 else { return offset }
        var depth = 1
        var end = start + 1
        while end < limit {
            switch text.character(at: end) {
            case 92: end += 1
            case 123: depth += 1
            case 125:
                depth -= 1
                if depth == 0 { return end + 1 }
            default: break
            }
            end += 1
        }
        return offset
    }
}

extension Typesetter.ForwardMatch {
    func rect(on page: PDFPage, displayBox: PDFDisplayBox) -> CGRect {
        let media = page.bounds(for: .mediaBox)
        let visible = page.bounds(for: displayBox)
        if let bounds {
            let rect = CGRect(x: media.minX + bounds.minX, y: media.maxY - bounds.maxY,
                              width: bounds.width, height: bounds.height).intersection(visible)
            if !rect.isEmpty { return rect }
        }
        return CGRect(x: media.minX + location.x - 3, y: media.maxY - location.y - 4,
                      width: 6, height: 12).intersection(visible)
    }
}
