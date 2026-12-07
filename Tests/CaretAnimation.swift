import AppKit
import QuartzCore

@main struct CaretAnimationTests {
    @MainActor static func main() {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.contains("--external-reload") {
                    try await verifyExternalFormulaReload()
                } else {
                    try await run()
                }
                exit(0)
            }
            catch { print(error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run() async throws {
        let controller = try ManuscriptWindow(file: nil, example: false)
        controller.showWindow(nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await wait("editor") { controller.model.editor?.window != nil }
        let editor = controller.model.editor!
        window.makeFirstResponder(editor)

        let source = "Hello world\nSecond line of LaTeX\nThird line"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.displayIfNeeded()
        try verifySourceAndLineNumbersAreDrawn(in: editor)

        func hostView() -> NSView? {
            editor.subviews.first { $0.identifier?.rawValue == "SmoothCaretHost" }
        }
        func caretLayer() -> CALayer? {
            hostView()?.layer?.sublayers?.first
        }

        try await wait("smooth caret host attached and visible") {
            editor.displayIfNeeded()
            guard let host = hostView(), !host.isHidden, let layer = caretLayer() else { return false }
            return layer.bounds.height > 10 && layer.bounds.width >= 2
        }
        let initialPosition = caretLayer()!.position
        print("PASS caret host attached at initial position \(initialPosition)")

        editor.setSelectedRange(NSRange(location: 18, length: 0))
        editor.displayIfNeeded()
        try await wait("caret moved to new line") {
            guard let layer = caretLayer() else { return false }
            return abs(layer.position.y - initialPosition.y) > 8
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(caretLayer()?.animation(forKey: "caretPosition") != nil, "Expected caretPosition glide animation")
        }
        print("PASS smooth glide animation triggered on caret movement")

        try await wait("breathing animation starts after idle") {
            caretLayer()?.animation(forKey: "caretBlink") != nil
        }
        print("PASS breathing fade animation starts after idle")

        editor.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait("typing resets blink to solid opacity") {
            guard let layer = caretLayer() else { return false }
            return layer.animation(forKey: "caretBlink") == nil && layer.opacity == 1
        }
        print("PASS typing resets breathing blink immediately")

        editor.setSelectedRange(NSRange(location: 0, length: 5))
        try await wait("caret hides when text is selected") {
            hostView()?.isHidden == true
        }
        print("PASS caret hides during range selection")

        editor.setSelectedRange(NSRange(location: 5, length: 0))
        try await wait("caret reappears when selection collapses") {
            hostView()?.isHidden == false
        }
        print("PASS caret reappears when selection collapses")

        window.makeFirstResponder(nil)
        try await wait("caret hides when resigning first responder") {
            hostView()?.isHidden == true
        }
        print("PASS caret hides on resignFirstResponder")

        // Verify vertical alignment at soft-wrapped line ends and trailing empty lines.
        window.makeFirstResponder(editor)
        let wrapped = String(repeating: "word ", count: 30) + "direct by MRcML-Family.\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: wrapped)
        let directLoc = (editor.string as NSString).range(of: "direct").location
        editor.setSelectedRange(NSRange(location: directLoc + 2, length: 0))
        try await wait("caret on wrapped line") { hostView()?.isHidden == false }
        let midLineTop = editor.fittedInsertionRect(NSRect(x: 100, y: editor.textContainerOrigin.y, width: 1, height: 24)).minY

        let manager = editor.layoutManager!
        let directGlyph = manager.glyphIndexForCharacter(at: directLoc)
        let directLine = manager.lineFragmentRect(forGlyphAt: directGlyph, effectiveRange: nil)
        let endOfWrappedLine = NSRect(x: 200, y: editor.textContainerOrigin.y + directLine.minY, width: 1, height: directLine.height)
        // Simulate upstream affinity where selectedRange points to "by" on the next line.
        let byLoc = (editor.string as NSString).range(of: "by MRcML").location
        editor.setSelectedRange(NSRange(location: byLoc, length: 0))
        let wrappedEndTop = editor.fittedInsertionRect(endOfWrappedLine).minY
        let expectedWrappedTop = editor.textContainerOrigin.y + directLine.minY + manager.location(forGlyphAt: directGlyph).y - (editor.typingAttributes[.font] as! NSFont).capHeight
        precondition(abs(wrappedEndTop - expectedWrappedTop.rounded()) < 0.5, "Wrapped-line end caret drifted: \(wrappedEndTop) vs \(expectedWrappedTop)")
        let extraTop = editor.fittedInsertionRect(NSRect(x: 30, y: editor.textContainerOrigin.y + 120, width: 1, height: 24)).minY
        precondition(abs((extraTop - 120) - (midLineTop)) < 0.5, "Trailing empty line caret drifted: \(extraTop - 120) vs \(midLineTop)")
        print("PASS caret vertical alignment on soft-wrapped ends and empty lines")

        // Verify moveToEndOfLine snaps tight before soft-wrap trailing space.
        var wrappedRange = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &wrappedRange)
        let firstLineEnd = manager.characterIndexForGlyph(at: NSMaxRange(wrappedRange) - 1) + 1
        let sourceNS = editor.string as NSString
        precondition(firstLineEnd < sourceNS.length && sourceNS.character(at: firstLineEnd - 1) == 32,
                     "Expected first line to soft-wrap after a trailing space")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.moveToEndOfLine(nil)
        precondition(editor.selectedRange().location == firstLineEnd - 1 && editor.selectionAffinity == .downstream,
                     "Expected caret tight before soft-wrap space, got \(editor.selectedRange().location) vs \(firstLineEnd - 1)")

        let secondLineText = "non-high-density lipoprotein cholesterol at both " + String(repeating: "x", count: 60) + "\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: secondLineText)
        var upperRange = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &upperRange)
        let upperEnd = manager.characterIndexForGlyph(at: NSMaxRange(upperRange) - 1) + 1
        let upperNS = editor.string as NSString
        precondition(upperEnd < upperNS.length && upperNS.character(at: upperEnd - 1) == 32,
                     "Expected wrapped upper line ending in space")
        var secondRange = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: NSMaxRange(upperRange), effectiveRange: &secondRange)
        let secondEnd = manager.characterIndexForGlyph(at: NSMaxRange(secondRange) - 1)
        editor.setSelectedRange(NSRange(location: secondEnd, length: 0))
        editor.moveUp(nil)
        precondition(editor.selectedRange().location == upperEnd - 1 && editor.selectionAffinity == .downstream,
                     "Expected moveUp to snap before soft-wrap space, got \(editor.selectedRange().location) vs \(upperEnd - 1)")

        let lineCap = secondRange.length
        let hyphenText = String(repeating: "a", count: max(1, lineCap - 10)) + " exposure-outcome pairs\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: hyphenText)
        let dashLoc = (editor.string as NSString).range(of: "-").location
        let dashLine = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: dashLoc), effectiveRange: nil)
        let afterDashLine = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: dashLoc + 1), effectiveRange: nil)
        precondition(dashLine.minY != afterDashLine.minY, "Expected wrap right after hyphen")
        editor.setSelectedRange(NSRange(location: dashLoc, length: 0))
        editor.moveRight(nil)
        precondition(editor.selectedRange().location == dashLoc + 1 && editor.selectionAffinity == .upstream,
                     "Expected moveRight to stop at exposure-|")
        editor.moveRight(nil)
        precondition(editor.selectedRange().location == dashLoc + 1 && editor.selectionAffinity == .downstream,
                     "Expected second moveRight to move to |outcome")
        editor.moveLeft(nil)
        precondition(editor.selectedRange().location == dashLoc + 1 && editor.selectionAffinity == .upstream,
                     "Expected moveLeft to step back to exposure-|")
        editor.moveLeft(nil)
        precondition(editor.selectedRange().location == dashLoc,
                     "Expected second moveLeft to move before '-'")

        // Verify the right textContainerInset margin routes hits to the editor.
        let rightStripPoint = NSPoint(x: editor.frame.maxX - 5, y: editor.textContainerOrigin.y + 12)
        precondition(editor.hitTest(rightStripPoint) === editor,
                     "Expected right textContainerInset margin to hit ManuscriptTextView")
        print("PASS soft-wrap line end snaps tight against last visible character")

        // Verify inline math stays expanded when the caret touches either boundary ($...$| or |$...$).
        let inlineText = "Before $S\\times S\\to S$ After\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: inlineText)
        let formulaStart = (editor.string as NSString).range(of: "$").location
        let formulaEnd = (editor.string as NSString).range(of: "$ After").location + 1
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("inline formula collapses when caret is away") {
            editor.folding.inlineFormulas.count == 1
        }
        editor.setSelectedRange(NSRange(location: formulaStart, length: 0))
        try await wait("inline formula expands at left edge") {
            editor.folding.inlineFormulas.isEmpty
        }
        editor.setSelectedRange(NSRange(location: formulaEnd, length: 0))
        editor.math?.refreshPreview()
        precondition(editor.folding.inlineFormulas.isEmpty, "Expected inline formula to stay expanded at right edge")
        editor.setSelectedRange(NSRange(location: formulaEnd + 1, length: 0))
        try await wait("inline formula collapses after leaving right edge") {
            editor.folding.inlineFormulas.count == 1
        }
        print("PASS inline formula expands at both left and right caret boundaries")

        // Verify per-token syntax highlighting inside math formulas ($c_1,c_2$ and $S\times S\to S$).
        let mathSample = "存在正数 $c_1,c_2$ 和 $S\\times S\\to S$。\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: mathSample)
        try await Task.sleep(for: .milliseconds(150))
        func fgColor(at offset: Int) -> NSColor? {
            editor.layoutManager?.temporaryAttributes(atCharacterIndex: offset, effectiveRange: nil)[.foregroundColor] as? NSColor
        }
        let c1Start = (editor.string as NSString).range(of: "$c_1").location
        let timesStart = (editor.string as NSString).range(of: "\\times").location
        precondition(fgColor(at: c1Start) == PaperPalette.mathDelimiter, "Expected $ delimiter color")
        precondition(fgColor(at: c1Start + 1) == PaperPalette.math, "Expected variable math color")
        precondition(fgColor(at: c1Start + 2) == PaperPalette.command, "Expected '_' operator color")
        precondition(fgColor(at: c1Start + 3) == PaperPalette.mathNumber, "Expected '1' number color")
        precondition(fgColor(at: timesStart) == PaperPalette.mathCommand, "Expected \\times command color")
        print("PASS math token syntax highlighting applies distinct colors")

        // Verify align* with \qedhere renders cleanly instead of failing KaTeX.
        let qedAlign = "于是\n\\begin{align*}\n  \\frac{\\psi''(\\alpha^*)}{v_2} = o_p(1). \\qedhere\n\\end{align*}\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: qedAlign)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("align* with qedhere renders and collapses") {
            editor.folding.formulas.first?.showsSource == false
                && editor.subviews.contains { $0.identifier?.rawValue == "InlineMathPreview" && !$0.isHidden }
        }
        print("PASS align* with \\qedhere renders in place")

        try await verifyInlineFormulaReflow(in: editor, window: window)
        try await verifyExternalFormulaReload()
    }

    @MainActor static func verifySourceAndLineNumbersAreDrawn(in editor: ManuscriptTextView) throws {
        guard let scroll = editor.enclosingScrollView, let ruler = editor.lineNumbers,
              let bitmap = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) else {
            throw Failure("Missing source scroll view or line number ruler")
        }
        scroll.cacheDisplay(in: scroll.bounds, to: bitmap)

        // Detect the painted glyphs themselves. Text storage and layout still work when the ruler paints over them.
        func hasInk(in rect: NSRect, from view: NSView) -> Bool {
            let region = scroll.convert(rect, from: view).intersection(scroll.bounds)
            let scaleX = CGFloat(bitmap.pixelsWide) / scroll.bounds.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / scroll.bounds.height
            let top = scroll.isFlipped ? region.minY - scroll.bounds.minY : scroll.bounds.maxY - region.maxY
            let x = Int((region.minX - scroll.bounds.minX) * scaleX)
            let y = Int(top * scaleY)
            var darkest: CGFloat = 1
            var brightest: CGFloat = 0
            for row in y..<(y + Int(region.height * scaleY)) {
                for column in x..<(x + Int(region.width * scaleX)) {
                    guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { continue }
                    darkest = min(darkest, color.redComponent)
                    brightest = max(brightest, color.redComponent)
                }
            }
            return brightest - darkest > 0.3
        }

        let origin = editor.textContainerOrigin
        let source = NSRect(x: origin.x + 14, y: origin.y, width: 90, height: 23)
        let rulerTop = ruler.convert(NSPoint(x: 0, y: origin.y), from: editor).y
        let number = NSRect(x: ruler.bounds.maxX - 23, y: rulerTop, width: 19, height: 23)
        guard hasInk(in: source, from: editor), hasInk(in: number, from: ruler) else {
            throw Failure("Source text and line numbers must both be visible in the rendered scroll view")
        }
        print("PASS source text and line numbers are both rendered")
    }

    @MainActor static func verifyExternalFormulaReload() async throws {
        guard let engine = Typesetter.executable("pdflatex"), Typesetter.executable("synctex") != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("YanYe-FormulaReload-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("main.tex")
        let preamble = #"""
        \documentclass{article}
        \newcommand{\cutoff}{\(P<0.05\)}
        \begin{document}
        """# + "\n"
        let formulaLine = #"Threshold \cutoff\ with estimate \(5\times10^{-8}\)."# + "\n"
        let tail = String(repeating: "% Ignored padding for the large-document path.\n", count: 1500) + "\\end{document}\n"
        let first = preamble + "Results before the external changes.\n" + formulaLine + tail

        func build() async throws {
            try await Task.detached {
                let process = Process()
                process.executableURL = engine
                process.currentDirectoryURL = folder
                process.arguments = ["-synctex=1", "-interaction=batchmode", "-halt-on-error", "./main.tex"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                precondition(process.terminationStatus == 0, "External TeX build failed")
            }.value
        }

        try first.write(to: source, atomically: true, encoding: .utf8)
        try await build()
        let controller = try ManuscriptWindow(file: source, example: false)
        controller.showWindow(nil)
        defer { controller.close() }
        let model = controller.model
        func resultFormulas(in editor: ManuscriptTextView) -> [SourceFolding.InlineLayout] {
            let resultLine = (editor.string as NSString).range(of: formulaLine)
            return editor.folding.inlineFormulas.filter { NSLocationInRange($0.range.location, resultLine) }
        }
        try await wait("initial external preview and inline formulas") {
            model.syncDocument != nil && model.editor.map { resultFormulas(in: $0).count } == 2
        }
        let editor = model.editor!
        let initial = resultFormulas(in: editor)

        for pass in 1...2 {
            var changed = first
            for edit in 1...5 {
                let insert = String(repeating: "Updated comparison results, edition \(pass).\n", count: pass * 4 + edit)
                changed = preamble + insert + formulaLine + tail.replacingOccurrences(of: "padding", with: "comments")
                try changed.write(to: source, atomically: true, encoding: .utf8)
            }
            try await build()
            try await wait("external source revision \(pass)") { editor.string == changed }
            let reloaded = resultFormulas(in: editor)
            guard reloaded.count == initial.count else {
                throw Failure("Cached formulas disappeared when the external source became visible")
            }
            for (previous, current) in zip(initial, reloaded) {
                let currentText = (changed as NSString).substring(with: current.range)
                precondition(current.range.location > previous.range.location)
                precondition(formulaLine.contains(currentText) && current.image === previous.image,
                             "Expected cached inline math at the updated source ranges")
            }
        }
        print("PASS external batch rewrites reuse inline formulas at their updated offsets")
    }

    @MainActor static func verifyInlineFormulaReflow(in editor: ManuscriptTextView, window: NSWindow) async throws {
        let source = #"""
        \newcommand{\cutoff}{\(P\) value \(<5\times10^{-8}\)}
        \begin{document}
        \caption{Estimates for all ordered pairs reaching \cutoff\ at either screening threshold. Test results apply when \(P\) value \(<0.05\).}
        \end{document}
        """#
        let caption = (source as NSString).range(of: #"\caption"#).location
        let manager = editor.layoutManager!
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let height = window.contentView!.bounds.height
        window.setContentSize(NSSize(width: 1380, height: height))

        func positions() -> [NSRect] {
            editor.folding.inlineFormulas.filter { $0.range.location > caption }.map { formula in
                let glyph = manager.glyphIndexForCharacter(at: formula.range.location)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let position = manager.location(forGlyphAt: glyph)
                let origin = editor.textContainerOrigin
                return NSRect(x: origin.x + line.minX + position.x,
                              y: origin.y + line.minY + position.y - formula.baseline,
                              width: formula.size.width, height: formula.size.height)
            }
        }

        func layersMatch(_ expected: [NSRect]) -> Bool {
            let host = editor.subviews.first { $0.identifier?.rawValue == "InlineFormulaLayerHost" }
            guard expected.count == 3, let host, !host.isHidden, let layers = host.layer?.sublayers else { return false }
            return expected.allSatisfy { rect in
                layers.contains { layer in
                    !layer.isHidden && abs(layer.frame.minX - rect.minX) < 0.5
                        && abs(layer.frame.minY - rect.minY) < 0.5
                        && abs(layer.frame.width - rect.width) < 0.5
                        && abs(layer.frame.height - rect.height) < 0.5
                }
            }
        }

        try await wait("inline formula layers match the wide layout") { layersMatch(positions()) }
        let wide = positions()
        let visibleTop = editor.visibleRect.minY
        window.setContentSize(NSSize(width: 900, height: height))
        try await wait("inline formula layers follow soft wraps after narrowing the editor") {
            let narrow = positions()
            return narrow.last?.minY != wide.last?.minY && layersMatch(narrow)
        }
        precondition(editor.visibleRect.minY == visibleTop, "Expected reflow without scrolling")
        print("PASS inline formula layers follow soft wraps without scrolling")

        let narrow = positions()
        let text = source as NSString
        let previousLine = text.lineRange(for: text.range(of: #"\begin{document}"#))
        let block = SourceFolding.FormulaLayout(range: previousLine, anchor: NSMaxRange(previousLine) - 1,
                                               height: 46, showsSource: true)
        editor.folding.setFormulas([block], in: editor)
        try await wait("inline formula layers follow the height of an earlier block") {
            let shifted = positions()
            return shifted.last?.minY != narrow.last?.minY && layersMatch(shifted)
        }
        print("PASS inline formula layers follow earlier block height changes")
    }

    struct Failure: Error, CustomStringConvertible { let description: String; init(_ description: String) { self.description = description } }

    @MainActor static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<180 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("Timed out: \(label)")
    }
}
