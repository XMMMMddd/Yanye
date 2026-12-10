import AppKit
import PDFKit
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
                } else if CommandLine.arguments.contains("--inline-scroll") {
                    try await verifyInlineFormulaScroll()
                } else if CommandLine.arguments.contains("--caret-input-only") {
                    try await run(inputOnly: true)
                } else {
                    try await run()
                    try await verifyInlineFormulaScroll()
                }
                exit(0)
            }
            catch { print(error); exit(1) }
        }
        app.run()
    }

    @MainActor static func run(inputOnly: Bool = false) async throws {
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
        func verifyCaretTracksSelection(_ action: String) throws {
            guard let layer = caretLayer(), let presented = layer.presentation(), hostView()?.isHidden == false else {
                throw Failure("No visible caret after \(action)")
            }
            let geometryAnimations = (layer.animationKeys() ?? []).filter { $0 != "caretBlink" }
            guard geometryAnimations.isEmpty, hypot(presented.position.x - layer.position.x,
                                                     presented.position.y - layer.position.y) < 0.5,
                  presented.bounds == layer.bounds else {
                throw Failure("Visible caret trailed its TextKit position after \(action)")
            }
        }
        try await Task.sleep(for: .milliseconds(32))
        try verifyCaretTracksSelection("moving to another line")

        func press(_ characters: String, keyCode: UInt16, repeating: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: repeating, keyCode: keyCode)!
            editor.keyDown(with: event)
            window.displayIfNeeded()
        }

        var lastPosition = caretLayer()!.position
        for index in 0..<8 {
            let location = editor.selectedRange().location
            press("x", keyCode: 7)
            try await Task.sleep(for: .milliseconds(32))
            precondition(editor.selectedRange().location == location + 1 && caretLayer()!.position.x > lastPosition.x)
            try verifyCaretTracksSelection("typing character \(index + 1)")
            lastPosition = caretLayer()!.position
        }
        for (characters, keyCode, step) in [("\u{F702}", UInt16(123), -1), ("\u{F703}", UInt16(124), 1)] {
            for index in 0..<4 {
                let location = editor.selectedRange().location
                press(characters, keyCode: keyCode, repeating: index > 0)
                try await Task.sleep(for: .milliseconds(32))
                precondition(editor.selectedRange().location == location + step)
                precondition((caretLayer()!.position.x - lastPosition.x) * CGFloat(step) > 0)
                try verifyCaretTracksSelection("repeating and reversing the arrow key")
                lastPosition = caretLayer()!.position
            }
        }
        print("PASS rendered caret tracks typing, held arrows, reversal, and line changes without position animation")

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

        if inputOnly { return }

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

        let longWord = String(repeating: "x", count: 200)
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: longWord)
        var fullRow = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &fullRow)
        let columnCount = fullRow.length
        precondition(columnCount > 12 && columnCount < longWord.count, "Expected the long word to fill several rows")
        let wide = String(longWord.prefix(columnCount))
        let middle = "tiny "
        let threeRows = wide + " " + middle + wide + "\n"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: threeRows)
        let middleStart = wide.count + 1
        let middleEnd = middleStart + middle.count - 1
        let thirdStart = middleEnd + 1
        var middleRow = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: middleStart, effectiveRange: &middleRow)
        precondition(middleRow == NSRange(location: middleStart, length: middle.count),
                     "Expected a short soft-wrapped row between two full rows")

        let column = columnCount - 2
        editor.setSelectedRange(NSRange(location: thirdStart + column, length: 0))
        press("\u{F700}", keyCode: 126)
        precondition(editor.selectedRange().location == middleEnd && editor.selectionAffinity == .downstream,
                     "Expected up arrow to land before the space at the soft wrap")
        press("\u{F700}", keyCode: 126, repeating: true)
        precondition(editor.selectedRange().location == column, "Expected held up arrow to recover the original column")
        press("\u{F701}", keyCode: 125)
        precondition(editor.selectedRange().location == middleEnd && editor.selectionAffinity == .downstream,
                     "Expected down arrow to land before the space at the soft wrap")
        press("\u{F701}", keyCode: 125, repeating: true)
        precondition(editor.selectedRange().location == thirdStart + column,
                     "Expected held down arrow to recover the original column")
        editor.setSelectedRange(NSRange(location: middleStart + 2, length: 0))
        press("\u{F700}", keyCode: 126)
        precondition(editor.selectedRange().location == 2, "Expected normal movement at a column inside the destination row")

        let hyphenText = String(repeating: "a", count: columnCount - " exposure-".count) + " exposure-outcome pairs\n"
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
        let initialPDF = model.pdfData

        for pass in 1...2 {
            var changed = first
            for edit in 1...5 {
                let insert = String(repeating: "Updated comparison results, edition \(pass).\n", count: pass * 4 + edit)
                changed = preamble + insert + formulaLine + tail.replacingOccurrences(of: "padding", with: "comments")
                try changed.write(to: source, atomically: true, encoding: .utf8)
            }
            try await wait("external source revision \(pass)") { editor.string == changed }
            if pass == 1 {
                precondition(model.pdfData == initialPDF, "Source should reload before a PDF is rebuilt")
            }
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
            try await build()
        }
        print("PASS external rewrites refresh the editor before PDF output and reuse inline formulas")

        let included = folder.appendingPathComponent("section.tex")
        try "Original section\n".write(to: included, atomically: true, encoding: .utf8)
        precondition(model.openBuffer(included))
        precondition(model.openBuffer(source))
        try "Rewritten section\n".write(to: included, atomically: true, encoding: .utf8)
        precondition(model.openBuffer(included))
        precondition(model.text == "Rewritten section\n", "Reopening a cached source must read the latest disk version")
        precondition(model.openBuffer(source))

        if Typesetter.executable("latexmk") != nil {
            let marker = "Latest source for the internal build"
            let latest = preamble + marker + ".\n" + formulaLine + tail
            try latest.write(to: source, atomically: true, encoding: .utf8)
            model.recipe = .latexmk(.pdfLaTeX)
            model.compile()
            precondition(model.text == latest, "Compile must refresh the active source before launching TeX")
            try await wait("latest source and internal build agree") {
                guard editor.string == latest, model.buildState == .success, let data = model.pdfData else { return false }
                return PDFDocument(data: data)?.string?.contains(marker) == true
            }
            print("PASS compiling immediately after an external rewrite uses the same text as the editor")
        }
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

        let defaults = UserDefaults.standard
        let savedFontName = defaults.object(forKey: "EditorFontName")
        let savedFontSize = defaults.object(forKey: "EditorFontSize")
        let savedJustified = defaults.object(forKey: "EditorJustifiedAlignment")
        let savedFoldsCitations = defaults.object(forKey: "EditorFoldsCitations")
        let savedRendersSymbols = defaults.object(forKey: "EditorRendersProseSymbols")
        defer {
            SourceTypography.shared.reset()
            if let savedFontName { defaults.set(savedFontName, forKey: "EditorFontName") } else { defaults.removeObject(forKey: "EditorFontName") }
            if let savedFontSize { defaults.set(savedFontSize, forKey: "EditorFontSize") } else { defaults.removeObject(forKey: "EditorFontSize") }
            if let savedJustified { defaults.set(savedJustified, forKey: "EditorJustifiedAlignment") } else { defaults.removeObject(forKey: "EditorJustifiedAlignment") }
            if let savedFoldsCitations { defaults.set(savedFoldsCitations, forKey: "EditorFoldsCitations") } else { defaults.removeObject(forKey: "EditorFoldsCitations") }
            if let savedRendersSymbols { defaults.set(savedRendersSymbols, forKey: "EditorRendersProseSymbols") } else { defaults.removeObject(forKey: "EditorRendersProseSymbols") }
        }
        let beforeFontSwitch = positions()
        SourceTypography.shared.setFontName(SourceTypography.systemMonospacedID)
        try await wait("inline formula layers follow editor font changes at the same size") {
            let afterFontSwitch = positions()
            return afterFontSwitch != beforeFontSwitch && layersMatch(afterFontSwitch)
        }
        print("PASS inline formula layers follow editor font changes at the same size")

        // Verify justified alignment toggle updates paragraph style, TextKit layout, and inline formula layers.
        func firstWrappedLineUsedWidth() -> CGFloat {
            let layout = editor.layoutManager!
            let container = editor.textContainer!
            layout.ensureLayout(for: container)
            let range = (editor.string as NSString).range(of: #"\caption{Estimates"#)
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            return layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).width
        }
        let naturalLineWidth = firstWrappedLineUsedWidth()
        SourceTypography.shared.setJustified(true)
        try await wait("justified alignment updates editor layout and inline formula layers") {
            let paragraph = editor.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            let typingParagraph = editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle
            guard editor.alignment == .justified,
                  paragraph?.alignment == .justified,
                  typingParagraph?.alignment == .justified,
                  defaults.object(forKey: "EditorJustifiedAlignment") as? Bool == true else { return false }
            let justifiedWidth = firstWrappedLineUsedWidth()
            return justifiedWidth > naturalLineWidth + 2 && layersMatch(positions())
        }
        print("PASS justified alignment updates layout, attributes, persistence, and inline formula layers")

        SourceTypography.shared.setJustified(false)
        try await wait("disabling justified alignment restores natural alignment") {
            let paragraph = editor.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            let restoredWidth = firstWrappedLineUsedWidth()
            return editor.alignment == .natural
                && paragraph?.alignment == .natural
                && abs(restoredWidth - naturalLineWidth) < 0.5
                && layersMatch(positions())
        }
        print("PASS disabling justified alignment restores natural alignment")

        // Verify citation and cross-reference collapsing, hover/caret/click expansion, and setting toggle alongside inline math.
        SourceTypography.shared.setFoldsCitations(true)
        let citationSample = #"""
        \begin{document}
        Associations~\cite{burgess2013ivw,bowden2015,bowden2016,ye2021divw} (Table~\ref{tab:strict-associations}), and \(P < 0.05\) in \cref{fig:a,fig:b} or~\citep{smith2020}.
        \end{document}
        """#
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: citationSample)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        window.makeFirstResponder(editor)
        try await wait("citations and references collapse into inline badges alongside inline math") {
            editor.displayIfNeeded()
            return editor.folding.inlineCitations.count == 2
                && editor.folding.inlineReferences.count == 2
                && editor.folding.inlineFormulas.count == 1
        }
        let firstCitation = editor.folding.inlineCitations[0]
        let firstReference = editor.folding.inlineReferences[0]
        let pillWidth = firstCitation.size.width
        precondition(pillWidth > 20 && pillWidth < 120, "Unexpected citation pill width: \(pillWidth)")
        precondition(firstReference.size.width > 20 && firstReference.size.width < 120,
                     "Unexpected reference pill width: \(firstReference.size.width)")

        // Hovering without clicking must not expand or reflow the line; clicking expands and keeps expanded by caret.
        let refGlyph = manager.glyphIndexForCharacter(at: firstReference.range.location)
        let refLine = manager.lineFragmentRect(forGlyphAt: refGlyph, effectiveRange: nil)
        let refLoc = manager.location(forGlyphAt: refGlyph)
        let refCenter = NSPoint(
            x: editor.textContainerOrigin.x + refLine.minX + refLoc.x + firstReference.size.width * 0.5,
            y: editor.textContainerOrigin.y + refLine.minY + refLoc.y - firstReference.baseline + firstReference.size.height * 0.5
        )
        editor.mouseMoved(with: NSEvent.mouseEvent(
            with: .mouseMoved, location: editor.convert(refCenter, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        )!)
        try await Task.sleep(for: .milliseconds(90))
        precondition(editor.folding.inlineReferences.count == 2,
                     "Hovering must keep collapsed references stable until clicked or entered by caret")

        editor.mouseDown(with: NSEvent.mouseEvent(
            with: .leftMouseDown, location: editor.convert(refCenter, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!)
        try await wait("clicking collapsed reference expands it inside braces") {
            editor.selectedRange().location == firstReference.body.location
                && editor.folding.inlineReferences.count == 1
        }
        // Moving mouse away after clicking must NOT collapse it while caret stays inside.
        editor.mouseMoved(with: NSEvent.mouseEvent(
            with: .mouseMoved, location: editor.convert(NSPoint(x: 4, y: 4), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        )!)
        try await Task.sleep(for: .milliseconds(50))
        precondition(editor.folding.inlineReferences.count == 1,
                     "Moving mouse away must not collapse reference while caret is inside")

        // Caret entry via arrow key at left boundary expands citation inside {...}.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("caret away from reference collapses it again") {
            editor.folding.inlineReferences.count == 2
        }
        let citationGlyph = manager.glyphIndexForCharacter(at: firstCitation.range.location)
        let citationLine = manager.lineFragmentRect(forGlyphAt: citationGlyph, effectiveRange: nil)
        let citationLoc = manager.location(forGlyphAt: citationGlyph)
        let pillCenter = NSPoint(
            x: editor.textContainerOrigin.x + citationLine.minX + citationLoc.x + firstCitation.size.width * 0.5,
            y: editor.textContainerOrigin.y + citationLine.minY + citationLoc.y - firstCitation.baseline + firstCitation.size.height * 0.5
        )
        let hoverWindowPoint = editor.convert(pillCenter, to: nil)
        editor.setSelectedRange(NSRange(location: firstCitation.range.location, length: 0))
        try await wait("caret at citation left edge expands citation") {
            editor.folding.inlineCitations.count == 1
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("caret away from citation collapses it again") {
            editor.folding.inlineCitations.count == 2
        }
        editor.setSelectedRange(NSRange(location: firstCitation.range.location - 1, length: 0))
        editor.moveRight(nil)
        try await wait("moving right onto citation left boundary expands it") {
            editor.selectedRange().location == firstCitation.range.location
                && editor.folding.inlineCitations.count == 1
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("caret away from citation collapses it again") {
            editor.folding.inlineCitations.count == 2
        }
        let clickEvent = NSEvent.mouseEvent(
            with: .leftMouseDown, location: hoverWindowPoint, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
        editor.mouseDown(with: clickEvent)
        try await wait("clicking collapsed citation places caret inside braces and expands it") {
            editor.selectedRange().location == firstCitation.body.location
                && editor.folding.inlineCitations.count == 1
        }

        // Setting toggle disables and re-enables citation & reference folding.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        SourceTypography.shared.setFoldsCitations(false)
        try await wait("disabling citation folding expands all citations and references") {
            editor.folding.inlineCitations.isEmpty && editor.folding.inlineReferences.isEmpty
        }
        SourceTypography.shared.setFoldsCitations(true)
        try await wait("re-enabling citation folding collapses all citations and references") {
            editor.folding.inlineCitations.count == 2 && editor.folding.inlineReferences.count == 2
        }
        print("PASS citation and reference collapsing, hover/caret expansion, and setting toggle")

        // Verify escaped prose symbol rendering (\% -> %, \& -> &, -- -> –, --- -> —, ``/'' -> “/”, \ldots -> …, \textdegree -> °).
        SourceTypography.shared.setRendersProseSymbols(true)
        let symbolSample = ##"""
        \usepackage{a--b}
        \begin{document}
        IVW (-0.166, 95\% CI), A \& B, \$10, \#1, foo\_bar, 2015--2020---and ``quote'' \ldots{} 37\textdegree{} (Table~\ref{tab:a--b}). \\% comment \% ignored
        \end{document}
        """##
        let symbolMap = TeXMathMap(symbolSample)
        let scannedSymbols = ProseSymbolScanner.items(in: symbolMap).map(\.symbol)
        let expectedSymbols = ["%", "&", "$", "#", "_", "–", "—", "“", "”", "…", "°"]
        precondition(scannedSymbols == expectedSymbols, "Expected \(expectedSymbols), got \(scannedSymbols)")

        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: symbolSample)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("prose symbols render inline alongside references") {
            editor.displayIfNeeded()
            return editor.folding.inlineSymbols.count == expectedSymbols.count
                && editor.folding.inlineReferences.count == 1
        }
        let percentSymbol = editor.folding.inlineSymbols[0]
        editor.setSelectedRange(NSRange(location: percentSymbol.range.location, length: 0))
        try await wait("caret on \\% expands it back to raw source") {
            editor.folding.inlineSymbols.count == expectedSymbols.count - 1
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await wait("caret leaving \\% re-renders %") {
            editor.folding.inlineSymbols.count == expectedSymbols.count
        }
        SourceTypography.shared.setRendersProseSymbols(false)
        try await wait("disabling prose symbol rendering restores raw escapes") {
            editor.folding.inlineSymbols.isEmpty
        }
        SourceTypography.shared.setRendersProseSymbols(true)
        try await wait("re-enabling prose symbol rendering restores symbols") {
            editor.folding.inlineSymbols.count == expectedSymbols.count
        }
        print("PASS escaped prose symbols rendering, caret expansion, and setting toggle")
    }

    @MainActor static func verifyInlineFormulaScroll() async throws {
        let controller = try ManuscriptWindow(file: nil, example: false)
        controller.showWindow(nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        try await wait("scroll test editor") { controller.model.editor?.window != nil }
        let editor = controller.model.editor!
        let manager = editor.layoutManager!
        let scroll = editor.enclosingScrollView!
        let clip = scroll.contentView
        let storage = editor.textStorage!
        let heading = "Text before the results.\n"
        let paragraph = #"The screening threshold is \(P < 5\times 10^{-6}\), with a Bonferroni threshold of \(P < 3.31\times 10^{-5}\)."#
        let source = heading + String(repeating: paragraph + "\n", count: 500)
        editor.replace(NSRange(location: 0, length: storage.length), with: source)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())

        func visibleFormulaRects() -> [NSRect] {
            let origin = editor.textContainerOrigin
            let viewport = editor.visibleRect.insetBy(dx: 0, dy: 2)
            let container = editor.textContainer!
            let area = NSRect(x: 0, y: max(0, viewport.minY - origin.y), width: container.size.width, height: viewport.height)
            let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: area, in: container)
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            return editor.folding.inlineFormulas.prefix(while: { $0.range.location < NSMaxRange(characters) })
                .filter { $0.range.location >= characters.location }.compactMap { formula in
                    let glyph = manager.glyphIndexForCharacter(at: formula.range.location)
                    let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let point = manager.location(forGlyphAt: glyph)
                    let rect = NSRect(x: origin.x + line.minX + point.x, y: origin.y + line.minY + point.y - formula.baseline,
                                      width: formula.size.width, height: formula.size.height)
                    return viewport.contains(rect) ? rect : nil
                }
        }

        func layersMatchVisibleText() -> Bool {
            let rects = visibleFormulaRects()
            let host = editor.subviews.first { $0.identifier?.rawValue == "InlineFormulaLayerHost" }
            guard rects.count >= 4, let host, !host.isHidden, let layers = host.layer?.sublayers else { return false }
            return rects.allSatisfy { rect in
                layers.contains { !$0.isHidden && abs($0.frame.minX - rect.minX) < 0.5
                    && abs($0.frame.minY - rect.minY) < 0.5 && $0.frame.size == rect.size }
            }
        }

        try await wait("inline formula layers match before scrolling") {
            editor.displayIfNeeded()
            return layersMatchVisibleText()
        }
        let firstFormula = editor.folding.inlineFormulas[0]
        let firstGlyph = manager.glyphIndexForCharacter(at: firstFormula.range.location)
        let firstLineY = manager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil).minY
        let oldScrollTop = clip.bounds.minY
        // Simulate TextKit reflowing text above the formulas without changing the formula ranges.
        let headingStyle = (storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle)
            .mutableCopy() as! NSMutableParagraphStyle
        headingStyle.maximumLineHeight += 11
        headingStyle.minimumLineHeight += 11
        storage.addAttribute(.paragraphStyle, value: headingStyle, range: NSRange(location: 0, length: heading.utf16.count))
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -18, wheel2: 0, wheel3: 0)!
        editor.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        try await wait("small wheel scroll moves the source") { clip.bounds.minY > oldScrollTop }
        try await wait("reflowed inline formula layers match after the wheel scroll") {
            let lineY = manager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil).minY
            return lineY > firstLineY && layersMatchVisibleText()
        }
        print("PASS inline formula layers follow TextKit reflow during a small wheel scroll")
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
