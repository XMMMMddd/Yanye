import QuartzCore
import SwiftUI

extension CALayer {
    static let editorOpacityAnimationKey = "editorOpacity"

    @MainActor func animateEditorOpacity(from value: Float, spring: Spring?) {
        removeAnimation(forKey: Self.editorOpacityAnimationKey)
        guard let spring, value != opacity else { return }
        let animation = EditorMotion.springAnimation(spring, keyPath: "opacity", from: value, to: opacity)
        add(animation, forKey: Self.editorOpacityAnimationKey)
    }
}
