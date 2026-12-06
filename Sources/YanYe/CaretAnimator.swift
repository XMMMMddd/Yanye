import AppKit
import QuartzCore

/// Renders an animated insertion caret overlay with smooth position interpolation and breathing fade.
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
    private var targetRect: NSRect?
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
        targetRect = nil
        hide()
    }

    func hide() {
        blinkTask?.cancel()
        blinkTask = nil
        targetRect = nil
        isVisible = false
        caretLayer.removeAllAnimations()
        hostView.isHidden = true
    }

    func markActive() {
        guard isVisible else { return }
        resetBlink()
    }

    func update(rect: NSRect, color: NSColor, resetBlink shouldResetBlink: Bool) {
        guard let editor else { return }
        attachIfNeeded()
        syncBounds()
        updateAppearance(color: color)

        let width = max(2, rect.width)
        let caretRect = NSRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: max(1, rect.height))
        let previous = targetRect
        let moved = previous.map {
            abs($0.minX - caretRect.minX) > 0.25 ||
            abs($0.minY - caretRect.minY) > 0.25 ||
            abs($0.height - caretRect.height) > 0.25
        } ?? true

        guard !isVisible || moved else {
            if shouldResetBlink { resetBlink() }
            return
        }

        let wasVisible = isVisible
        targetRect = caretRect
        isVisible = true
        hostView.isHidden = false

        let targetPosition = CGPoint(x: caretRect.midX, y: caretRect.midY)
        let targetBounds = CGRect(origin: .zero, size: caretRect.size)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let shouldAnimate = wasVisible && !reduceMotion && previous.map { old in
            let distance = hypot(caretRect.midX - old.midX, caretRect.midY - old.midY)
            return distance > 0.5 && distance <= 480 && editor.visibleRect.intersects(old)
        } == true

        if shouldAnimate {
            let presentation = caretLayer.presentation() ?? caretLayer
            let fromPosition = presentation.position
            let fromBounds = presentation.bounds
            let distance = hypot(targetPosition.x - fromPosition.x, targetPosition.y - fromPosition.y)
            let duration = min(0.115, max(0.065, 0.060 + Double(distance) * 0.00022))
            let timing = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)

            let positionAnimation = CABasicAnimation(keyPath: "position")
            positionAnimation.fromValue = NSValue(point: fromPosition)
            positionAnimation.toValue = NSValue(point: targetPosition)
            positionAnimation.duration = duration
            positionAnimation.timingFunction = timing

            let boundsAnimation = CABasicAnimation(keyPath: "bounds")
            boundsAnimation.fromValue = NSValue(rect: fromBounds)
            boundsAnimation.toValue = NSValue(rect: targetBounds)
            boundsAnimation.duration = duration
            boundsAnimation.timingFunction = timing

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            caretLayer.position = targetPosition
            caretLayer.bounds = targetBounds
            caretLayer.cornerRadius = width / 2
            CATransaction.commit()

            caretLayer.add(positionAnimation, forKey: "caretPosition")
            caretLayer.add(boundsAnimation, forKey: "caretBounds")
        } else {
            caretLayer.removeAnimation(forKey: "caretPosition")
            caretLayer.removeAnimation(forKey: "caretBounds")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            caretLayer.position = targetPosition
            caretLayer.bounds = targetBounds
            caretLayer.cornerRadius = width / 2
            CATransaction.commit()
        }

        if !wasVisible || moved || shouldResetBlink {
            resetBlink()
        }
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
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1.0, 1.0, 0.0, 0.0, 1.0]
            fade.keyTimes = [0.0, 0.48, 0.5, 0.98, 1.0]
            fade.duration = 1.06
            fade.repeatCount = .infinity
            caretLayer.add(fade, forKey: "caretBlink")
            return
        }

        let breath = CAKeyframeAnimation(keyPath: "opacity")
        breath.values = [1.0, 1.0, 0.12, 0.12, 1.0]
        breath.keyTimes = [0.0, 0.16, 0.52, 0.66, 1.0]
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        breath.timingFunctions = [ease, ease, ease, ease]
        breath.duration = 1.15
        breath.repeatCount = .infinity
        caretLayer.add(breath, forKey: "caretBlink")
    }
}
