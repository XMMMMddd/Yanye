import PDFKit

enum PDFTextStatistics: Sendable, Equatable {
    case unavailable
    case counted(words: Int, hanCharacters: Int)

    private static let han = try! NSRegularExpression(pattern: #"[\p{Unified_Ideograph}〇々]+"#)
    private static let wrappedHyphen = try! NSRegularExpression(
        pattern: #"(\p{L}[-\u2010\u00AD])\h*\R\h*(?=\p{L})"#
    )

    init(data: Data) {
        guard let document = PDFDocument(data: data), !document.isLocked else {
            self = .unavailable
            return
        }
        var words = 0
        var hanCharacters = 0
        var hasText = false
        for index in 0..<document.pageCount {
            guard !Task.isCancelled else {
                self = .unavailable
                return
            }
            autoreleasepool {
                guard let text = document.page(at: index)?.string,
                      text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted) != nil else { return }
                hasText = true
                let counts = Self.countPage(text)
                words += counts.words
                hanCharacters += counts.hanCharacters
            }
        }
        self = hasText ? .counted(words: words, hanCharacters: hanCharacters) : .unavailable
    }

    private static func countPage(_ text: String) -> (words: Int, hanCharacters: Int) {
        let joined = wrappedHyphen.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                            withTemplate: "$1")
            .replacingOccurrences(of: "\u{00AD}", with: "")
        let joinedText = joined as NSString
        let range = NSRange(location: 0, length: joinedText.length)
        var hanCharacters = 0
        han.enumerateMatches(in: joined, range: range) { match, _, _ in
            if let match {
                hanCharacters += joinedText.substring(with: match.range).unicodeScalars.count
            }
        }

        let remaining = han.stringByReplacingMatches(in: joined, range: range, withTemplate: " ") as NSString
        var words = 0
        var previousEnd = 0
        var countedCompound = false
        remaining.enumerateSubstrings(in: NSRange(location: 0, length: remaining.length),
                                      options: .byWords) { token, range, _, _ in
            // Printed compounds and words hyphenated by the typesetter count once.
            if range.location != previousEnd + 1 || !isHyphen(remaining.character(at: previousEnd)) {
                countedCompound = false
            }
            if !countedCompound, token?.rangeOfCharacter(from: .letters) != nil {
                words += 1
                countedCompound = true
            }
            previousEnd = NSMaxRange(range)
        }
        return (words, hanCharacters)
    }

    private static func isHyphen(_ character: unichar) -> Bool {
        character == 0x002D || character == 0x2010 || character == 0x2011
    }
}
