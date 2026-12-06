import AppKit
import WebKit

/// A visual projection of standalone equations. TextKit retains the complete TeX source.
@MainActor
final class InlineMath {
    private struct Block {
        let range: NSRange
        let anchor: Int
        let start: Int
        let formula: PreviewFormula
        let showsSource: Bool
    }

    private weak var editor: ManuscriptTextView?
    private var views: [Int: FormulaView] = [:]
    private var blocks: [Block] = []
    private var measured: [PreviewFormula: (size: NSSize, fontSize: CGFloat)] = [:]
    private var layoutFontSize: CGFloat?
    private var observers: [NSObjectProtocol] = []
    private var viewportChanged: (() -> Void)?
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
        blocks.removeAll()
        layoutFontSize = nil
        for view in views.values { view.removeFromSuperview() }
        views.removeAll()
        if let editor { editor.folding.setFormulas([], in: editor) }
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

    func update(_ map: TeXMathMap, macros: [String: String]) {
        guard let editor, !updating else { return }
        updating = true
        defer { updating = false }
        let source = editor.string as NSString
        guard source.length > 0 else { clear(); return }
        let viewport = editor.visibleRect
        let first = editor.characterIndexForInsertion(at: NSPoint(x: editor.textContainerInset.width, y: viewport.minY))
        let last = editor.characterIndexForInsertion(at: NSPoint(x: editor.textContainerInset.width, y: viewport.maxY))
        let nearbyStart = max(0, first - 1500)
        let nearbyEnd = min(source.length, last + 3000)
        let selection = editor.selectedRange()
        var all: [Block] = []
        for region in map.regions {
            guard let closing = region.closing, let block = Self.standaloneRange(region, in: source), block.length > 0,
                  !editor.folding.isFolded(at: block.location) else { continue }
            let expression = region.expression(in: map.code).trimmingCharacters(in: .whitespacesAndNewlines)
            guard expression.utf16.count <= 12_000 else { continue }
            // The closing line's newline reserves a preview row. At EOF use the last source character.
            var contentEnd = 0
            source.getLineStart(nil, end: nil, contentsEnd: &contentEnd,
                                for: NSRange(location: closing.location, length: 0))
            let anchor = min(contentEnd, NSMaxRange(block) - 1)
            let editing = selection.length == 0
                ? NSLocationInRange(selection.location, block)
                    || (selection.location == source.length && selection.location == NSMaxRange(closing))
                : NSIntersectionRange(selection, block).length != 0
            guard !expression.isEmpty || editing else { continue }
            all.append(Block(range: block, anchor: anchor, start: region.body.location,
                             formula: PreviewFormula(expression, definitions: macros), showsSource: editing))
        }
        blocks = all
        let middle = (first + last) / 2
        let candidates = all
            .filter { $0.range.location < nearbyEnd && NSMaxRange($0.range) >= nearbyStart }
            .sorted { abs($0.range.location - middle) < abs($1.range.location - middle) }
            .prefix(12)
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
                guard let created = FormulaView(bundle: .main) else { continue }
                view = created
                view.frame = NSRect(x: 0, y: 0, width: max(100, viewport.width - 60), height: 100)
                view.isHidden = true
                editor.addSubview(view, positioned: .below, relativeTo: nil)
                view.onRendered = { [weak self] formula, size, points in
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
                }
            }
            next[position] = view
            view.onClick = { [weak self] in self?.edit(position: position) }
            view.render(block.formula, dark: dark, fontSize: fontSize)
        }
        for view in available.values { view.removeFromSuperview() }
        views = next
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
        let top = frame.minY
        let origin = editor.textContainerOrigin
        let character = editor.characterIndexForInsertion(at: NSPoint(x: inset, y: top))
        func lineTop() -> CGFloat? {
            guard character < (editor.string as NSString).length else { return nil }
            return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
        }
        let wasInBlock = editor.folding.formulas.contains { NSLocationInRange(character, $0.range) }
        let previousTop = top > 0 && !wasInBlock ? lineTop() : nil
        editor.folding.setFormulas(ready, in: editor)
        manager.ensureLayout(for: container)
        let positions = Set(ready.map(\.range.location))
        for (position, view) in views where !positions.contains(position) && !view.isHidden {
            view.isHidden = true
        }
        if let previousTop, let newTop = lineTop(), abs(newTop - previousTop) > 0.5 {
            scroll.contentView.scroll(to: NSPoint(x: frame.minX, y: max(0, top + newTop - previousTop)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        for formula in ready {
            guard let view = views[formula.range.location] else { continue }
            guard let rendered = view.renderedFormula, formula.showsSource || rendered == view.formula else {
                view.isHidden = true
                continue
            }
            let glyph = manager.glyphIndexForCharacter(at: formula.anchor)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let placement = NSRect(x: inset, y: origin.y + line.maxY - formula.height, width: width, height: formula.height)
            if view.frame != placement { view.frame = placement }
            if view.isHidden { view.isHidden = false }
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
        identifier = NSUserInterfaceItemIdentifier("InlineMathPreview")
        setAccessibilityLabel("块公式预览")
        setAccessibilityHelp("点按编辑公式")
        navigationDelegate = self
        underPageBackgroundColor = PaperPalette.source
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
            let size: NSSize?
            if let metrics = result as? [Double], metrics.count == 2, metrics[0] > 0, metrics[1] > 0 {
                self.renderedFormula = request.formula
                size = NSSize(width: metrics[0], height: metrics[1])
            } else {
                if clear || request.formula.expression.isEmpty { self.renderedFormula = nil }
                size = nil
            }
            self.onRendered?(request.formula, size, request.fontSize)
        }
    }
}
