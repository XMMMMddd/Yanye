import AppKit
import WebKit

@main struct BlockFormulaTyping {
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
        let controller = try ManuscriptWindow(file: nil, example: false, template: .notes)
        controller.showWindow(nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await wait("editor") { controller.model.editor?.window != nil }
        let editor = controller.model.editor!
        window.makeFirstResponder(editor)
        precondition(editor.string == ManuscriptTemplate.notes.source)
        let source = "Before\n\n$$\nf(x) = d\n$$\n\n" + #"\subsection{Conventional MR comparators}"# + "\nAfter"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
        func position(_ needle: String) -> Int { (editor.string as NSString).range(of: needle).location }
        editor.setSelectedRange(NSRange(location: position("d\n") + 1, length: 0))
        func visible() -> WKWebView? {
            editor.subviews.first { $0.identifier?.rawValue == "InlineMathPreview" && !$0.isHidden } as? WKWebView
        }
        try await wait("initial formula") { visible() != nil && editor.folding.formulas.first?.showsSource == true }
        let manager = editor.layoutManager!
        func y(_ needle: String) -> CGFloat {
            manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: position(needle)), effectiveRange: nil).minY
        }
        let view = visible()!
        let originalY = y("Conventional")
        let originalCaretLine = y("f(x)")
        let originalFrame = view.frame
        func stable(_ label: String) throws {
            guard visible() === view, view.frame == originalFrame,
                  abs(y("Conventional") - originalY) < 1, y("f(x)") == originalCaretLine,
                  editor.folding.formulas.first?.showsSource == true else {
                throw Failure("\(label): visible=\(visible() != nil), frame=\(view.frame) vs \(originalFrame), text y=\(y("Conventional")) vs \(originalY)")
            }
        }
        for char in "ffafafa)" {
            editor.insertText(String(char), replacementRange: NSRange(location: NSNotFound, length: 0))
            try stable("immediately after \(char)")
            try await Task.sleep(for: .milliseconds(35))
            try stable("after \(char) settled")
        }
        func content() async -> String {
            (try? await view.evaluateJavaScript("document.querySelector('#formula .katex-html')?.textContent")) as? String ?? ""
        }
        try await Task.sleep(for: .milliseconds(300))
        let beforeInvalid = await content()
        precondition(beforeInvalid.contains("dffafafa"))
        for _ in 0..<3 {
            editor.deleteBackward(nil)
            try stable("after backspace")
        }
        try await Task.sleep(for: .milliseconds(300))
        let beforeIncompleteCommand = await content()
        editor.insertText(#"\frac{"#, replacementRange: NSRange(location: NSNotFound, length: 0))
        try stable("immediately after incomplete command")
        try await Task.sleep(for: .milliseconds(300))
        try stable("after incomplete command settled")
        let afterInvalid = await content()
        precondition(beforeIncompleteCommand == afterInvalid)
        editor.insertText("1}{2}", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(350))
        let html = try await view.evaluateJavaScript("document.querySelector('#formula .katex')?.outerHTML") as? String
        precondition(html?.contains("mfrac") == true)
        print("PASS live dollar block typing, invalid intermediate TeX, and recovery")
        editor.setSelectedRange(NSRange(location: position("Conventional"), length: 0))
        try await wait("formula collapses outside the caret") { editor.folding.formulas.first?.showsSource == false }
        precondition(visible() === view)
        print("PASS leaving formula collapses the source with the current preview")

        let empty = "Before\n\n$$\n\n$$\n\nAfter"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: empty)
        editor.setSelectedRange(NSRange(location: position("$$\n\n") + 3, length: 0))
        let emptyY = y("After")
        precondition(editor.folding.formulas.first?.showsSource == true)
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait("first character renders") { visible() != nil }
        precondition(y("After") == emptyY)
        editor.deleteBackward(nil)
        try await wait("deleted expression clears old ink") { visible() == nil }
        precondition(y("After") == emptyY && editor.string == empty)
        print("PASS empty editing row stays in place during first input and deletion")

        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        let cases = "Before\n\n$$\nx = y^{2} + \\begin{cases}\nx\n\n\\end{cases}\n$$\n\nAfter"
        let blankLines = "Before\n\n$$\nff" + String(repeating: "\n", count: 12) + "$$"
        let longDocument = blankLines + "\n" + String(repeating: "% background parsing in a long document\n", count: 1100)
        for (label, source, marker) in [("cases", cases, "\n\\end{cases}"), ("end of file", blankLines, "\n$$"),
                                        ("long document", longDocument, "\n$$")] {
            editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
            let caret = (source as NSString).range(of: marker, options: .backwards).location
            editor.setSelectedRange(NSRange(location: caret, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            try await wait("editing formula in \(label)") { visible() != nil && editor.folding.formulas.first?.showsSource == true }
            let preview = visible()!
            let background = try await preview.evaluateJavaScript("getComputedStyle(document.documentElement).backgroundColor") as? String
            precondition(background == "rgba(0, 0, 0, 0)" && preview.underPageBackgroundColor.alphaComponent == 0)
            func closingLine() -> NSRect {
                let closing = (editor.string as NSString).range(of: "$$", options: .backwards)
                let glyph = manager.glyphIndexForCharacter(at: closing.location)
                precondition(!manager.propertyForGlyph(at: glyph).contains(.null))
                return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
            for _ in 0..<3 {
                let previousLine = closingLine()
                let previousFrame = preview.frame
                editor.keyDown(with: enter)
                let delta = closingLine().minY - previousLine.minY
                guard visible() === preview, editor.folding.formulas.first?.showsSource == true,
                      delta > 0, abs(preview.frame.minY - (previousFrame.minY + delta)) < 0.5 else {
                    throw Failure("Return in \(label): the preview did not move with the closing delimiter")
                }
            }
            print("PASS closing dollar delimiters stay exposed during Return in \(label)")
        }

        let slash = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "/",
                                     charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44)!
        for (source, operand, selectOperand, expected, afterCaret) in [
            ("$A$", "A", false, #"$\frac{A}{}$"#, "}$"),
            ("$x+ABC+y$", "ABC", true, #"$x+\frac{ABC}{}+y$"#, "}+y$"),
            (#"$$\sqrt{\text{\$1}}$$"#, #"\sqrt{\text{\$1}}"#, false, #"$$\frac{\sqrt{\text{\$1}}}{}$$"#, "}$$"),
            ("$A$ prose $B$", "A$ prose $B", true, "$/$", "$"),
            ("chapter A", "A", false, "chapter A/", ""),
        ] {
            editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
            let range = (source as NSString).range(of: operand)
            editor.setSelectedRange(selectOperand ? range : NSRange(location: NSMaxRange(range), length: 0))
            editor.keyDown(with: slash)
            let output = expected as NSString
            let position = output.length - (afterCaret as NSString).length
            guard editor.string == expected, editor.selectedRange() == NSRange(location: position, length: 0) else {
                throw Failure("Slash after \(operand): got \(editor.string), caret \(editor.selectedRange()), expected \(expected) with caret at \(position)")
            }
        }
        print("PASS slash wraps the current atom or selection and leaves the caret in the denominator")

        let backspace = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
                                         charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)!
        func setSourceAndCaret(_ marked: String) -> (source: String, caret: Int) {
            let marker = (marked as NSString).range(of: "│")
            let source = (marked as NSString).replacingCharacters(in: marker, with: "")
            editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
            editor.setSelectedRange(NSRange(location: marker.location, length: 0))
            return (source, marker.location)
        }
        for (before, after) in [
            ("正文😀（│）尾", "正文😀尾"), ("x[│]y", "xy"), ("x{│}y", "xy"), ("([│])", "()"),
            ("$x+(│)$", "$x+$"), ("$ │$", ""), (#"\(│\)"#, ""),
            ("$$\n│\n$$", ""), ("\\begin{align*}\n│\n\\end{align*}", ""),
        ] {
            let (source, caret) = setSourceAndCaret(before)
            let reduction = source.utf16.count - after.utf16.count
            let expectedCaret = after.isEmpty ? 0 : caret - reduction / 2
            editor.keyDown(with: backspace)
            guard editor.string == after, controller.model.text == after,
                  editor.selectedRange() == NSRange(location: expectedCaret, length: 0) else {
                throw Failure("Pair deletion in \(before): got \(editor.string), caret \(editor.selectedRange())")
            }
        }
        for (before, after) in [
            ("A(│x)", "Ax)"), ("A(│]", "A]"), ("A( │)", "A()"),
            (#"\(│)"#, #"\)"#), (#"$\frac{A│x}{B}$"#, #"$\frac{x}{B}$"#),
            (#"% \frac{│}{}"#, #"% \frac}{}"#),
            (#"\verb|\frac{│}{}|"#, #"\verb|\frac}{}|"#),
        ] {
            _ = setSourceAndCaret(before)
            editor.keyDown(with: backspace)
            guard editor.string == after else { throw Failure("Native backspace in \(before): got \(editor.string)") }
        }
        _ = setSourceAndCaret("A(│)B")
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        editor.keyDown(with: backspace)
        precondition(editor.string == "A)B", "Backspace on a selection only deletes the selected text")

        _ = setSourceAndCaret("Mix 中（│）42")
        let undo = controller.model.undoManager
        undo.removeAllActions()
        undo.beginUndoGrouping()
        editor.deleteForward(nil)
        undo.endUndoGrouping()
        precondition(editor.string == "Mix 中42")
        undo.undo()
        guard editor.string == "Mix 中（）42", controller.model.text == editor.string else {
            throw Failure("Undo of pair deletion: got \(editor.string), caret \(editor.selectedRange())")
        }
        undo.redo()
        precondition(editor.string == "Mix 中42")
        print("PASS Backspace and Forward Delete remove empty pairs with one undo step")

        for (before, after) in [
            (#"$\frac{│}{}$"#, "$│ $"),
            (#"$$\frac{│}{}$$"#, "$$\n│\n$$"),
            (#"$x+\frac{│A}{B}$"#, "$x+│$"),
            (#"$x+\frac{A}{│}+y$"#, "$x+│+y$"),
            (#"$x+\dfrac{│}{\sqrt{B}}{C}$"#, "$x+│{C}$"),
            (#"$\frac{\sqrt{│}}{2}$"#, #"$\frac{│}{2}$"#),
            (#"$x+\sqrt[3]{ │ }^2$"#, "$x+│$"),
            (#"$\sqrt[│]{x}$"#, #"$\sqrt│{x}$"#),
            (#"$x^{ │ }_i$"#, "$x│_i$"),
            (#"$x_{│}^{2}$"#, "$x│^{2}$"),
            (#"$\left(│\right]$"#, "$│ $"),
            (#"$\left\langle│\right\rangle$"#, "$│ $"),
            (#"$\alpha\sqrt{│}x$"#, #"$\alpha│ x$"#),
            (#"\includegraphics[width={12[pt]}]{│}{rest}"#, "│{rest}"),
            (#"\item[│]Important"#, #"\item│ Important"#),
            (#"\newcommand{\ratio}[2]{#1/#2} \ratio{│}{B}{rest}"#, #"\newcommand{\ratio}[2]{#1/#2} │{rest}"#),
            (#"\newcommand{\ratio}[2]{#1/#2} \ratio{A}{│}"#, #"\newcommand{\ratio}[2]{#1/#2} │"#),
            ("$\\frac{A}\n    {│}$", "$│ $"),
        ] {
            _ = setSourceAndCaret(before)
            let marker = (after as NSString).range(of: "│")
            let expected = (after as NSString).replacingCharacters(in: marker, with: "")
            editor.keyDown(with: backspace)
            guard editor.string == expected, controller.model.text == expected,
                  editor.selectedRange() == NSRange(location: marker.location, length: 0) else {
                throw Failure("LaTeX element deletion in \(before): got \(editor.string), caret \(editor.selectedRange()), expected \(after)")
            }
        }
        let (_, caret) = setSourceAndCaret(#"$\sqrt{ │ }$"#)
        editor.setSelectedRange(NSRange(location: caret - 1, length: 2))
        editor.keyDown(with: backspace)
        precondition(editor.string == "$ $", "Whitespace placeholder selections remove the element too")
        _ = setSourceAndCaret(#"$\frac{A}{B│}+y$"#)
        editor.deleteForward(nil)
        precondition(editor.string == "$+y$", "Forward Delete cannot leave the argument closing brace unpaired")
        let forwardDelete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: "\u{F728}",
                                             charactersIgnoringModifiers: "\u{F728}", isARepeat: false, keyCode: 117)!
        for (before, after, forward, selected) in [
            ("$$\n" + #"f(x)= \frac{1}{\sqrt{ 2\pi \sigma ^{2} }}\exp[│]"# + "\n$$",
             "$$\n" + #"f(x)= \frac{1}{\sqrt{ 2\pi \sigma ^{2} }}\exp│"# + "\n$$", false, 0),
            (#"$\exp[│]$"#, #"$\exp│$"#, true, 0),
            (#"$\exp[]│$"#, #"$\exp│$"#, false, 0),
            (#"$\exp│[]$"#, #"$\exp│$"#, true, 0),
            (#"$\exp[a[b]+c]│+y$"#, #"$\exp│+y$"#, false, 0),
            (#"$\exp│[\left(x\right]+z]+y$"#, #"$\exp│+y$"#, true, 0),
            (#"$\exp[a│b]+y$"#, #"$\exp[│b]+y$"#, false, 0),
            (#"$\exp[a│]+y$"#, #"$\exp│+y$"#, false, 1),
            (#"$x^{n-1} ^{}│$"#, #"$x^{n-1} │$"#, false, 0),
            (#"$x^{n-1│}+y$"#, "$x│+y$", true, 0),
            (#"$x^│{n-1}+y$"#, "$x│+y$", true, 0),
            (#"$x│^{n-1}+y$"#, "$x│+y$", true, 0),
            (#"$x_{i}│^{2}$"#, #"$x│^{2}$"#, false, 0),
            (#"$x_i│^2$"#, "$x│^2$", false, 0),
            (#"$x_\alpha│+y$"#, "$x│+y$", false, 0),
            (#"$\frac{A}│{B}+y$"#, "$│+y$", false, 0),
            (#"$\frac{A}│{B}+y$"#, "$│+y$", true, 0),
            (#"$x+│\frac{A}{B}+y$"#, "$x+│+y$", true, 0),
            (#"$x+\fra│c{A}{B}+y$"#, "$x+│+y$", false, 0),
            (#"$x+\frac{A}{B}│_i+y$"#, "$x+│+y$", false, 0),
            (#"$x+\sqrt[3]│{y}$"#, #"$x+\sqrt│{y}$"#, false, 0),
            (#"$x+\sqrt[3]{y}│$"#, "$x+│$", false, 0),
            (#"$x+{ab}│^2+y$"#, "$x+│+y$", false, 0),
            (#"$\left[\left(x\right)│\right]^2$"#, #"$\left[│\right]^2$"#, false, 0),
            (#"$x+\left\langle y\right\rangle│_i+z$"#, "$x+│+z$", false, 0),
            (#"$x+\left\{y\right\}│+z$"#, "$x+│+z$", false, 0),
            (#"$x+│\bigl(y\bigr)+z$"#, "$x+│+z$", true, 0),
            (#"$x+\frac{A│}{B}+y$"#, "$x+│+y$", false, 1),
            (#"$x+\frac{│ABC}{B}$"#, #"$x+\frac{│C}{B}$"#, true, 2),
            (#"$x+\│frac{A}{B}+y$"#, "$x+│+y$", false, 2),
            (#"\textbf{abc}│"#, "│", false, 0),
        ] {
            let (_, offset) = setSourceAndCaret(before)
            if selected > 0 { editor.setSelectedRange(NSRange(location: offset, length: selected)) }
            editor.keyDown(with: forward ? forwardDelete : backspace)
            let marker = (after as NSString).range(of: "│")
            let expected = (after as NSString).replacingCharacters(in: marker, with: "")
            guard editor.string == expected, controller.model.text == expected,
                  editor.selectedRange() == NSRange(location: marker.location, length: 0) else {
                throw Failure("Deleting a structural token in \(before): got \(editor.string), caret \(editor.selectedRange()), expected \(after)")
            }
        }
        _ = setSourceAndCaret(#"$\frac{│}{}$"#)
        undo.removeAllActions()
        undo.beginUndoGrouping()
        editor.deleteForward(nil)
        undo.endUndoGrouping()
        precondition(editor.string == "$ $")
        undo.undo()
        precondition(editor.string == #"$\frac{}{}$"#)
        undo.redo()
        precondition(editor.string == "$ $")
        print("PASS structural deletion preserves surrounding LaTeX, optional arguments, and undo")

        _ = setSourceAndCaret("中文 English 42\n\n$$\np(x)│\n$$\n\n正文继续。\n")
        editor.keyDown(with: slash)
        try await wait("block fraction preview") { visible() != nil && editor.folding.formulas.first?.showsSource == true }
        let fraction = try await visible()?.evaluateJavaScript("document.querySelector('#formula .mfrac') !== null") as? Bool
        let assistance = editor.assistance!
        assistance.showSuggestions()
        precondition(fraction == true && !assistance.isShowingHelp, "Only the block preview should appear automatically")
        assistance.showHelp()
        precondition(assistance.isShowingHelp, "Manual command help should still be available")
        assistance.dismiss()
        try await wait("closing manual help keeps the preview") { !assistance.isShowingHelp && visible() != nil }
        print("PASS block fraction keeps its live preview without an automatic command-help bubble")

        let closeParenthesis = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, characters: ")",
                                                charactersIgnoringModifiers: "0", isARepeat: false, keyCode: 29)!
        for (before, after) in [
            (#"$\exp(\frac{(x-\mu)^{2}}{\sigma^{2}}│$"#, #"$\exp\left(\frac{(x-\mu)^{2}}{\sigma^{2}}\right)│$"#),
            ("$f(x│$", "$f(x)│$"),
            (#"$\left((x)\right│$"#, #"$\left((x)\right)│$"#),
            (#"$\Bigl((x)\Bigr│$"#, #"$\Bigl((x)\Bigr)│$"#),
            (#"$\bigl((x)│$"#, #"$\bigl((x))│$"#),
            (#"$((x│)$"#, #"$\left((x)│\right)$"#),
            (#"$((x│))$"#, #"$\left((x)│\right))$"#),
            (#"$(\left(x\right)│$"#, #"$\left(\left(x\right)\right)│$"#),
            (#"$(\left[(x)\right]│$"#, #"$\left(\left[(x)\right]\right)│$"#),
            (#"$(\left[x\right)│$"#, #"$(\left[x\right))│$"#),
            (#"$(\text{(正文)}│)$"#, #"$(\text{(正文)})│)$"#),
            (#"$\text{((正文)│}$"#, #"$\text{((正文))│}$"#),
            (#"$({x)}+(y│$"#, #"$({x)}+(y)│$"#),
            (#"$((x)│ + ((y))$"#, #"$\left((x)\right)│ + ((y))$"#),
            (#"\begin{align*} (x & (y)│ \end{align*}"#, #"\begin{align*} (x & (y))│ \end{align*}"#),
            ("正文 ((示例)│", "正文 ((示例))│"),
            ("% $((x)│$", "% $((x))│$"),
        ] {
            _ = setSourceAndCaret(before)
            let marker = (after as NSString).range(of: "│")
            let expected = (after as NSString).replacingCharacters(in: marker, with: "")
            editor.keyDown(with: closeParenthesis)
            guard editor.string == expected, controller.model.text == expected,
                  editor.selectedRange() == NSRange(location: marker.location, length: 0) else {
                throw Failure("Sizing the parentheses in \(before): got \(editor.string), caret \(editor.selectedRange()), expected \(after)")
            }
        }
        let (beforeSizing, _) = setSourceAndCaret("$((x)│$")
        undo.removeAllActions()
        undo.beginUndoGrouping()
        editor.keyDown(with: closeParenthesis)
        undo.endUndoGrouping()
        precondition(editor.string == #"$\left((x)\right)$"#)
        undo.undo()
        precondition(editor.string == beforeSizing)
        undo.redo()
        precondition(editor.string == #"$\left((x)\right)$"#)
        let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, characters: "\t",
                                   charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        _ = setSourceAndCaret(#"$\exp(\frac{(x-\mu)^{2}}{\sigma^{2}})│$"#)
        editor.keyDown(with: tab)
        precondition(editor.string == #"$\exp\left(\frac{(x-\mu)^{2}}{\sigma^{2}}\right)$"#)
        precondition(editor.selectedRange().location == editor.string.utf16.count - 1)
        print("PASS closing nested parentheses sizes the enclosing pairs and supports native undo")

        for environment in ["align", "align*", "aligned"] {
            let opening = "\\begin{\(environment)}\n"
            let closing = "\n\\end{\(environment)}"
            let original = #"\exp(\frac{(x-\mu)^{2}}{\sigma^{2}})"#
            let sized = #"\exp\left(\frac{(x-\mu)^{2}}{\sigma^{2}}\right)"#
            _ = setSourceAndCaret(opening + original + "│" + closing)
            editor.keyDown(with: tab)
            guard editor.string == opening + sized + closing else { throw Failure("Tab did not size the outer parentheses in \(environment)") }
            editor.keyDown(with: tab)
            guard editor.string == opening + sized + " &" + closing else { throw Failure("The next Tab did not insert & in \(environment)") }

            _ = setSourceAndCaret(opening + original + "│ &= y" + closing)
            editor.keyDown(with: tab)
            guard editor.string == opening + sized + " &= y" + closing else { throw Failure("Tab changed the existing & in \(environment)") }
            editor.keyDown(with: tab)
            let afterAlignment = (opening + sized + " &").utf16.count
            guard editor.selectedRange().location == afterAlignment else { throw Failure("Tab did not jump across the existing & in \(environment)") }

            _ = setSourceAndCaret(opening + "f(x)│" + closing)
            editor.keyDown(with: tab)
            guard editor.string == opening + "f(x) &" + closing else { throw Failure("An ordinary pair blocked quick alignment in \(environment)") }
        }
        print("PASS Tab sizes nested parentheses before inserting or crossing alignment markers")

        let closeBracket = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "]",
                                           charactersIgnoringModifiers: "]", isARepeat: false, keyCode: 30)!
        for (before, after, key) in [
            (#"$(\frac{}{}│$"#, #"$\left(\frac{}{}\right)│$"#, closeParenthesis),
            (#"$[\frac{}{}│$"#, #"$\left[\frac{}{}\right]│$"#, closeBracket),
            (#"$[(x)│$"#, #"$\left[(x)\right]│$"#, closeBracket),
            (#"$([x]│$"#, #"$\left([x]\right)│$"#, closeParenthesis),
            (#"$[\dfrac{a}{b}│$"#, #"$\left[\dfrac{a}{b}\right]│$"#, closeBracket),
            (#"$[\left(\frac{a}{b}\right)│$"#, #"$\left[\left(\frac{a}{b}\right)\right]│$"#, closeBracket),
            (#"$\sqrt[\frac{1}{2}│]{x}$"#, #"$\sqrt[\frac{1}{2}]│]{x}$"#, closeBracket),
            (#"$\sqrt[\frac{1}{2}]│{x}$"#, #"$\sqrt[\frac{1}{2}]│{x}$"#, nil),
            (#"$\left[\frac{a}{b}\right│$"#, #"$\left[\frac{a}{b}\right]│$"#, closeBracket),
            (#"$[\text{\frac{a}{b}}│$"#, #"$[\text{\frac{a}{b}}]│$"#, closeBracket),
            (#"$[x│$"#, #"$[x]│$"#, closeBracket),
        ] as [(String, String, NSEvent?)] {
            _ = setSourceAndCaret(before)
            let marker = (after as NSString).range(of: "│")
            let expected = (after as NSString).replacingCharacters(in: marker, with: "")
            if let key { editor.keyDown(with: key) }
            else { precondition(MathDelimiters.followingEdit(in: editor.string as NSString,
                                                           context: TeXMathMap(editor.string), caret: marker.location) == nil) }
            guard editor.string == expected, editor.selectedRange().location == marker.location else {
                throw Failure("Sizing round or square delimiters in \(before) produced \(editor.string), expected \(after)")
            }
        }
        let alignStart = "\\begin{align}\n"
        let alignEnd = "\n\\end{align}"
        for (raw, adaptive) in [(#"(\frac{}{})"#, #"\left(\frac{}{}\right)"#), (#"[\frac{}{}]"#, #"\left[\frac{}{}\right]"#)] {
            _ = setSourceAndCaret(alignStart + raw + "│" + alignEnd)
            editor.keyDown(with: tab)
            precondition(editor.string == alignStart + adaptive + alignEnd)
            editor.keyDown(with: tab)
            precondition(editor.string == alignStart + adaptive + " &" + alignEnd)
        }
        print("PASS round and square brackets adapt around fractions, including empty fractions in align")

        precondition(MathSnippetStore.defaults.contains { $0.id == "suite-121" }, "This test needs the bundled snippet rules")
        func type(_ text: String) {
            for character in text {
                let input = String(character)
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: input,
                                             charactersIgnoringModifiers: input, isARepeat: false, keyCode: 0)!
                editor.keyDown(with: event)
            }
        }
        for (before, keys, expected) in [
            ("$│$", #"\beta"#, #"$\beta$"#),
            ("$│$", #"\alphabet"#, #"$\alphabet$"#),
            ("$│$", #"\xii*"#, #"$\xii*$"#),
            ("$│$", #"\@b"#, #"$\@b$"#),
            ("$│$", #"\_"#, #"$\_$"#),
            ("$│$", #"\//"#, #"$\//$"#),
            ("\\begin{align*}\n│\n\\end{align*}", #"\beta & \\"#, [#"\begin{align*}"#, #"\beta & \\"#, #"\end{align*}"#].joined(separator: "\n")),
            (#"$\be│a$"#, "t", #"$\beta$"#),
            ("$│$", #"\beta+@a"#, #"$\beta+\alpha$"#),
            ("$│$", #"\beta hat"#, #"$\hat{\beta}$"#),
        ] {
            _ = setSourceAndCaret(before)
            type(keys)
            guard editor.string == expected, controller.model.text == expected else {
                throw Failure("Typing \(keys) in \(before) produced \(editor.string), expected \(expected)")
            }
        }
        print("PASS bundled snippets preserve explicit commands, control symbols, and alignment row breaks")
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
