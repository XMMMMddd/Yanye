import AppKit
import SwiftUI

/// Keeps TextKit's intermediate document-height estimates out of the native scrollbar.
final class SourceScrollView: NSScrollView {
    private struct Knob {
        let value: Double
        let proportion: CGFloat

        init(_ scroller: NSScroller) {
            value = scroller.doubleValue
            proportion = scroller.knobProportion
        }

        func apply(to scroller: NSScroller) {
            if scroller.doubleValue != value { scroller.doubleValue = value }
            if scroller.knobProportion != proportion { scroller.knobProportion = proportion }
        }
    }

    private var shownKnob: Knob?
    private var settlingFrom: Knob?
    private var settlingStart: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    func holdKnobForPaneAnimation() {
        stopSettling()
        if let scroller = verticalScroller, scroller.isEnabled { shownKnob = Knob(scroller) }
    }

    func settleKnobAfterPaneAnimation() {
        guard let shownKnob else { return }
        guard window?.isKeyWindow == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            restoreNativeKnob()
            return
        }
        stopSettling()
        settlingFrom = shownKnob
        settlingStart = CACurrentMediaTime()
        let link = displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func restoreNativeKnob() {
        guard shownKnob != nil else { return }
        stopSettling()
        shownKnob = nil
        reflectScrolledClipView(contentView)
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        if let shownKnob, let scroller = verticalScroller { shownKnob.apply(to: scroller) }
    }

    override func scrollWheel(with event: NSEvent) {
        cancelPaneLayoutForScroll()
        super.scrollWheel(with: event)
    }

    fileprivate func cancelPaneLayoutForScroll() {
        ((documentView as? ManuscriptTextView)?.delegate as? SourceEditor.Coordinator)?.cancelPaneLayout()
    }

    fileprivate func pauseKnobSettling() { stopSettling() }

    private func stopSettling() {
        displayLink?.invalidate()
        displayLink = nil
        settlingFrom = nil
    }

    private func advance(_ link: CADisplayLink) {
        guard let start = settlingFrom, let scroller = verticalScroller, window?.isKeyWindow == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            restoreNativeKnob()
            return
        }
        super.reflectScrolledClipView(contentView)
        let target = Knob(scroller)
        let elapsed = max(0, link.targetTimestamp - settlingStart)
        let progress = Spring.smooth.value(target: 1.0, time: elapsed)
        let distance = max(abs(start.value - target.value), abs(start.proportion - target.proportion))
        let pixel = 1 / max(1, scroller.bounds.height * (window?.backingScaleFactor ?? 1))
        if !scroller.isEnabled || distance * (1 - progress) <= pixel {
            restoreNativeKnob()
        } else {
            scroller.doubleValue = start.value + (target.value - start.value) * progress
            scroller.knobProportion = start.proportion + (target.proportion - start.proportion) * progress
            shownKnob = Knob(scroller)
        }
    }

    private final class DisplayLinkTarget: NSObject {
        weak var owner: SourceScrollView?

        init(_ owner: SourceScrollView) { self.owner = owner }

        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.advance(link)
        }
    }
}

final class SourceVerticalScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    private var sourceScrollView: SourceScrollView? {
        guard let superview else { return nil }
        return sequence(first: superview, next: { $0.superview }).first { $0 is SourceScrollView } as? SourceScrollView
    }

    override func mouseDown(with event: NSEvent) {
        let scroll = sourceScrollView
        scroll?.pauseKnobSettling()
        super.mouseDown(with: event)
        scroll?.cancelPaneLayoutForScroll()
    }

    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        let sent = super.sendAction(action, to: target)
        sourceScrollView?.cancelPaneLayoutForScroll()
        return sent
    }
}
