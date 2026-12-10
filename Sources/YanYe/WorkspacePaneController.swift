import AppKit
import Combine
import SwiftUI

/// Owns pane widths for direct resizing and animated visibility changes.
@MainActor
final class WorkspacePaneController: NSViewController {
    enum Pane: Int, CaseIterable {
        case sidebar, source, paper, audit

        var minimumWidth: CGFloat {
            switch self {
            case .sidebar: 220
            case .source: 340
            case .paper: 320
            case .audit: 304
            }
        }

        var maximumWidth: CGFloat {
            switch self {
            case .sidebar: 360
            case .audit: 460
            default: .greatestFiniteMagnitude
            }
        }

        var initialFraction: CGFloat {
            switch self {
            case .paper: 0.44
            default: 0
            }
        }
    }

    static let dividerWidth: CGFloat = 1

    private struct Transition {
        let from: [CGFloat]
        let to: [CGFloat]
        let start: CFTimeInterval
        let fullContentWidths: [CGFloat]
    }

    private let model: Workspace
    private let hosts: [NSViewController]
    private var slots: [NSView] = []
    private var dividers: [DividerHandle] = []
    private var visible: [Pane]
    private var widths = Pane.allCases.map { _ in CGFloat.zero }
    private var savedWidths: [[Pane]: [CGFloat]] = [:]
    private var lastVisibleWidths: [Pane: CGFloat] = [:]
    private var subscription: AnyCancellable?
    private var scrollMonitor: Any?
    private var resizingScrollGesture = false
    private var transition: Transition?
    private var displayLink: CADisplayLink?
    private var layoutWidth: CGFloat = 0
    private var isApplyingVisibility = false
    private let spring = Spring.smooth

    init(model: Workspace, hosts: [NSViewController]) {
        self.model = model
        self.hosts = hosts
        visible = Self.panes(outline: model.showingOutline, preview: model.showingPreview,
                             audit: model.showingAcademicAudit, diff: model.gitDiffPresentation != nil)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(model:hosts:)") }

    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
    }

