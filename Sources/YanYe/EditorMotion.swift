import AppKit
import QuartzCore

@MainActor
enum EditorMotion {
    enum Axis {
        case horizontal, vertical
    }

    static func reveal(_ view: NSView, offset: CGFloat, axis: Axis = .vertical, fadesIn: Bool = true) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }

        let settle = CASpringAnimation(keyPath: axis == .horizontal ? "transform.translation.x" : "transform.translation.y")
        settle.fromValue = offset
        settle.toValue = 0
        settle.stiffness = 520
        settle.damping = 45
        settle.duration = 0.20

        let animation = CAAnimationGroup()
        if fadesIn {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.145
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0.72, 0.27, 1)
            animation.animations = [fade, settle]
        } else {
            animation.animations = [settle]
        }
        animation.duration = 0.20
        layer.add(animation, forKey: "Reveal")
    }
}
