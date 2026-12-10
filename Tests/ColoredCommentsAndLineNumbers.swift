import AppKit
import Foundation

@main
struct ColoredCommentsAndLineNumbersTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        try await run()
        print("Rainbow brackets, colored comments, and line number tests passed")
    }

    @MainActor private static func run() async throws {
        try verifyCommentClassification()
        verifyBracketIndex()
        try await verifyBracketHighlighting()
        try await verifyLineNumberStabilityAndHighlighting()
    }

    private static func verifyBracketIndex() {
        let text = "😀 {[(中文\r\n)]} " + #"\{ literal \} \verb|{[(]| \[\left\{\frac{1}{x}\right.\]"#
            + " % ([)]\r\n" + #"\begin{verbatim}"# + "\n{[(\n" + #"\end{verbatim}"#
            + "\n" + #"$\bigl\langle \{x\} \bigr\rangle$ { ( } [)]"#
        let source = text as NSString
        let index = SourceBracketIndex(TeXMathMap(text))
        let brackets = Array(index.visible(in: NSRange(location: 0, length: source.length)))
        precondition(brackets.prefix(6).map(\.depth) == [0, 1, 2, 2, 1, 0])
        let opening = source.range(of: "{[(").location
        let closing = source.range(of: ")]}").location
        let outerOpening = NSRange(location: opening, length: 1)
        let outerClosing = NSRange(location: closing + 2, length: 1)
        precondition(index.pair(at: outerOpening, clickedCharacter: nil) == [outerOpening, outerClosing])
        let caret = NSRange(location: closing + 1, length: 0)
        precondition(index.pair(at: caret, clickedCharacter: nil).last?.location == opening + 2)
        precondition(index.pair(at: caret, clickedCharacter: closing + 1).last?.location == opening + 1)

        func delimiters(_ opening: String, closesWith closing: String, openingPrefix: String = "", closingPrefix: String = "") {
            let start = source.range(of: opening)
            let end = source.range(of: closing)
            let selected = NSRange(location: start.location + openingPrefix.utf16.count,
                                   length: start.length - openingPrefix.utf16.count)
            let expectedOffset = end.location + closingPrefix.utf16.count
            precondition(index.pair(at: selected, clickedCharacter: nil).last?.location == expectedOffset, "Missing pair for \(opening)")
        }
        delimiters(#"\["#, closesWith: #"\]"#)
        delimiters(#"\left\{"#, closesWith: #"\right."#, openingPrefix: #"\left"#, closingPrefix: #"\right"#)
        delimiters(#"\bigl\langle"#, closesWith: #"\bigr\rangle"#, openingPrefix: #"\bigl"#, closingPrefix: #"\bigr"#)

        for ignored in [#"\{ literal \}"#, #"\verb|{[(]|"#, "% ([)]", #"\begin{verbatim}"# + "\n{[(\n" + #"\end{verbatim}"#] {
            precondition(index.visible(in: source.range(of: ignored)).isEmpty, "Unexpected brackets in \(ignored)")
        }
        let malformed = source.range(of: "{ ( } [)]")
        let openBrace = NSRange(location: malformed.location, length: 1)
        precondition(index.pair(at: openBrace, clickedCharacter: nil).last?.location == malformed.location + 4)
        for offset in [2, 7] {
            precondition(index.pair(at: NSRange(location: malformed.location + offset, length: 1), clickedCharacter: nil).isEmpty)
        }
    }

    @MainActor private static func verifyBracketHighlighting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("YanYe-Brackets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("main.tex")
        let inlineMath = #"x = .5 + \alpha"#
        let displayMath = #"""
          a = b c.
          y_2 ≤ \frac{3.14}{z} - 1 % TODO: = 9
        """#
        let text = #"\textbf{嵌套示例 [(α + β)]}"# + "\n% TODO: 括号示例 [(ignored)]\n"
            + "行内公式 $\(inlineMath)$。\n\\[\n\(displayMath)\n\\]"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let controller = try ManuscriptWindow(file: file, example: false)
        let model = controller.model
        defer { model.cleanup() }
        controller.window?.layoutIfNeeded()
        let editor = try preconditionUnwrap(controller.model.editor, "source editor")
        let layout = try preconditionUnwrap(editor.layoutManager as? SourceBracketLayoutManager, "bracket layout manager")
        let source = text as NSString
        let opening = source.range(of: "[(").location
        let closing = source.range(of: ")]").location
        let square = NSRange(location: opening, length: 1)
        let squareEnd = NSRange(location: closing + 1, length: 1)
        let round = NSRange(location: opening + 1, length: 1)
        let roundEnd = NSRange(location: closing, length: 1)
        func foreground(at range: NSRange) -> NSColor? {
            layout.temporaryAttribute(.foregroundColor, atCharacterIndex: range.location, effectiveRange: nil) as? NSColor
        }
        precondition(foreground(at: square) == PaperPalette.bracketColors[1] && foreground(at: squareEnd) == foreground(at: square))
        precondition(foreground(at: round) == PaperPalette.bracketColors[2] && foreground(at: roundEnd) == foreground(at: round))

        func verifyColors(_ examples: [(String, NSColor?)], in formula: NSRange) {
            for (token, expected) in examples {
                let match = source.range(of: token, options: .literal, range: formula)
                precondition(match.location != NSNotFound, "Missing test token \(token)")
                for offset in match.location..<NSMaxRange(match) {
                    precondition(foreground(at: NSRange(location: offset, length: 1)) == expected,
                                 "Unexpected formula color for \(token) at \(offset)")
                }
            }
        }
        verifyColors([("x", PaperPalette.math), ("=", PaperPalette.command), (".5", PaperPalette.mathNumber),
                      ("+", PaperPalette.command), (#"\alpha"#, PaperPalette.mathCommand)], in: source.range(of: inlineMath))
        verifyColors([("a", PaperPalette.math), ("=", PaperPalette.command), ("≤", PaperPalette.command),
                      (".", PaperPalette.ink), (#"\frac"#, PaperPalette.mathCommand), ("3.14", PaperPalette.mathNumber),
                      ("-", PaperPalette.command), ("= 9", PaperPalette.commentTodo)], in: source.range(of: displayMath))
        precondition(foreground(at: source.range(of: "+")) == nil, "Prose operators should use the base text color")
        editor.setSelectedRange(squareEnd)
        precondition(layout.highlightedBrackets == [squareEnd, square])
        editor.setSelectedRange(NSRange(location: NSMaxRange(roundEnd), length: 0))
        precondition(layout.highlightedBrackets == [roundEnd, round])

        let container = try preconditionUnwrap(editor.textContainer, "text container")
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: squareEnd, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let origin = editor.textContainerOrigin
        (editor.delegate as? SourceEditor.Coordinator)?.didClickSource(
            at: NSPoint(x: origin.x + rect.minX + rect.width / 4, y: origin.y + rect.midY), in: editor)
        precondition(layout.highlightedBrackets == [squareEnd, square], "Click should prefer the bracket under the pointer")

        editor.setSelectedRange(source.range(of: "α + β"))
        precondition(layout.highlightedBrackets.isEmpty)
        editor.setSelectedRange(round)
        precondition(editor.replace(roundEnd, with: "x", caretOffset: 0))
        precondition(layout.highlightedBrackets.isEmpty, "An edit should clear stale matches")
        model.undoManager.undo()
        try await Task.sleep(for: .milliseconds(160))
        editor.setSelectedRange(round)
        precondition(layout.highlightedBrackets == [round, roundEnd], "Undo should restore the match")
        precondition(editor.string == text)

        let longFile = directory.appendingPathComponent("long.tex")
        let longText = "{跨行\n" + String(repeating: "正文 Text [nested]\n", count: 2_800) + "结束}"
        try longText.write(to: longFile, atomically: true, encoding: .utf8)
        precondition(model.openBuffer(longFile))
        editor.synchronizeBuffer()
        let longOpening = NSRange(location: 0, length: 1)
        let longClosing = NSRange(location: longText.utf16.count - 1, length: 1)
        editor.setSelectedRange(longOpening)
        for _ in 0..<80 where layout.highlightedBrackets.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        precondition(layout.highlightedBrackets == [longOpening, longClosing], "The background index should match beyond the viewport")
        precondition(model.openBuffer(file))
        editor.synchronizeBuffer()
        precondition(layout.highlightedBrackets == [round, roundEnd], "Buffer switch should restore its own selection and match")
    }

    private static func verifyCommentClassification() throws {
        let cases: [(String, TeXCommentStyle, Bool)] = [
            ("% !TEX program = xelatex", .directive, true),
            ("% ! check this formula", .alert, true),
            ("% 注意：检查边界条件", .alert, true),
            ("% TODO: add proof", .todo, true),
            ("% 待办：补充实验", .todo, true),
            ("% ? is this tight?", .question, true),
            ("% 疑问：样本量是否一致", .question, true),
            ("% * reviewer suggestion", .note, true),
            ("% 笔记：保留此段", .note, true),
            ("%% Section 2", .section, true),
            ("% --- divider ---", .section, true),
            ("% plain comment", .plain, false),
        ]
        for (text, expectedStyle, expectsTag) in cases {
            let match = TeXCommentStyle.classify(text)
            precondition(match.style == expectedStyle, "Expected \(expectedStyle) for '\(text)', got \(match.style)")
            precondition((match.tagLength > 0) == expectsTag, "Unexpected tagLength \(match.tagLength) for '\(text)'")
        }

        precondition(TeXCommentStyle.retaggedComment("% plain text", to: .todo) == "% TODO: plain text")
        precondition(TeXCommentStyle.retaggedComment("% TODO: old task", to: .question) == "% ? old task")
        precondition(TeXCommentStyle.retaggedComment("%% Section", to: .alert) == "% ! Section")
    }

    @MainActor private static func verifyLineNumberStabilityAndHighlighting() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("YanYe-ColorComments-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let mainURL = temp.appendingPathComponent("main.tex")
        let source = #"""
        \documentclass{article}
        \begin{document}
        \subsection{Comparison}

        We compared 32 methods.
        % TODO: clarify baseline
        % ! verify equation
        % ? check sample size
        % * keep this note
        %% Next section
        % plain comment
        \end{document}
        """# + "\n"
        try source.write(to: mainURL, atomically: true, encoding: .utf8)

        let controller = try ManuscriptWindow(file: mainURL, example: false)
        let model = controller.model
        defer { model.cleanup() }
        controller.window?.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(120))

        guard let editor = model.editor,
              let lineNumbers = editor.lineNumbers,
              let layout = editor.layoutManager else {
            preconditionFailure("Expected editor and line numbers to be mounted")
        }

        editor.layoutManager?.ensureLayout(for: editor.textContainer!)

        // 1. Verify empty line 4 baseline matches non-empty line 3 and line 5 (no 5pt jump!)
        let beforeLabels = lineNumbers.visibleLabels(in: editor)
        let line3Before = try preconditionUnwrap(beforeLabels.first(where: { $0.number == 3 })?.baseline, "line 3 baseline")
        let line4Before = try preconditionUnwrap(beforeLabels.first(where: { $0.number == 4 })?.baseline, "line 4 baseline")
        let line5Before = try preconditionUnwrap(beforeLabels.first(where: { $0.number == 5 })?.baseline, "line 5 baseline")
        precondition(abs((line4Before - line3Before) - (line5Before - line4Before)) < 0.5,
                     "Empty line 4 baseline (\(line4Before)) should sit evenly between line 3 (\(line3Before)) and line 5 (\(line5Before))")

        // Type 'f' on empty line 4 (and also test marked text) and ensure line 4 baseline does not shift
        let line4Start = (model.text as NSString).range(of: "\n\nWe compared").location + 1
        editor.setSelectedRange(NSRange(location: line4Start, length: 0))
        editor.setMarkedText("f", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: line4Start, length: 0))
        editor.layoutManager?.ensureLayout(for: editor.textContainer!)
        let markedLabels = lineNumbers.visibleLabels(in: editor)
        let line4Marked = try preconditionUnwrap(markedLabels.first(where: { $0.number == 4 })?.baseline, "line 4 marked baseline")
        precondition(abs(line4Marked - line4Before) < 0.5,
                     "Line 4 baseline shifted during IME marked text: before=\(line4Before), marked=\(line4Marked)")

        editor.unmarkText()

        // 2. Verify colored comment attributes in layoutManager
        func foregroundColor(matching needle: String) -> NSColor? {
            let range = (editor.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { return nil }
            return layout.temporaryAttributes(atCharacterIndex: range.location, effectiveRange: nil)[.foregroundColor] as? NSColor
        }
        func backgroundColor(matching needle: String) -> NSColor? {
            let range = (editor.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { return nil }
            return layout.temporaryAttributes(atCharacterIndex: range.location, effectiveRange: nil)[.backgroundColor] as? NSColor
        }

        precondition(foregroundColor(matching: "% TODO:") == PaperPalette.commentTodo)
        precondition(backgroundColor(matching: "% TODO:") != nil)
        precondition(foregroundColor(matching: "% ! verify") == PaperPalette.mathCommand)
        precondition(foregroundColor(matching: "% ? check") == PaperPalette.commentQuestion)
        precondition(foregroundColor(matching: "% * keep") == PaperPalette.mathDelimiter)
        precondition(foregroundColor(matching: "%% Next") == PaperPalette.command)
        precondition(foregroundColor(matching: "% plain") == PaperPalette.comment)
        precondition(backgroundColor(matching: "% plain") == nil)

        // 3. Verify jump() centers target vertically and updates the scrollbar
        let longBody = (1...240).map { "Line \($0): sample manuscript paragraph for jump centering." }.joined(separator: "\n")
        let longSource = "\\documentclass{article}\n\\begin{document}\n" + longBody + "\n\\end{document}\n"
        editor.replace(NSRange(location: 0, length: (editor.string as NSString).length), with: longSource)
        try await Task.sleep(for: .milliseconds(80))

        let targetOffset = (model.text as NSString).range(of: "Line 140:").location
        precondition(targetOffset != NSNotFound)
        model.jump(to: targetOffset)
        try await Task.sleep(for: .milliseconds(80))

        if let scroll = editor.enclosingScrollView,
           let container = editor.textContainer {
            let glyph = layout.glyphRange(forCharacterRange: NSRange(location: targetOffset, length: 1), actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyph, in: container)
            let targetMidY = editor.textContainerOrigin.y + rect.midY
            let clip = scroll.contentView
            precondition(abs(targetMidY - clip.bounds.midY) < 2.0,
                         "Expected jumped target (\(targetMidY)) at viewport center (\(clip.bounds.midY))")
            precondition((scroll.verticalScroller?.floatValue ?? 0) > 0.2,
                         "Expected scrollbar to move along with centered jump")
        }
    }

    private static func preconditionUnwrap<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else {
            throw NSError(domain: "Tests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(name)"])
        }
        return value
    }
}
