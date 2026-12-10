import AppKit
import WebKit

@main struct EnvironmentFoldingTests {
    @MainActor static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(); exit(0) }
            catch { print(error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run() async throws {
        // 1. Scanner classification, nesting, comments, and exclusions
        let sample = #"""
        \documentclass{article}
        \begin{document}
        \section{Results}
        % \begin{table}
        % \end{table}
        \begin{table}[htbp]
            \centering
            \caption{Summary}
            \begin{tabular*}{\linewidth}{ll}
                A & B \\
            \end{tabular*}
        \end{table}

        \begin{figure}[htbp]
            \centering
            \includegraphics{plot.pdf}
            \caption{Plot}
        \end{figure}

        \begin{itemize}
            \item One
            \item Two
        \end{itemize}
        \end{document}
        """#

        let scanned = TeXEnvironmentScanner.scan(sample)
        precondition(scanned.count == 4, "Expected 4 foldable environments, got \(scanned.count)")
        precondition(scanned[0].name == "table" && scanned[0].kind == .table && !scanned[0].isNestedSameKind)
        precondition(scanned[0].lineCount == 6)
        precondition(scanned[1].name == "tabular*" && scanned[1].kind == .table && scanned[1].isNestedSameKind)
        precondition(scanned[1].lineCount == 2)
        precondition(scanned[2].name == "figure" && scanned[2].kind == .figure && !scanned[2].isNestedSameKind)
        precondition(scanned[2].lineCount == 4)
        precondition(scanned[3].name == "itemize" && scanned[3].kind == .other && !scanned[3].isNestedSameKind)
        precondition(scanned[3].lineCount == 3)
        print("PASS TeXEnvironmentScanner classification and nesting")

        // 2. Real window / NSTextView folding, unfolding, editing, and line numbers
        let controller = try ManuscriptWindow(file: nil, example: false)
        controller.showWindow(nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await wait("editor") { controller.model.editor?.window != nil }
        let editor = controller.model.editor!
        window.makeFirstResponder(editor)

        let doc = #"""
        \section{Results}
        Intro text
        \begin{table}[htbp]
            \centering
            \caption{GoF test results}
            \begin{tabular*}{\linewidth}{ll}
                A & B \\
                C & D \\
            \end{tabular*}
        \end{table}
        After table

        \begin{figure}[htbp]
            \centering
            \includegraphics{fig.pdf}
            \caption{Comparison}
        \end{figure}
        After figure

        \begin{equation}
        E = mc^2
        \end{equation}
        After eq
        """#
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: doc)
        let manager = editor.layoutManager!
        func pos(_ needle: String) -> Int { (editor.string as NSString).range(of: needle).location }
        func isHidden(_ needle: String) -> Bool {
            let glyph = manager.glyphIndexForCharacter(at: pos(needle))
            return manager.propertyForGlyph(at: glyph).contains(.null)
        }

        // Caret inside tabular* -> folds innermost tabular*
        editor.setSelectedRange(NSRange(location: pos("A & B"), length: 0))
        editor.performWriting(.fold, model: controller.model)
        precondition(!isHidden(#"\begin{tabular*}"#), "Opening line should remain visible")
        precondition(isHidden("A & B"), "Inner tabular* body should be hidden")
        precondition(isHidden(#"\end{tabular*}"#), "Closing line should be hidden")
        precondition(!isHidden(#"\end{table}"#), "Outer table end should still be visible")
        precondition(editor.selectedRange().location == pos(#"\begin{tabular*}"#))

        // Pressing fold again while on \begin{tabular*} folds enclosing table
        editor.performWriting(.fold, model: controller.model)
        precondition(!isHidden(#"\begin{table}"#), "Table opening line should remain visible")
        precondition(isHidden(#"\begin{tabular*}"#), "Inner tabular* should now be hidden under table")
        precondition(isHidden(#"\end{table}"#), "Table closing line should be hidden")
        precondition(!isHidden("After table"), "Line after table must remain visible")

        // Force layout & verify line numbers jump over folded table
        manager.ensureLayout(for: editor.textContainer!)
        editor.displayIfNeeded()
        let lineNumbers = editor.lineNumbers!.visibleLabels(in: editor).map(\.number)
        let tableLine = 3
        let afterTableLine = 11
        precondition(lineNumbers.contains(tableLine) && lineNumbers.contains(afterTableLine),
                     "Expected line numbers \(tableLine) and \(afterTableLine), got \(lineNumbers)")
        precondition(!lineNumbers.contains(4) && !lineNumbers.contains(10),
                     "Folded lines 4..10 should not have visible line numbers: \(lineNumbers)")

        // Typing at the exact start of "After table" must keep table folded
        editor.setSelectedRange(NSRange(location: pos("After table"), length: 0))
        editor.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(isHidden(#"\end{table}"#), "Typing right after folded block should not unfold it")
        editor.deleteBackward(nil)

        // Backspacing into the fold from "After table" must unfold table
        editor.deleteBackward(nil)
        precondition(!isHidden(#"\end{table}"#), "Backspacing into folded block should unfold it")
        precondition(isHidden("A & B"), "Inner tabular* should preserve its folded state")

        // Caret on \begin{tabular*} -> unfold reveals tabular*
        editor.setSelectedRange(NSRange(location: pos(#"\begin{tabular*}"#), length: 0))
        editor.performWriting(.unfold, model: controller.model)
        precondition(!isHidden("A & B"), "Unfold on opening line should expand tabular*")

        // Gutter click on \begin{figure} folds it, badge/chevron click unfolds it
        let figureGlyph = manager.glyphIndexForCharacter(at: pos(#"\begin{figure}"#))
        let figureFrag = manager.lineFragmentUsedRect(forGlyphAt: figureGlyph, effectiveRange: nil)
        let figurePoint = NSPoint(x: 6, y: editor.textContainerOrigin.y + figureFrag.midY)
        precondition(editor.folding.clickIndicator(at: figurePoint, in: editor), "Clicking gutter chevron should fold figure")
        precondition(isHidden(#"\includegraphics"#) && isHidden(#"\end{figure}"#))
        editor.displayIfNeeded()
        let badgeRects = editor.folding.visibleFoldControlRects(in: editor)
        precondition(!badgeRects.isEmpty, "Expected clickable fold badge/control rects")
        precondition(editor.folding.clickIndicator(at: figurePoint, in: editor), "Clicking chevron again should unfold figure")
        precondition(!isHidden(#"\includegraphics"#))

        // Folding equation hides InlineMath preview
        editor.setSelectedRange(NSRange(location: pos("E = mc^2"), length: 0))
        try await wait("equation preview") {
            editor.subviews.contains { $0.identifier?.rawValue == "InlineMathPreview" && !$0.isHidden }
        }
        let equationOffset = pos(#"\begin{equation}"#)
        editor.setSelectedRange(NSRange(location: pos("After eq"), length: 0))
        try await wait("equation source collapsed") { editor.folding.formulas.first?.showsSource == false }
        editor.displayIfNeeded()
        let equation = editor.folding.formulas.first!
        let fragment = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: equation.anchor), effectiveRange: nil)
        let formulaRow = fragment.offsetBy(dx: 0, dy: editor.textContainerOrigin.y)
        precondition(!editor.folding.visibleFoldControlRects(in: editor).contains { $0.midY >= formulaRow.minY && $0.midY <= formulaRow.maxY },
                     "A collapsed equation must not show an environment fold control")
        precondition(!editor.folding.clickIndicator(at: NSPoint(x: 6, y: formulaRow.midY), in: editor),
                     "The equation gutter must not apply a second fold")
        let preview = editor.subviews.first { $0.identifier?.rawValue == "InlineMathPreview" && !$0.isHidden }!
        let previewPoint = preview.convert(NSPoint(x: preview.bounds.midX, y: preview.bounds.midY), to: nil)
        let previewClick = NSEvent.mouseEvent(with: .leftMouseDown, location: previewPoint, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        preview.mouseDown(with: previewClick)
        try await wait("click on the equation reopens source") { editor.folding.formulas.first?.showsSource == true }
        precondition(!isHidden(#"\begin{equation}"#) && editor.selectedRange().location > equationOffset)
        print("PASS equation preview reopens its source without a competing gutter control")
        editor.performWriting(.fold, model: controller.model)
        try await wait("equation hidden after fold") {
            !editor.subviews.contains { $0.identifier?.rawValue == "InlineMathPreview" && !$0.isHidden }
        }
        precondition(isHidden(#"\end{equation}"#))

        // 3. Folding figure with inline math/citations clears folded items and keeps scrollbar/height stable
        var longLines: [String] = []
        for i in 1...80 {
            longLines.append("Line \(i): value $P \\ge 0.05$ and \\cite{ref\(i)}.")
            if i == 20 {
                longLines.append(#"\begin{figure}[htbp]"#)
                longLines.append(#"    \centering"#)
                longLines.append(#"    \includegraphics{fig.pdf}"#)
                longLines.append(#"    \caption{Result with $P \ge 0.05$ and \cite{smith2024}.}"#)
                longLines.append(#"\end{figure}"#)
                longLines.append("")
                longLines.append("Following line")
            }
        }
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: longLines.joined(separator: "\n"))
        try await wait("inline math rendered") { !editor.folding.inlineFormulas.isEmpty && !editor.folding.inlineCitations.isEmpty }
        let longNS = editor.string as NSString
        let figStart = longNS.range(of: #"\begin{figure}"#).location
        editor.scrollRangeToCenter(NSRange(location: figStart, length: 0))
        try await Task.sleep(for: .milliseconds(120))
        let scroll = editor.enclosingScrollView!
        let heightBefore = editor.frame.height
        let figGlyph2 = manager.glyphIndexForCharacter(at: figStart)
        let figFrag2 = manager.lineFragmentUsedRect(forGlyphAt: figGlyph2, effectiveRange: nil)
        let figClick = NSPoint(x: 8, y: editor.textContainerOrigin.y + figFrag2.midY)
        precondition(editor.folding.clickIndicator(at: figClick, in: editor), "Click should fold figure")
        try await Task.sleep(for: .milliseconds(120))
        let heightAfter = editor.frame.height
        let knobAfter = scroll.verticalScroller?.floatValue ?? 0
        // Only 4 lines (~96pt) were folded; height must not collapse from non-contiguous layout invalidation.
        precondition(heightBefore - heightAfter > 60 && heightBefore - heightAfter < 180,
                     "Expected local height change (~96pt), got before=\(heightBefore) after=\(heightAfter)")
        precondition(editor.folding.inlineFormulas.allSatisfy { !editor.folding.isFolded(at: $0.range.location) },
                     "Folded inline formulas must not remain active")
        precondition(editor.folding.inlineBadges.allSatisfy { !editor.folding.isFolded(at: $0.range.location) },
                     "Folded inline citations must not remain active")
        try await Task.sleep(for: .milliseconds(250))
        precondition(abs(editor.frame.height - heightAfter) < 0.5 && abs((scroll.verticalScroller?.floatValue ?? 0) - knobAfter) < 0.001,
                     "Scrollbar and editor height must stay steady after folding")

        // 4. Long (>1024 char) fold ending with `\end{figure}%` before `}` must keep `}` visible with valid width
        let macroCaption = String(repeating: "Columns represent exposures and outcomes ($P < 0.05$). ", count: 22)
        let macroDoc = """
        \\documentclass{article}
        \\newcommand{\\directionmatrix}[3]{%
            \\begin{figure}[htbp]
                \\centering
                \\includegraphics[width=\\linewidth]{figures/matrix_#1.pdf}
                \\caption{#2 \(macroCaption)}
                \\label{#3}
            \\end{figure}%
        }
        \\begin{document}
        After
        \\end{document}
        """
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: macroDoc)
        try await Task.sleep(for: .milliseconds(200))
        let macroNS = editor.string as NSString
        let macroBraceOffset = macroNS.range(of: "    \\end{figure}%\n}").location + "    \\end{figure}%\n".count
        editor.setSelectedRange(NSRange(location: pos(#"\begin{figure}"#), length: 0))
        editor.performWriting(.fold, model: controller.model)
        manager.ensureLayout(for: editor.textContainer!)
        let braceGlyph = manager.glyphIndexForCharacter(at: macroBraceOffset)
        let braceBounds = manager.boundingRect(forGlyphRange: NSRange(location: braceGlyph, length: 1), in: editor.textContainer!)
        let braceFrag = manager.lineFragmentRect(forGlyphAt: braceGlyph, effectiveRange: nil)
        let braceNewlineFrag = manager.lineFragmentRect(forGlyphAt: braceGlyph + 1, effectiveRange: nil)
        precondition(!manager.propertyForGlyph(at: braceGlyph).contains(.null)
                     && !manager.notShownAttribute(forGlyphAt: braceGlyph) && braceBounds.width > 1,
                     "Closing brace after folded environment must remain visible, got bounds=\(braceBounds)")
        precondition(abs(braceFrag.minY - braceNewlineFrag.minY) < 0.5,
                     "Closing brace must remain on its own line fragment, got \(braceFrag) vs \(braceNewlineFrag)")

        try await verifyMacroAtEndOfFile(in: editor)
        print("PASS interactive environment folding, nesting, gutter click, line numbers, math sync, scroll stability, and closing brace preservation")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await verifyAnimatedFormula(in: editor, window: window)
        }
    }

    @MainActor private static func verifyMacroAtEndOfFile(in editor: ManuscriptTextView) async throws {
        let source = #"""
        \newcommand{\directionmatrix}[3]{%
        \begin{figure}[htbp]
            \centering
            \includegraphics[width=\linewidth,height=0.60\paperwidth,keepaspectratio]{figures/matrix_#1.pdf}
            \caption{#2 Columns represent exposures and rows represent outcomes. Each cell displays five methods in columns from left to right. Red upward triangles indicate positive estimates and blue downward triangles indicate negative estimates; solid fill indicates $P$ value $<0.05$, and open triangles indicate $P$ value $\ge 0.05$. A double outline marks rejection of the goodness-of-fit test. Dashes indicate missing data, open circles indicate fewer than three observations, crosses indicate an unavailable fit, and diagonal cells are left blank.}
            \label{#3}
        \end{figure}%
        }
        """#
        let manager = editor.layoutManager!
        let container = editor.textContainer!
        for (lineBreak, trailingNewline) in [("\n", true), ("\n", false), ("\r\n", true)] {
            let macro = source.replacingOccurrences(of: "\n", with: lineBreak)
            let text = macro + (trailingNewline ? lineBreak : "")
            let brace = (macro as NSString).length - 1
            let block = TeXEnvironmentScanner.scan(text).first!
            precondition(NSMaxRange(block.foldRange) == brace, "The environment fold must end before the macro brace")
            editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: text)
            editor.setSelectedRange(NSRange(location: brace + 1, length: 0))
            editor.scrollRangeToCenter(block.openRange)
            try await wait("caption formulas at end of file") { editor.folding.inlineFormulas.count >= 3 }

            let openGlyph = manager.glyphIndexForCharacter(at: block.openRange.location)
            let openLine = manager.lineFragmentUsedRect(forGlyphAt: openGlyph, effectiveRange: nil)
            let click = NSPoint(x: 6, y: editor.textContainerOrigin.y + openLine.midY)
            precondition(editor.folding.clickIndicator(at: click, in: editor))
            try await wait("fold transition ended") { !editor.subviews.contains { $0.identifier?.rawValue == "EnvironmentFoldTransition" } }
            precondition(editor.folding.manuallyFoldedRanges == [block.foldRange])
            precondition(editor.string == text && editor.selectedRange().location == brace + 1)
            let braceGlyph = manager.glyphIndexForCharacter(at: brace)
            let braceRange = NSRange(location: braceGlyph, length: 1)
            let braceLine = manager.lineFragmentRect(forGlyphAt: braceGlyph, effectiveRange: nil)
            precondition(!manager.propertyForGlyph(at: braceGlyph).contains(.null)
                         && !manager.notShownAttribute(forGlyphAt: braceGlyph)
                         && manager.boundingRect(forGlyphRange: braceRange, in: container).width > 1,
                         "The macro brace must be drawable at end of file")
            let headerLine = manager.lineFragmentRect(forGlyphAt: openGlyph, effectiveRange: nil)
            precondition(abs(braceLine.minY - headerLine.maxY) < 0.5,
                         "The macro brace should follow the fold header, got \(headerLine) and \(braceLine) for \(lineBreak.debugDescription), trailing=\(trailingNewline)")
        }
    }

    @MainActor private static func verifyAnimatedFormula(in editor: ManuscriptTextView, window: NSWindow) async throws {
        let source = #"""
        \begin{figure}[htbp]
            \centering
            \caption{A workflow}
        \end{figure}

        混排 Input 42 · $P \ge 0.05$ and \cite{study} with $x_1^2$ after the fold.
        More content to preserve the surrounding line layout.
        """#
        let manager = editor.layoutManager!
        let sourceOffset = (source as NSString).range(of: #"$P \ge 0.05$"#).location
        let block = TeXEnvironmentScanner.scan(source).first!
        editor.reduceMotion = false

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            try await wait("projected formula") {
                editor.folding.inlineFormulas.count >= 2 && !editor.folding.inlineCitations.isEmpty
            }
            let formula = editor.folding.inlineFormulas.first { $0.range.location == sourceOffset }!
            func line(at offset: Int) -> NSRect {
                manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil)
            }
            let origin = editor.textContainerOrigin
            let glyph = manager.glyphIndexForCharacter(at: sourceOffset)
            let formulaLine = line(at: sourceOffset)
            let glyphPosition = manager.location(forGlyphAt: glyph)
            let formulaRect = NSRect(x: origin.x + formulaLine.minX + glyphPosition.x,
                                     y: origin.y + formulaLine.minY + glyphPosition.y - formula.baseline,
                                     width: formula.size.width, height: formula.size.height)
            let originalStripStart = origin.y + line(at: NSMaxRange(block.foldRange) - 1).maxY
            let click = NSPoint(x: 6, y: origin.y + line(at: block.openRange.location).midY)
            precondition(editor.folding.clickIndicator(at: click, in: editor))
            func checkStrip(_ key: String, formulaY: CGFloat) throws {
                guard let overlay = editor.subviews.first(where: { $0.identifier?.rawValue == "EnvironmentFoldTransition" }),
                      let strip = overlay.layer?.sublayers?.first(where: { $0.animation(forKey: key) != nil }),
                      let contents = strip.contents else { throw Failure("Missing \(key) strip for \(appearance)") }
                let texture = contents as! CGImage
                let scaleX = CGFloat(texture.width) / strip.bounds.width
                let scaleY = CGFloat(texture.height) / strip.bounds.height
                let region = NSRect(x: formulaRect.minX * scaleX, y: formulaY * scaleY,
                                    width: formulaRect.width * scaleX, height: formulaRect.height * scaleY).integral
                guard let sample = texture.cropping(to: region), hasVisibleInk(sample) else {
                    throw Failure("The moving \(key) strip omitted the inline formula under \(appearance)")
                }
            }
            let formulaY = formulaRect.minY - originalStripStart
            try checkStrip("foldBelowSlide", formulaY: formulaY)
            try await wait("fold transition ended") { !editor.subviews.contains { $0.identifier?.rawValue == "EnvironmentFoldTransition" } }
            precondition(editor.folding.clickIndicator(at: click, in: editor))
            try checkStrip("unfoldBelowSlide", formulaY: formulaY)
            try await wait("unfold transition ended") { !editor.subviews.contains { $0.identifier?.rawValue == "EnvironmentFoldTransition" } }
        }
        print("PASS inline formula ink is present in folding and unfolding strips in both appearances")
    }

    private static func hasVisibleInk(_ image: CGImage) -> Bool {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let values = stride(from: 0, to: context.bytesPerRow * image.height, by: 4).map { Int(bytes[$0]) }
        return (values.max() ?? 0) - (values.min() ?? 0) > 45
    }

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ description: String) { self.description = description } }

    @MainActor static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<180 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure("Timed out: \(label)")
    }
}
