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
        let controller = try ManuscriptWindow(file: nil, example: false)
        controller.showWindow(nil)
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await wait("editor") { controller.model.editor?.window != nil }
        let editor = controller.model.editor!
        window.makeFirstResponder(editor)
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
