import AppKit
import SwiftUI

@MainActor
enum EditorMotion {
    static func springAnimation(_ spring: Spring, keyPath: String, from: Any, to: Any) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = spring.mass
        animation.stiffness = spring.stiffness
        animation.damping = spring.damping
        animation.duration = spring.duration
        animation.fromValue = from
        animation.toValue = to
        return animation
    }

    static func reveal(_ view: NSView, reduceMotion: Bool) {
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        let spring: Spring? = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth
        layer.animateEditorOpacity(from: 0, spring: spring)
    }
}
