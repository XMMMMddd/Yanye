import AppKit
import QuartzCore

@main struct CaretAnimationTests {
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

        let source = "Hello world\nSecond line of LaTeX\nThird line"
        editor.replace(NSRange(location: 0, length: editor.textStorage!.length), with: source)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.displayIfNeeded()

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
        print("PASS soft-wrap line end snaps tight against last visible character")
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
