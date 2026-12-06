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

        func hostView() -> NSView? {
            editor.subviews.first { $0.identifier?.rawValue == "SmoothCaretHost" }
        }
        func caretLayer() -> CALayer? {
            hostView()?.layer?.sublayers?.first
        }

        try await wait("smooth caret host attached and visible") {
            guard let host = hostView(), !host.isHidden, let layer = caretLayer() else { return false }
            return layer.bounds.height > 10 && layer.bounds.width >= 2
        }
        let initialPosition = caretLayer()!.position
        print("PASS caret host attached at initial position \(initialPosition)")

        editor.setSelectedRange(NSRange(location: 18, length: 0))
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
