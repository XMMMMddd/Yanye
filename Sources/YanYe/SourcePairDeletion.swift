import Foundation

enum SourcePairDeletion {
    private static let counterparts: [unichar: unichar] = [
        0x0028: 0x0029, // ()
        0x005B: 0x005D, // []
        0x007B: 0x007D, // {}
        0xFF08: 0xFF09, // （）
        0xFF3B: 0xFF3D, // ［］
        0xFF5B: 0xFF5D, // ｛｝
        0x3010: 0x3011, // 【】
        0x3014: 0x3015, // 〔〕
    ]

    private static let sizingCommands: Set<String> = ["left", "bigl", "Bigl", "biggl", "Biggl"]

    static func punctuationRange(in source: NSString, selection: NSRange) -> NSRange? {
        let cursor = selection.location
        guard selection.length == 0, cursor > 0, cursor < source.length else { return nil }
        let start = cursor - 1
        let opening = source.character(at: start)
        guard counterparts[opening] == source.character(at: cursor), !TeXStructure.isEscaped(in: source, at: start) else { return nil }

        let prefixEnd = skippingWhitespace(in: source, before: start)
        if opening == 0x28 || opening == 0x5B || opening == 0x7B, prefixEnd > 0 {
            let previous = source.character(at: prefixEnd - 1)
            if opening == 0x7B, [0x5E, 0x5F, 0x5D, 0x7D, 0x3D].contains(previous) { return nil }
            if let command = precedingTeXCommand(in: source, before: prefixEnd),
               opening != 0x28 || sizingCommands.contains(String(command.name.dropFirst())) { return nil }
        }
        return NSRange(location: start, length: 2)
    }

    // Empty math can span several lines. Only request a TeX map if the nearby
    // tokens can delimit such a region, including an empty \begin/\end pair.
    static func mayContainEmptyMath(in source: NSString, selection: NSRange) -> Bool {
        guard selection.location <= source.length, selection.length <= source.length - selection.location else { return false }
        let left = skippingWhitespace(in: source, before: selection.location)
        guard left > 0, [0x24, 0x28, 0x5B, 0x7D].contains(source.character(at: left - 1)) else { return false }
        let right = skippingWhitespace(in: source, after: NSMaxRange(selection))
        return right < source.length && [0x24, 0x5C].contains(source.character(at: right))
    }

    static func precedingTeXCommand(in source: NSString, before offset: Int) -> (name: String, range: NSRange)? {
        guard offset > 0 else { return nil }
        let end = source.character(at: offset - 1) == 0x2A ? offset - 1 : offset
        var start = end
        while start > 0 {
            let char = source.character(at: start - 1)
            guard (0x41...0x5A).contains(char) || (0x61...0x7A).contains(char) || char == 0x40 else { break }
            start -= 1
        }
        guard start < end else { return nil }
        if source.character(at: start) == 0x40 {
            let range = NSRange(location: start, length: offset - start)
            return (source.substring(with: range), range)
        }
        guard start > 0, source.character(at: start - 1) == 0x5C,
              !TeXStructure.isEscaped(in: source, at: start - 1) else { return nil }
        let range = NSRange(location: start - 1, length: offset - start + 1)
        return (source.substring(with: range), range)
    }

    static func skippingWhitespace(in source: NSString, before offset: Int) -> Int {
        var index = offset
        while index > 0, isWhitespace(in: source, at: index - 1) { index -= 1 }
        return index
    }

    static func skippingWhitespace(in source: NSString, after offset: Int) -> Int {
        var index = offset
        while index < source.length, isWhitespace(in: source, at: index) { index += 1 }
        return index
    }

    private static func isWhitespace(in source: NSString, at offset: Int) -> Bool {
        UnicodeScalar(source.character(at: offset)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
    }
}
