import AppKit
import WebKit

/// A visual projection of standalone equations. TextKit retains the complete TeX source.
@MainActor
final class InlineMath {
    private struct BlockSpec {
        let range: NSRange
        let closingEnd: Int
        let anchor: Int
        let start: Int
        let formula: PreviewFormula
    }

    private struct Block {
        let range: NSRange
        let anchor: Int
        let start: Int
        let formula: PreviewFormula
        let showsSource: Bool
    }

    private struct SnapshotKey: Hashable {
        let formula: PreviewFormula
        let dark: Bool
        let fontSize: CGFloat
        let widthBucket: Int
    }

    private final class SnapshotView: NSImageView {
        var onClick: (() -> Void)?
        override func mouseDown(with event: NSEvent) { onClick?() }
        override func scrollWheel(with event: NSEvent) { enclosingScrollView?.scrollWheel(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    }

    private weak var editor: ManuscriptTextView?
    private var views: [Int: FormulaView] = [:]
    private var snapshotViews: [Int: SnapshotView] = [:]
    private var snapshots: [SnapshotKey: NSImage] = [:]
    private var blocks: [Block] = []
    private var blockSpecs: [BlockSpec] = []
    private var lastScan: (code: NSString, macros: [String: String], foldRevision: Int)?
    private var lastSelectionScan: (code: NSString, macros: [String: String], selection: NSRange, foldRevision: Int)?
    private var measured: [PreviewFormula: (size: NSSize, fontSize: CGFloat)] = [:]
    private var layoutFontSize: CGFloat?
    private var observers: [NSObjectProtocol] = []
    private var viewportChanged: (() -> Void)?
    private var deferredViewTask: Task<Void, Never>?
    private var allowDeferredCreation = false
    private var updating = false

    init(editor: ManuscriptTextView) {
        self.editor = editor
    }

    func attach(viewportChanged: @escaping () -> Void) {
        guard observers.isEmpty, let clip = editor?.enclosingScrollView?.contentView else { return }
        self.viewportChanged = viewportChanged
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.updating else { return }
                    self.viewportChanged?()
                }
            })
        }
    }

    func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        viewportChanged = nil
        clear()
    }

    func clear() {
        deferredViewTask?.cancel()
        deferredViewTask = nil
        blocks.removeAll()
        blockSpecs.removeAll()
        lastScan = nil
        lastSelectionScan = nil
        layoutFontSize = nil
        for view in views.values { view.removeFromSuperview() }
        views.removeAll()
        for view in snapshotViews.values { view.removeFromSuperview() }
        snapshotViews.removeAll()
        if let editor { editor.folding.setFormulas([], in: editor) }
    }

    func stopPreviewAnimations() {
        for view in views.values { view.layer?.removeAnimation(forKey: CALayer.editorOpacityAnimationKey) }
    }

    func syncEditingPlacement() {
        guard !updating, let editor, let layout = editor.layoutManager, let length = editor.textStorage?.length else { return }
        let caret = editor.selectedRange().location
        guard let formula = editor.folding.formulas.first(where: {
            $0.showsSource && $0.range.location <= caret && caret <= NSMaxRange($0.range)
        }), formula.anchor < length else { return }
        let position = formula.range.location
        let previews: [NSView?] = [views[position], snapshotViews[position]]
        guard let view = previews.compactMap({ $0 }).first(where: { !$0.isHidden }) else { return }

        // TextKit has already shifted the source anchor. Move the visible preview before the new parse arrives.
        updating = true
        defer { updating = false }
        let frame = previewFrame(for: formula, in: editor, layout: layout)
        if view.frame != frame { view.frame = frame }
    }

    static func standaloneRange(_ region: TeXMathRegion, in source: NSString) -> NSRange? {
        guard region.isDisplay, let closing = region.closing else { return nil }
        let startLine = source.lineRange(for: NSRange(location: region.opening.location, length: 0))
        var endLine = 0
        var contentEnd = 0
        source.getLineStart(nil, end: &endLine, contentsEnd: &contentEnd, for: NSRange(location: closing.location, length: 0))
        let closeEnd = NSMaxRange(closing)
        guard closeEnd <= contentEnd else { return nil }
        let before = source.substring(with: NSRange(location: startLine.location, length: region.opening.location - startLine.location))
        let after = source.substring(with: NSRange(location: closeEnd, length: contentEnd - closeEnd))
        guard before.allSatisfy(\.isWhitespace), after.allSatisfy(\.isWhitespace) else { return nil }
        return NSRange(location: startLine.location, length: endLine - startLine.location)
    }

    private func visibleCharacterRange(for editor: ManuscriptTextView) -> NSRange {
        guard let layout = editor.layoutManager, let container = editor.textContainer else {
            return NSRange(location: 0, length: 0)
        }
        let viewport = editor.visibleRect
        let origin = editor.textContainerOrigin
        let rect = NSRect(x: 0, y: max(0, viewport.minY - origin.y),
                          width: max(1, container.size.width), height: max(1, viewport.height + origin.y))
        let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container)
        return layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    func update(_ map: TeXMathMap, macros: [String: String]) {
        guard let editor, !updating else { return }
        updating = true
        defer { updating = false }
        let source = map.code
        guard source.length > 0 else { clear(); return }
        let viewport = editor.visibleRect
        let visible = visibleCharacterRange(for: editor)
        let first = visible.location
        let last = NSMaxRange(visible)
        let nearbyStart = max(0, first - 2000)
        let nearbyEnd = min(source.length, last + 3000)
        let selection = editor.selectedRange()
        let foldRevision = editor.folding.foldRevision
        let all: [Block]
        if let lastSelectionScan, lastSelectionScan.code === map.code, lastSelectionScan.macros == macros,
           lastSelectionScan.selection == selection, lastSelectionScan.foldRevision == foldRevision {
            all = blocks
        } else {
            let specs: [BlockSpec]
            if let lastScan, lastScan.code === map.code, lastScan.macros == macros, lastScan.foldRevision == foldRevision {
                specs = blockSpecs
            } else {
                var scanned: [BlockSpec] = []
                for region in map.regions {
                    guard let closing = region.closing, let block = Self.standaloneRange(region, in: source), block.length > 0,
                          !editor.folding.overlapsFold(block) else { continue }
                    let expression = region.expression(in: map.code).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard expression.utf16.count <= 12_000 else { continue }
                    // The closing line's newline reserves a preview row. At EOF use the last source character.
                    var contentEnd = 0
                    source.getLineStart(nil, end: nil, contentsEnd: &contentEnd,
                                        for: NSRange(location: closing.location, length: 0))
                    let anchor = min(contentEnd, NSMaxRange(block) - 1)
                    scanned.append(BlockSpec(range: block, closingEnd: NSMaxRange(closing), anchor: anchor,
                                             start: region.body.location,
                                             formula: PreviewFormula(expression, definitions: macros)))
                }
                blockSpecs = scanned
                lastScan = (map.code, macros, foldRevision)
                specs = scanned
            }
            var resolved: [Block] = []
            resolved.reserveCapacity(specs.count)
            for spec in specs {
                let block = spec.range
                let showsSource = selection.length == 0
                    ? NSLocationInRange(selection.location, block)
                        || (selection.location == source.length && selection.location == spec.closingEnd)
                    : NSIntersectionRange(selection, block).length != 0
                guard !spec.formula.expression.isEmpty || showsSource else { continue }
                resolved.append(Block(range: block, anchor: spec.anchor, start: spec.start,
                                      formula: spec.formula, showsSource: showsSource))
            }
            blocks = resolved
            lastSelectionScan = (map.code, macros, selection, foldRevision)
            all = resolved
        }
        if all.isEmpty && views.isEmpty && snapshotViews.isEmpty && editor.folding.formulas.isEmpty {
            return
        }
        let middle = (first + last) / 2
        let candidates = all
            .filter { $0.range.location < nearbyEnd && NSMaxRange($0.range) >= nearbyStart }
            .sorted { abs($0.range.location - middle) < abs($1.range.location - middle) }
            .prefix(24)
        updateViews(for: Array(candidates), viewport: viewport, in: editor)
        layout()
    }

    private func updateViews(for candidates: [Block], viewport: NSRect, in editor: ManuscriptTextView) {
        var available = views
        var next: [Int: FormulaView] = [:]
        for block in candidates {
            let position = block.range.location
            if available[position]?.formula == block.formula {
                next[position] = available.removeValue(forKey: position)
            }
        }
        // An edit above the equation moves its source offset without changing the rendered content.
        for block in candidates where next[block.range.location] == nil {
            let position = block.range.location
            let match = available.keys.filter { available[$0]?.formula == block.formula }
                .min { abs($0 - position) < abs($1 - position) }
            if let match { next[position] = available.removeValue(forKey: match) }
        }

        let dark = editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let fontSize = (editor.typingAttributes[.font] as? NSFont)?.pointSize ?? 16
        let limitCreation = (editor.textStorage?.length ?? 0) > 40_000
        let maxNewViews = limitCreation ? (allowDeferredCreation ? 2 : 0) : Int.max
        allowDeferredCreation = false
        var createdCount = 0
        var deferredNeeded = false
        for block in candidates {
            let position = block.range.location
            let view: FormulaView
            if let current = next[position] {
                view = current
            } else if let current = available.removeValue(forKey: position) {
                // Keep the old render in place while an edit within this equation is typeset.
                view = current
            } else if let key = available.keys.first, let recycled = available.removeValue(forKey: key) {
                view = recycled
                view.reset()
            } else {
                if createdCount >= maxNewViews {
                    deferredNeeded = true
                    continue
                }
                guard let created = FormulaView(bundle: .main) else { continue }
                createdCount += 1
                view = created
                view.frame = NSRect(x: 0, y: 0, width: max(100, viewport.width - 60), height: 100)
                view.isHidden = true
                editor.addSubview(view, positioned: .below, relativeTo: nil)
                view.onRendered = { [weak self, weak view] formula, size, points in
                    guard let self else { return }
                    if let size, points > 0 {
                        self.measured[formula] = (size, points)
                        if self.measured.count > 384, let first = self.measured.keys.first {
                            self.measured.removeValue(forKey: first)
                        }
                    } else {
                        self.measured.removeValue(forKey: formula)
                    }
                    self.layout()
                    if let view, size != nil, points > 0 {
                        let dark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                        self.captureSnapshot(of: view, formula: formula, dark: dark, fontSize: points)
                    }
                }
            }
            next[position] = view
            view.onClick = { [weak self] in self?.edit(position: position) }
            view.render(block.formula, dark: dark, fontSize: fontSize)
        }
        for view in available.values { view.removeFromSuperview() }
        views = next
        if deferredNeeded {
            deferredViewTask?.cancel()
            deferredViewTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled, let self else { return }
                self.deferredViewTask = nil
                self.allowDeferredCreation = true
                self.viewportChanged?()
            }
        }
    }

    private func edit(position: Int) {
        guard let editor, let block = blocks.first(where: { $0.range.location == position }) else { return }
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: block.start, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    private func layout() {
        guard let editor, let manager = editor.layoutManager, let container = editor.textContainer,
              let scroll = editor.enclosingScrollView else { return }
        let alreadyUpdating = updating
        updating = true
        defer { updating = alreadyUpdating }
        let frame = editor.visibleRect
        let inset = editor.textContainerInset.width
        let width = max(100, frame.width - inset * 2)
        let fontSize = (editor.typingAttributes[.font] as? NSFont)?.pointSize ?? 16
        let row = ceil(fontSize * 1.5)
        let padding: CGFloat = 22
        let previous = Dictionary(uniqueKeysWithValues: editor.folding.formulas.map { ($0.range.location, $0) })
        let sameFont = layoutFontSize == fontSize
        layoutFontSize = fontSize
        let ready = blocks.compactMap { block -> SourceFolding.FormulaLayout? in
            let measuredHeight = measured[block.formula].map { measurement in
                let ratio = fontSize / measurement.fontSize
                let size = measurement.size
                return ceil(size.height * ratio * min(1, width / max(size.width * ratio + 28, 1))) + padding
            }
            let height: CGFloat
            if block.showsSource {
                // Keep a live editing row while the new formula is rendered. Only grow for
                // substantially taller math, and settle to the exact height after editing.
                let oldHeight = sameFont ? previous[block.range.location]?.height ?? 0 : 0
                let reserved = max(row + padding, oldHeight)
                if let measuredHeight, measuredHeight > reserved + row / 2 {
                    height = reserved + ceil((measuredHeight - reserved) / row) * row
                } else {
                    height = reserved
                }
            } else {
                guard let measuredHeight else { return nil }
                height = measuredHeight
            }
            return SourceFolding.FormulaLayout(range: block.range, anchor: block.anchor, height: height, showsSource: block.showsSource)
        }
        let needsFoldingUpdate = editor.folding.formulas != ready
        if needsFoldingUpdate {
            let top = frame.minY
            let character = visibleCharacterRange(for: editor).location
            func lineTop() -> CGFloat? {
                guard character < (editor.textStorage?.length ?? 0) else { return nil }
                return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
            }
            let wasInBlock = editor.folding.formulas.contains { NSLocationInRange(character, $0.range) }
            let previousTop = top > 0 && !wasInBlock ? lineTop() : nil
            editor.folding.setFormulas(ready, in: editor)
            manager.ensureLayout(forBoundingRect: NSRect(x: 0, y: max(0, frame.minY - 600),
                                                         width: max(1, frame.width), height: max(1, frame.height + 1200)),
                                 in: container)
            if let previousTop, let newTop = lineTop(), abs(newTop - previousTop) > 0.5 {
                scroll.contentView.scroll(to: NSPoint(x: frame.minX, y: max(0, top + newTop - previousTop)))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        let positions = Set(ready.map(\.range.location))
        for (position, view) in views where !positions.contains(position) && !view.isHidden {
            view.isHidden = true
        }
        for (position, snap) in snapshotViews where !positions.contains(position) && !snap.isHidden {
            snap.isHidden = true
        }
        let dark = editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let widthBucket = Int((width / 24).rounded())
        let activeSnaps = snapshotViews.keys.filter { !positions.contains($0) }
        for position in activeSnaps {
            snapshotViews.removeValue(forKey: position)?.removeFromSuperview()
        }
        for formula in ready {
            guard let view = views[formula.range.location] else { continue }
            let placement = previewFrame(for: formula, in: editor, layout: manager)
            if let rendered = view.renderedFormula, formula.showsSource || rendered == view.formula {
                if view.frame != placement { view.frame = placement }
                if view.isHidden { view.isHidden = false }
                snapshotViews[formula.range.location]?.isHidden = true
            } else {
                view.isHidden = true
                if let targetFormula = view.formula,
                   let cachedImage = snapshots[SnapshotKey(formula: targetFormula, dark: dark, fontSize: fontSize, widthBucket: widthBucket)] {
                    let snap: SnapshotView
                    if let existing = snapshotViews[formula.range.location] {
                        snap = existing
                    } else {
                        snap = SnapshotView()
                        snap.identifier = NSUserInterfaceItemIdentifier("InlineMathSnapshot")
                        snap.imageScaling = .scaleNone
                        snap.imageAlignment = .alignCenter
                        editor.addSubview(snap, positioned: .below, relativeTo: nil)
                        snapshotViews[formula.range.location] = snap
                    }
                    snap.onClick = view.onClick
                    if snap.image !== cachedImage { snap.image = cachedImage }
                    if snap.frame != placement { snap.frame = placement }
                    if snap.isHidden { snap.isHidden = false }
                } else {
                    snapshotViews[formula.range.location]?.isHidden = true
                }
            }
        }
    }

    private func previewFrame(for formula: SourceFolding.FormulaLayout, in editor: ManuscriptTextView,
                              layout: NSLayoutManager) -> NSRect {
        let glyph = layout.glyphIndexForCharacter(at: formula.anchor)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let inset = editor.textContainerInset.width
        return NSRect(x: inset, y: editor.textContainerOrigin.y + line.maxY - formula.height,
                      width: max(100, editor.visibleRect.width - inset * 2), height: formula.height)
    }

    private func captureSnapshot(of view: FormulaView, formula: PreviewFormula, dark: Bool, fontSize: CGFloat) {
        guard !view.isHidden, view.bounds.width > 4, view.bounds.height > 4, view.renderedFormula == formula else { return }
        let key = SnapshotKey(formula: formula, dark: dark, fontSize: fontSize, widthBucket: Int((view.bounds.width / 24).rounded()))
        guard snapshots[key] == nil else { return }
        let config = WKSnapshotConfiguration()
        config.rect = view.bounds
        view.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, let image else { return }
            if self.snapshots.count >= 128, let first = self.snapshots.keys.first {
                self.snapshots.removeValue(forKey: first)
            }
            self.snapshots[key] = image
        }
    }
}

@MainActor
private final class FormulaView: WKWebView, WKNavigationDelegate {
    private struct Request: Equatable {
        let formula: PreviewFormula
        let dark: Bool
        let fontSize: CGFloat
    }

    var onRendered: ((PreviewFormula, NSSize?, CGFloat) -> Void)?
    var onClick: (() -> Void)?
    private(set) var renderedFormula: PreviewFormula?
    private var clearBeforeRendering = false
    private var loaded = false
    private var request: Request?
    private var task: Task<Void, Never>?
    private static let previewStore = WKWebsiteDataStore.nonPersistent()

    override var acceptsFirstResponder: Bool { false }
    var formula: PreviewFormula? { request?.formula }

    init?(bundle: Bundle) {
        guard let url = bundle.url(forResource: "preview", withExtension: "html", subdirectory: "MathPreview") else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.previewStore
        super.init(frame: .zero, configuration: configuration)
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("InlineMathPreview")
        setAccessibilityLabel("块公式预览")
        setAccessibilityHelp("点按编辑公式")
        navigationDelegate = self
        // Source text and WebKit can commit on different frames during an edit.
        setValue(false, forKey: "drawsBackground")
        underPageBackgroundColor = .clear
        loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func scrollWheel(with event: NSEvent) {
        // The formula handles clicks, while the editor owns wheel and trackpad scrolling.
        enclosingScrollView?.scrollWheel(with: event)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func render(_ formula: PreviewFormula, dark: Bool, fontSize: CGFloat) {
        let next = Request(formula: formula, dark: dark, fontSize: fontSize)
        guard request != next else { return }
        request = next
        renderCurrent()
    }

    func reset() {
        task?.cancel()
        request = nil
        renderedFormula = nil
        clearBeforeRendering = true
        layer?.removeAnimation(forKey: CALayer.editorOpacityAnimationKey)
        isHidden = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        renderCurrent()
    }

    private func renderCurrent() {
        guard loaded, let request else { return }
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            let clear = self.clearBeforeRendering
            let result = try? await self.callAsyncJavaScript(
                "return await renderInSource(formula, dark, size, clear)",
                arguments: ["formula": request.formula.scriptArguments, "dark": request.dark, "size": request.fontSize, "clear": clear],
                in: nil, contentWorld: .page)
            guard !Task.isCancelled, self.request == request else { return }
            self.clearBeforeRendering = false
            let previous = self.renderedFormula
            let size: NSSize?
            if let metrics = result as? [Double], metrics.count == 2, metrics[0] > 0, metrics[1] > 0 {
                self.renderedFormula = request.formula
                size = NSSize(width: metrics[0], height: metrics[1])
            } else {
                if clear || request.formula.expression.isEmpty { self.renderedFormula = nil }
                size = nil
            }
            self.onRendered?(request.formula, size, request.fontSize)
            if size != nil, previous != self.renderedFormula, !self.isHidden,
               let editor = self.superview as? ManuscriptTextView, let layer = self.layer,
               layer.animation(forKey: CALayer.editorOpacityAnimationKey) == nil {
                layer.animateEditorOpacity(from: previous == nil ? 0.76 : 0.88,
                                           spring: editor.reduceMotion ? nil : .smooth)
            }
        }
    }
}
