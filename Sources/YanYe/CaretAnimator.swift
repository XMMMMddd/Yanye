import AppKit
import QuartzCore

/// Draws the caret at the current TextKit position and fades its opacity while idle.
@MainActor
final class CaretAnimator {
    private final class CaretHostView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    private weak var editor: NSTextView?
    private let hostView = CaretHostView()
    private let caretLayer = CALayer()
    private var caretRect: NSRect?
    private var isVisible = false
    private var blinkTask: Task<Void, Never>?

    init(editor: NSTextView) {
        self.editor = editor
        hostView.frame = editor.bounds
        hostView.identifier = NSUserInterfaceItemIdentifier("SmoothCaretHost")
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.isHidden = true
        hostView.setAccessibilityElement(false)

        caretLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        caretLayer.cornerRadius = 1
        caretLayer.allowsEdgeAntialiasing = true
        caretLayer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "opacity": NSNull(),
            "backgroundColor": NSNull(),
            "hidden": NSNull()
        ]
        hostView.layer?.addSublayer(caretLayer)
        editor.addSubview(hostView)
        updateAppearance(color: editor.insertionPointColor)
    }

    deinit {
        blinkTask?.cancel()
    }

    func attachIfNeeded() {
        guard let editor, hostView.superview !== editor else { return }
        hostView.frame = editor.bounds
        editor.addSubview(hostView)
    }

    func syncBounds() {
        guard let editor, hostView.frame != editor.bounds else { return }
        hostView.frame = editor.bounds
    }

    func updateAppearance(color: NSColor) {
        guard let editor else { return }
        editor.effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            caretLayer.backgroundColor = color.cgColor
            CATransaction.commit()
        }
    }

    func reset() {
        hide()
    }

    func hide() {
        blinkTask?.cancel()
        blinkTask = nil
        caretRect = nil
        isVisible = false
        caretLayer.removeAllAnimations()
        hostView.isHidden = true
    }

    func markActive() {
        guard isVisible else { return }
        resetBlink()
    }

    func update(rect: NSRect, color: NSColor, resetBlink shouldResetBlink: Bool) {
        guard editor != nil else { return }
        attachIfNeeded()
        syncBounds()
        updateAppearance(color: color)

        let width = max(2, rect.width)
        let nextRect = NSRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: max(1, rect.height))
        guard !isVisible || caretRect != nextRect else {
            if shouldResetBlink { resetBlink() }
            return
        }

        caretRect = nextRect
        // Commit the insertion point with the text so rapid input never trails its selection.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caretLayer.position = CGPoint(x: nextRect.midX, y: nextRect.midY)
        caretLayer.bounds = CGRect(origin: .zero, size: nextRect.size)
        caretLayer.cornerRadius = width / 2
        isVisible = true
        hostView.isHidden = false
        CATransaction.commit()
        resetBlink()
    }

    private func resetBlink() {
        blinkTask?.cancel()
        caretLayer.removeAnimation(forKey: "caretBlink")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caretLayer.opacity = 1
        CATransaction.commit()

        blinkTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(460))
            guard !Task.isCancelled, let self else { return }
            self.startBreathingAnimation()
        }
    }

    private func startBreathingAnimation() {
        guard isVisible else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let breath = EditorMotion.springAnimation(.smooth, keyPath: "opacity", from: 1, to: 0.12)
        breath.autoreverses = true
        breath.repeatCount = .infinity
        caretLayer.add(breath, forKey: "caretBlink")
    }
}
