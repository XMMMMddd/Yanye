import AppKit
import Foundation

enum TeXCommentStyle: String, CaseIterable, Identifiable {
    case directive
    case alert
    case todo
    case question
    case note
    case section
    case plain

    var id: Self { self }

    var menuTitle: String {
        switch self {
        case .todo: "待办（% TODO:）"
        case .alert: "重点 / 警示（% ! ）"
        case .question: "疑问 / 核对（% ? ）"
        case .note: "笔记 / 提示（% * ）"
        case .section: "分节注释（%% ）"
        case .plain: "普通注释（% ）"
        case .directive: "排版指令（% !TEX）"
        }
    }

    var insertPrefix: String {
        switch self {
        case .todo: "% TODO: "
        case .alert: "% ! "
        case .question: "% ? "
        case .note: "% * "
        case .section: "%% "
        case .plain: "% "
        case .directive: "% !TEX "
        }
    }

    static var editableMenuCases: [TeXCommentStyle] {
        [.todo, .alert, .question, .note, .section, .plain]
    }

    var color: NSColor {
        switch self {
        case .directive: PaperPalette.mathNumber
        case .alert: PaperPalette.mathCommand
        case .todo: PaperPalette.commentTodo
        case .question: PaperPalette.commentQuestion
        case .note: PaperPalette.mathDelimiter
        case .section: PaperPalette.command
        case .plain: PaperPalette.comment
        }
    }

    var badgeBackgroundColor: NSColor? {
        guard self != .plain else { return nil }
        return color.withAlphaComponent(0.14)
    }

    struct Match: Equatable {
        let style: TeXCommentStyle
        /// UTF-16 length from the leading `%` covering the tag token (0 for `.plain`).
        let tagLength: Int
    }

    private static let directiveRegex = try! NSRegularExpression(
        pattern: #"^%\s*!(?:TEX|BIB)\b"#,
        options: [.caseInsensitive]
    )
    private static let todoRegex = try! NSRegularExpression(
        pattern: #"^%\s*(?:TODO|FIXME|XXX|待办|修改)(?:[:：\s]|$)"#,
        options: [.caseInsensitive]
    )
    private static let alertRegex = try! NSRegularExpression(
        pattern: #"^%\s*(?:!+|(?:IMPORTANT|WARNING|WARN|注意|重要|警告)(?:[:：\s]|$))"#,
        options: [.caseInsensitive]
    )
    private static let questionRegex = try! NSRegularExpression(
        pattern: #"^%\s*(?:\?+|(?:QUESTION|REVIEW|CHECK|疑问|问题|核对)(?:[:：\s]|$))"#,
        options: [.caseInsensitive]
    )
    private static let noteRegex = try! NSRegularExpression(
        pattern: #"^%\s*(?:\*+|(?:NOTE|TIP|HINT|笔记|备注|提示)(?:[:：\s]|$))"#,
        options: [.caseInsensitive]
    )
    private static let sectionRegex = try! NSRegularExpression(
        pattern: #"^%{2,}(?:[^\S\r\n]*|$)|^%\s*(?:-{3,}|={3,})"#
    )
    private static let replaceableTagRegex = try! NSRegularExpression(
        pattern: #"^(?:%{2,}|%\s*(?:!(?:TEX|BIB)?|(?:TODO|FIXME|XXX|IMPORTANT|WARNING|WARN|QUESTION|REVIEW|CHECK|NOTE|TIP|HINT|待办|修改|注意|重要|警告|疑问|问题|核对|笔记|备注|提示)\s*[:：]?|[?*]+|-{3,}|={3,}))[^\S\r\n]*|^%[^\S\r\n]*"#,
        options: [.caseInsensitive]
    )

    static func classify(_ comment: String) -> Match {
        let ns = comment as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard full.length > 0, ns.character(at: 0) == 37 else {
            return Match(style: .plain, tagLength: 0)
        }

        if let m = directiveRegex.firstMatch(in: comment, range: full) {
            return Match(style: .directive, tagLength: m.range.length)
        }
        if let m = todoRegex.firstMatch(in: comment, range: full) {
            return Match(style: .todo, tagLength: trimmedTagLength(in: ns, matchRange: m.range))
        }
        if let m = alertRegex.firstMatch(in: comment, range: full) {
            return Match(style: .alert, tagLength: trimmedTagLength(in: ns, matchRange: m.range))
        }
        if let m = questionRegex.firstMatch(in: comment, range: full) {
            return Match(style: .question, tagLength: trimmedTagLength(in: ns, matchRange: m.range))
        }
        if let m = noteRegex.firstMatch(in: comment, range: full) {
            return Match(style: .note, tagLength: trimmedTagLength(in: ns, matchRange: m.range))
        }
        if let m = sectionRegex.firstMatch(in: comment, range: full) {
            return Match(style: .section, tagLength: trimmedTagLength(in: ns, matchRange: m.range))
        }
        return Match(style: .plain, tagLength: 0)
    }

    private static func trimmedTagLength(in source: NSString, matchRange: NSRange) -> Int {
        var end = NSMaxRange(matchRange)
        while end > 1 {
            let c = source.character(at: end - 1)
            if c == 32 || c == 9 { // space or tab
                end -= 1
            } else {
                break
            }
        }
        return end
    }

    /// Replaces or inserts a colored comment tag on a single `%...` comment snippet.
    static func retaggedComment(_ existingComment: String, to style: TeXCommentStyle) -> String {
        let ns = existingComment as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let m = replaceableTagRegex.firstMatch(in: existingComment, range: full) else {
            return style.insertPrefix + existingComment
        }
        let remainder = ns.substring(from: NSMaxRange(m.range))
        return style.insertPrefix + remainder
    }
}