    override func loadView() {
        view = NSView()
        view.clipsToBounds = true
        for pane in Pane.allCases {
            let host = hosts[pane.rawValue]
            addChild(host)
            let slot = NSView()
            slot.identifier = NSUserInterfaceItemIdentifier("WorkspacePane.\(pane)")
            slot.clipsToBounds = true
            slot.addSubview(host.view)
            view.addSubview(slot)
            slots.append(slot)
            if pane != .audit {
                let divider = DividerHandle(owner: self, leading: pane)
                dividers.append(divider)
            }
        }
        for divider in dividers { view.addSubview(divider) }
        subscription = Publishers.CombineLatest4(model.$showingOutline, model.$showingPreview, model.$showingAcademicAudit,
                                                model.$gitDiffPresentation.map { $0 != nil })
            .map { Self.panes(outline: $0, preview: $1, audit: $2, diff: $3) }
            .removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.setVisiblePanes($0) }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.view.window, event.window === window else { return event }
            return self.resizeSourceForScroll(event, at: event.locationInWindow) ? nil : event
        }
    }

    private static func panes(outline: Bool, preview: Bool, audit: Bool, diff: Bool) -> [Pane] {
        [.sidebar, .source, .paper, .audit].filter { pane in
            switch pane {
            case .sidebar: outline
            case .source: true
            case .paper: preview && !diff
            case .audit: audit
            }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !isApplyingVisibility, view.bounds.width > 0 else { return }
        if layoutWidth != view.bounds.width {
            layoutWidth = view.bounds.width
            let preferred = savedWidths[visible] ?? transition?.to
            let target = targetWidths(for: visible, preferred: preferred)
            if let active = transition {
                transition = Transition(from: active.from, to: target, start: active.start,
                                        fullContentWidths: active.fullContentWidths)
                finishTransition()
                return
            }
            widths = target
        }
        applyFrames()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        resizingScrollGesture = false
        if transition != nil { finishTransition() }
    }

    @MainActor
    private final class DisplayLinkTarget: NSObject {
        weak var owner: WorkspacePaneController?

        init(_ owner: WorkspacePaneController) { self.owner = owner }

        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.advance(link)
        }
    }

    private func setVisiblePanes(_ next: [Pane]) {
        guard visible != next else { return }
        let sourceScroll = model.editor?.enclosingScrollView as? SourceScrollView
        let prefersMotion = view.window?.isKeyWindow == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if prefersMotion { sourceScroll?.holdKnobForPaneAnimation() }
        if transition == nil {
            if layoutWidth > 0 { rememberWidths() }
            model.editor?.beginPaneLayout()
            model.preview?.beginPaneLayout()
        }
        let previousWidths = transition?.to ?? widths
        let previousContentWidths = transition?.fullContentWidths ?? widths
        visible = next
        isApplyingVisibility = true
        let window = view.window?.windowController as? ManuscriptWindow
        let minimum = WorkspaceView.minimumWidth(outline: next.contains(.sidebar), preview: next.contains(.paper),
                                                audit: next.contains(.audit), showingDiff: false)
        let changesWindow = window?.preparePaneLayout(minimumWidth: minimum) ?? false
        window?.finishPaneLayout()
        if changesWindow { view.window?.contentView?.layoutSubtreeIfNeeded() }
        isApplyingVisibility = false
        layoutWidth = view.bounds.width

        let target = targetWidths(for: next, preferred: savedWidths[next] ?? previousWidths)
        let canAnimate = !changesWindow && prefersMotion && layoutWidth > 0
        transition = Transition(from: widths, to: target, start: CACurrentMediaTime(),
                                fullContentWidths: zip(previousContentWidths, target).map { max($0, $1) })
        if canAnimate, widths != target {
            if displayLink == nil {
                let link = view.displayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            sourceScroll?.restoreNativeKnob()
            finishTransition()
        }
    }

    private func rememberWidths() {
        savedWidths[visible] = widths
        for pane in visible { lastVisibleWidths[pane] = widths[pane.rawValue] }
    }

    private func targetWidths(for panes: [Pane], preferred: [CGFloat]?) -> [CGFloat] {
        var result = Pane.allCases.map { _ in CGFloat.zero }
        // Widths include one divider for every non-source pane so their sum stays constant throughout interpolation.
        func minimum(_ pane: Pane) -> CGFloat { pane.minimumWidth + (pane == .source ? 0 : Self.dividerWidth) }
        let minimumTotal = panes.reduce(0) { $0 + minimum($1) }
        var remaining = view.bounds.width - minimumTotal
        for pane in panes { result[pane.rawValue] = minimum(pane) }
        if remaining < 0 {
            // Full screen can be narrower than the sum of the preferred minimums.
            return result.map { $0 * view.bounds.width / minimumTotal }
        }
        for pane in [Pane.sidebar, .audit, .paper] where panes.contains(pane) {
            let saved = preferred?[pane.rawValue] ?? 0
            let width = saved > 0 ? saved : (lastVisibleWidths[pane] ?? view.bounds.width * pane.initialFraction + Self.dividerWidth)
            let extra = min(remaining, max(0, min(pane.maximumWidth + Self.dividerWidth, width) - minimum(pane)))
            result[pane.rawValue] += extra
            remaining -= extra
        }
        result[Pane.source.rawValue] += remaining
        return result
    }

    private func advance(_ link: CADisplayLink) {
        guard let transition else { return }
        guard view.window?.isKeyWindow == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishTransition()
            return
        }
        let elapsed = max(0, link.targetTimestamp - transition.start)
        let progress = spring.value(target: 1.0, time: elapsed)
        let distance = zip(transition.from, transition.to).reduce(CGFloat.zero) { $0 + abs($1.0 - $1.1) }
        if distance * (1 - progress) <= 1 / (view.window?.backingScaleFactor ?? 1) {
            finishTransition()
        } else {
            widths = zip(transition.from, transition.to).map { $0 + ($1 - $0) * progress }
            applyFrames()
            updateViewports(final: false)
        }
    }

    private func finishTransition() {
        displayLink?.invalidate()
        displayLink = nil
        guard let transition else { return }
        widths = transition.to
        self.transition = nil
        applyFrames()
        updateViewports(final: true)
    }

    private func updateViewports(final: Bool) {
        hosts[Pane.source.rawValue].view.layoutSubtreeIfNeeded()
        if !slots[Pane.paper.rawValue].isHidden { hosts[Pane.paper.rawValue].view.layoutSubtreeIfNeeded() }
        if final {
            model.editor?.endPaneLayout()
            (model.editor?.enclosingScrollView as? SourceScrollView)?.settleKnobAfterPaneAnimation()
            model.preview?.endPaneLayout()
        } else {
            model.editor?.updatePaneLayout()
            model.preview?.updatePaneLayout()
        }
    }

    private func applyFrames() {
        guard slots.count == Pane.allCases.count else { return }
        let scale = view.window?.backingScaleFactor ?? 1
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        var x: CGFloat = 0
        for pane in Pane.allCases {
            let index = pane.rawValue
            let width = widths[index]
            let separator = pane == .source ? 0 : min(Self.dividerWidth, width)
            let before = pane == .sidebar ? 0 : separator
            let after = pane == .sidebar ? separator : 0
            let origin = pixel(x + before)
            let displayedWidth = max(0, pixel(x + width - after) - origin)
            let bounds = NSRect(x: origin, y: 0, width: displayedWidth, height: view.bounds.height)
            let slot = slots[index]
            slot.isHidden = displayedWidth == 0
            if displayedWidth > 0 {
                if slot.frame != bounds { slot.frame = bounds }
                // Clip a showing or hiding preview instead of scaling PDFKit down to zero width.
                let togglingPreview = pane == .paper && transition.map { $0.from[index] == 0 || $0.to[index] == 0 || $0.from[index] < pane.minimumWidth } == true
                let fullWidth = transition.map { pixel($0.fullContentWidths[index] - Self.dividerWidth) } ?? displayedWidth
                let clipsContent = pane == .sidebar || pane == .audit || togglingPreview
                let contentWidth = clipsContent ? max(displayedWidth, fullWidth) : displayedWidth
                let contentX = pane == .sidebar ? displayedWidth - contentWidth : 0
                let content = NSRect(x: contentX, y: 0, width: contentWidth, height: bounds.height)
                if hosts[index].view.frame != content { hosts[index].view.frame = content }
            }
            x += width
        }
        let displayedPanes = Pane.allCases.filter { !slots[$0.rawValue].isHidden }
        for divider in dividers {
            let next = displayedPanes.first { $0.rawValue > divider.leading.rawValue }
            let left = slots[divider.leading.rawValue]
            divider.isHidden = left.isHidden || next == nil
            if let next, !divider.isHidden {
                let right = slots[next.rawValue]
                let position = (left.frame.maxX + right.frame.minX) / 2
                divider.frame = NSRect(x: position - DividerHandle.hitWidth / 2, y: 0,
                                       width: DividerHandle.hitWidth, height: view.bounds.height)
            }
        }
    }

    private func next(after pane: Pane) -> Pane? { visible.first { $0.rawValue > pane.rawValue } }

    func resizeSourceForScroll(_ event: NSEvent, at locationInWindow: NSPoint) -> Bool {
        if !event.momentumPhase.isEmpty {
            let handled = resizingScrollGesture
            if event.momentumPhase.contains(.ended) { resizingScrollGesture = false }
            return handled
        }
        if event.phase.isEmpty || event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            resizingScrollGesture = false
        }
        let source = slots[Pane.source.rawValue]
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .shift, model.showingPreview, model.gitDiffPresentation == nil,
              next(after: .source) == .paper, source.visibleRect.contains(source.convert(locationInWindow, from: nil)) else {
            return resizingScrollGesture
        }
        // AppKit can report Shift + vertical wheel input on the horizontal axis.
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta != 0 else { return resizingScrollGesture }
        resizingScrollGesture = !event.phase.isEmpty
        _ = resize(.source, by: delta * (event.hasPreciseScrollingDeltas ? 1 : 24))
        return true
    }

    private func resize(_ leading: Pane, by delta: CGFloat) -> Bool {
        if transition != nil { finishTransition() }
        guard let trailing = next(after: leading) else { return false }
        let left = leading.rawValue, right = trailing.rawValue
        let leftDivider = leading == .source ? 0 : Self.dividerWidth
        let rightDivider = Self.dividerWidth
        let minDelta = max(leading.minimumWidth + leftDivider - widths[left], widths[right] - trailing.maximumWidth - rightDivider)
        let maxDelta = min(leading.maximumWidth + leftDivider - widths[left], widths[right] - trailing.minimumWidth - rightDivider)
        guard minDelta <= maxDelta else { return false }
        let change = min(maxDelta, max(minDelta, delta))
        guard change != 0 else { return false }
        (model.editor?.enclosingScrollView as? SourceScrollView)?.restoreNativeKnob()
        model.editor?.beginPaneLayout()
        model.preview?.beginPaneLayout()
        widths[left] += change
        widths[right] -= change
        applyFrames()
        updateViewports(final: true)
        rememberWidths()
        return true
    }

    private final class DividerHandle: NSView {
        static let hitWidth: CGFloat = 9
        weak var owner: WorkspacePaneController?
        let leading: Pane
        private var lastX: CGFloat = 0

        init(owner: WorkspacePaneController, leading: Pane) {
            self.owner = owner
            self.leading = leading
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.splitter)
            setAccessibilityOrientation(.vertical)
            setAccessibilityLabel("分栏宽度")
        }

        required init?(coder: NSCoder) { fatalError("Use init(owner:leading:)") }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.midX - WorkspacePaneController.dividerWidth / 2, y: 0,
                   width: WorkspacePaneController.dividerWidth, height: bounds.height).fill()
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

        override func mouseDown(with event: NSEvent) {
            if owner?.transition != nil { owner?.finishTransition() }
            lastX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            _ = owner?.resize(leading, by: x - lastX)
            lastX = x
        }

        override func accessibilityPerformIncrement() -> Bool { owner?.resize(leading, by: 10) ?? false }
        override func accessibilityPerformDecrement() -> Bool { owner?.resize(leading, by: -10) ?? false }
    }
}
