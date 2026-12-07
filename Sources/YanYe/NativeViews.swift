import AppKit
import PDFKit
import SwiftUI

enum PaperPalette {
    static let accent = color("415F99", "B4BEFE")
    static let chrome = color("F0F0F4", "242437")
    static let sidebar = color("F1F1F5", "202033")
    static let source = color("F6F5F7", "1E1E2E")
    static let desk = color("E5E6ED", "181825")
    static let ink = color("41445D", "CDD6F4")
    static let sidebarHeading = color("252838", "EBEEFA")
    static let command = color("2F5E9B", "89B4FA")
    static let math = color("8C4C38", "F9C99D")
    static let mathDelimiter = color("276B50", "A6E3A1")
    static let mathCommand = color("9E3365", "F38BA8")
    static let mathNumber = color("1F6E75", "94E2D5")
    static let comment = color("636781", "A6ADC8")
    static let cursor = color("41445D", "F5E0DC")
    static let selection = color("DADFED", "393A53")
    static let floating = color("FAF9FB", "29293D")
    static let activeRow = color("DEE3F1", "34354D")

    private static func color(_ light: String, _ dark: String) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let hex = match == .darkAqua || match == .accessibilityHighContrastDarkAqua ? dark : light
            let value = Int(hex, radix: 16) ?? 0
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
}

@MainActor
final class SourceTypography: ObservableObject {
    static let shared = SourceTypography()
    static let defaultSize = 16
    static let limits = 10...32
    private static let key = "EditorFontSize"

    @Published private(set) var size = {
        let saved = UserDefaults.standard.object(forKey: SourceTypography.key) as? Int ?? SourceTypography.defaultSize
        return min(max(saved, SourceTypography.limits.lowerBound), SourceTypography.limits.upperBound)
    }()

    func setSize(_ value: Int) {
        let value = min(max(value, Self.limits.lowerBound), Self.limits.upperBound)
        guard size != value else { return }
        size = value
        UserDefaults.standard.set(value, forKey: Self.key)
    }
}

final class ManuscriptTextView: NSTextView {
    var assistance: EditorAssistance?
    var math: EditorMath?
    let folding = SourceFolding()
    private(set) var textGeneration: UInt64 = 0
    private var processingTypedKey = false
    private var caretAnimator: CaretAnimator?
    private var pendingBlinkReset = false
    private var windowKeyObservers: [NSObjectProtocol] = []

    var lineNumbers: SourceLineNumbers? { enclosingScrollView?.verticalRulerView as? SourceLineNumbers }

    func noteTextChanged() {
        textGeneration &+= 1
        lineNumbers?.refresh()
    }

    override func keyDown(with event: NSEvent) {
        let key = KeyStroke(event: event)
        let tab = key == KeyStroke("tab")
        if tab, assistance?.isInSnippet != true,
           math?.expandOnTab(allowFraction: assistance?.isSuggesting != true) == true { return }
        if tab, assistance?.isSuggesting != true,
           math?.insertAlignmentKey(newLine: false, nextTabStop: assistance?.nextTabStop) == true { return }
        if assistance?.handle(event) == true { return }
        if key == KeyStroke("enter"), math?.insertAlignmentKey(newLine: true) == true { return }
        if tab, math?.tabOut() == true { return }
        processingTypedKey = event.modifierFlags.intersection([.command, .control]).isEmpty && !hasMarkedText()
        defer { processingTypedKey = false }
        super.keyDown(with: event)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if processingTypedKey, let text = insertString as? String, text.count == 1 {
            processingTypedKey = false
            let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
            if math?.expandTyped(text, at: range) == true { return }
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    override func deleteBackward(_ sender: Any?) {
        if math?.deleteEmptyMath() == true { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if math?.deleteEmptyMath() == true { return }
        super.deleteForward(sender)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, assistance?.isSuggesting == true { assistance?.dismiss() }
        if resigned {
            math?.hidePreview()
            math?.breakSnippetSequence()
            caretAnimator?.hide()
        }
        return resigned
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            pendingBlinkReset = true
            DispatchQueue.main.async { [weak self] in self?.math?.refreshPreview() }
        }
        return accepted
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point) { return hit }
        // AppKit's NSTextView.hitTest ignores the right textContainerInset strip; route clicks there to the editor.
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        assistance?.dismiss()
        math?.breakSnippetSequence()
        let point = convert(event.locationInWindow, from: nil)
        if folding.clickIndicator(at: point, in: self) { return }
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
           let position = folding.inlineEditingPosition(at: point, in: self) {
            window?.makeFirstResponder(self)
            revealInlineFormula(at: position)
            return
        }
        super.mouseDown(with: event)
        if event.clickCount == 1, !event.modifierFlags.contains(.shift) {
            snapBeforeSoftWrapSpace(at: point)
        }
    }

    override func moveUp(_ sender: Any?) {
        super.moveUp(sender)
        snapBeforeSoftWrapSpace()
    }

    override func moveDown(_ sender: Any?) {
        super.moveDown(sender)
        snapBeforeSoftWrapSpace()
    }

    override func pageUp(_ sender: Any?) {
        super.pageUp(sender)
        snapBeforeSoftWrapSpace()
    }

    override func pageDown(_ sender: Any?) {
        super.pageDown(sender)
        snapBeforeSoftWrapSpace()
    }

    override func moveToEndOfLine(_ sender: Any?) {
        super.moveToEndOfLine(sender)
        snapBeforeSoftWrapSpace()
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        super.moveToRightEndOfLine(sender)
        snapBeforeSoftWrapSpace()
    }

    private func snapBeforeSoftWrapSpace(at point: NSPoint? = nil) {
        let selection = selectedRange()
        guard selection.length == 0, selectionAffinity == .upstream,
              let layout = layoutManager, let source = textStorage?.mutableString else { return }
        var target = selection.location
        guard target > 0, target <= source.length else { return }
        let lineGlyph = layout.glyphIndexForCharacter(at: target - 1)
        guard layout.isValidGlyphIndex(lineGlyph) else { return }
        var glyphRange = NSRange()
        let lineRect = layout.lineFragmentRect(forGlyphAt: lineGlyph, effectiveRange: &glyphRange)
        let lineStart = layout.characterIndexForGlyph(at: glyphRange.location)
        if let point {
            let yInContainer = point.y - textContainerOrigin.y
            guard lineRect.minY <= yInContainer, yInContainer <= lineRect.maxY else { return }
        }
        while target > lineStart, source.character(at: target - 1) == 32 {
            target -= 1
        }
        guard target < selection.location else { return }
        setSelectedRange(NSRange(location: target, length: 0), affinity: .downstream, stillSelecting: false)
    }

    override func moveRight(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let position = folding.enteringInlineFormula(from: selection.location, movingRight: true) {
            revealInlineFormula(at: position)
            return
        }
        if selection.length == 0, selectionAffinity == .upstream, isSoftWrapAfterVisibleChar(at: selection.location) {
            setSelectedRange(selection, affinity: .downstream, stillSelecting: false)
            return
        }
        super.moveRight(sender)
        let updated = selectedRange()
        if selection.length == 0, updated.length == 0, updated.location == selection.location + 1,
           selectionAffinity == .downstream, isSoftWrapAfterVisibleChar(at: updated.location) {
            setSelectedRange(updated, affinity: .upstream, stillSelecting: false)
        }
    }

    override func moveLeft(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let position = folding.enteringInlineFormula(from: selection.location, movingRight: false) {
            revealInlineFormula(at: position)
            return
        }
        if selection.length == 0, selectionAffinity == .downstream, isSoftWrapAfterVisibleChar(at: selection.location) {
            setSelectedRange(selection, affinity: .upstream, stillSelecting: false)
            return
        }
        super.moveLeft(sender)
    }

    private func isSoftWrapAfterVisibleChar(at position: Int) -> Bool {
        guard let source = textStorage?.mutableString, let layout = layoutManager,
              position > 0, position < source.length else { return false }
        let character = source.character(at: position - 1)
        guard character != 32, character != 9, character != 10, character != 13 else { return false }
        let previousGlyph = layout.glyphIndexForCharacter(at: position - 1)
        let currentGlyph = layout.glyphIndexForCharacter(at: position)
        guard layout.isValidGlyphIndex(previousGlyph), layout.isValidGlyphIndex(currentGlyph) else { return false }
        let previousLine = layout.lineFragmentRect(forGlyphAt: previousGlyph, effectiveRange: nil)
        let currentLine = layout.lineFragmentRect(forGlyphAt: currentGlyph, effectiveRange: nil)
        return abs(previousLine.minY - currentLine.minY) > 0.5
    }

    private func revealInlineFormula(at position: Int) {
        setSelectedRange(NSRange(location: position, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in windowKeyObservers { NotificationCenter.default.removeObserver(observer) }
        windowKeyObservers.removeAll()
        if let window {
            let center = NotificationCenter.default
            windowKeyObservers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.window?.firstResponder === self else { return }
                    self.updateInsertionPointStateAndRestartTimer(true)
                }
            })
            windowKeyObservers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.caretAnimator?.hide() }
            })
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.math?.attachPreviews()
            }
        } else {
            assistance?.reset()
            math?.detachPreviews()
            caretAnimator?.hide()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        folding.syncInlineFormulaLayers(in: self, force: true)
        math?.refreshPreview()
        caretAnimator?.updateAppearance(color: insertionPointColor)
    }

    override func layout() {
        super.layout()
        caretAnimator?.syncBounds()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // The text view has laid out the visible glyphs before placing the formula layers.
        folding.syncInlineFormulaLayers(in: self)
        folding.drawIndicators(in: self, dirty: dirtyRect)
    }

    override func updateInsertionPointStateAndRestartTimer(_ flag: Bool) {
        if flag { pendingBlinkReset = true }
        super.updateInsertionPointStateAndRestartTimer(flag)
        if !shouldDrawInsertionPoint || selectedRange().length > 0 || !isEditable {
            pendingBlinkReset = false
            caretAnimator?.hide()
        } else if flag {
            caretAnimator?.markActive()
        }
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard shouldDrawInsertionPoint, selectedRange().length == 0, isEditable else {
            caretAnimator?.hide()
            return
        }
        // CaretAnimator drives the breathing fade cycle; ignore AppKit's timer-off toggles.
        guard flag else { return }
        let reset = pendingBlinkReset
        pendingBlinkReset = false
        ensureCaretAnimator().update(rect: fittedInsertionRect(rect), color: color, resetBlink: reset)
    }

    func resetCaretAnimation() {
        pendingBlinkReset = true
        caretAnimator?.reset()
    }

    private func ensureCaretAnimator() -> CaretAnimator {
        if let caretAnimator { return caretAnimator }
        let animator = CaretAnimator(editor: self)
        caretAnimator = animator
        return animator
    }

    func fittedInsertionRect(_ rect: NSRect) -> NSRect {
        guard let font = typingAttributes[.font] as? NSFont else { return rect }
        let height = min(rect.height, ceil(font.capHeight - font.descender))
        guard height > 0, height < rect.height else { return rect }
        let origin = textContainerOrigin
        var baseline: CGFloat
        if let layout = layoutManager {
            let descentSpace = layout.defaultLineHeight(for: font) - layout.defaultBaselineOffset(for: font)
            baseline = rect.maxY - descentSpace
        } else {
            baseline = rect.midY + height / 2 + font.descender
        }

        let length = textStorage?.length ?? 0
        if let layout = layoutManager, let container = textContainer, length > 0 {
            let yInContainer = rect.midY - origin.y
            let extra = layout.extraLineFragmentRect
            let inExtraLine = extra.height > 0 && yInContainer >= extra.minY && yInContainer <= extra.maxY
            if !inExtraLine {
                let point = NSPoint(x: max(0, rect.minX - origin.x), y: yInContainer)
                let position = min(selectedRange().location, length)
                let candidate = layout.glyphIndexForCharacter(at: min(position, length - 1))
                let glyph: Int
                if layout.isValidGlyphIndex(candidate) {
                    let candidateLine = layout.lineFragmentRect(forGlyphAt: candidate, effectiveRange: nil)
                    if candidateLine.minY <= yInContainer, yInContainer <= candidateLine.maxY {
                        glyph = candidate
                    } else {
                        // Upstream affinity at soft wraps and EOF points at the next line; look up the line at rect.
                        glyph = layout.glyphIndex(for: point, in: container)
                    }
                } else {
                    glyph = layout.glyphIndex(for: point, in: container)
                }
                if layout.isValidGlyphIndex(glyph) {
                    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let glyphY = layout.location(forGlyphAt: glyph).y
                    // Blank "\n" lines report glyphY == line.height; keep the font's typographic baseline there.
                    if line.minY <= yInContainer, yInContainer <= line.maxY, glyphY > 0, glyphY < line.height - 0.5 {
                        let lineBaseline = origin.y + line.minY + glyphY
                        if lineBaseline > rect.minY, lineBaseline <= rect.maxY {
                            baseline = lineBaseline
                        }
                    }
                }
            }
        }

        let top = baseline - font.capHeight
        return NSRect(x: rect.minX, y: min(max(top.rounded(), rect.minY), rect.maxY - height),
                      width: rect.width, height: height)
    }
}

struct SourceEditor: NSViewRepresentable {
    @ObservedObject var model: Workspace
    @ObservedObject private var typography = SourceTypography.shared
    @AppStorage(SourceLineNumbers.preferenceKey) private var showsLineNumbers = true

    func makeNSView(context: Context) -> NSScrollView {
        let source = NSTextView.scrollableTextView()
        let container = NSTextContainer()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.widthTracksTextView = true
        let editor = ManuscriptTextView(frame: source.contentView.bounds, textContainer: container)
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 30, height: 20)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.drawsBackground = true
        editor.backgroundColor = PaperPalette.source
        editor.insertionPointColor = PaperPalette.cursor
        editor.selectedTextAttributes = [.backgroundColor: PaperPalette.selection]
        editor.delegate = context.coordinator
        editor.assistance = EditorAssistance(editor: editor, model: model)
        editor.math = EditorMath(editor: editor, model: model)
        let coordinator = context.coordinator
        editor.math?.onBackgroundMapReady = { [weak coordinator, weak editor] in
            guard let coordinator, let editor else { return }
            coordinator.refreshVisibleStyle(in: editor)
        }
        layout.delegate = editor.folding
        editor.setAccessibilityLabel("LaTeX 源稿")
        source.documentView = editor
        source.borderType = .noBorder
        source.drawsBackground = true
        source.backgroundColor = PaperPalette.source
        source.hasHorizontalScroller = false
        source.autohidesScrollers = true
        let lineNumbers = SourceLineNumbers(scrollView: source, orientation: .verticalRuler)
        lineNumbers.clipsToBounds = true
        lineNumbers.reservedThicknessForMarkers = 0
        lineNumbers.ruleThickness = 38
        source.verticalRulerView = lineNumbers
        source.hasVerticalRuler = true
        source.rulersVisible = showsLineNumbers
        context.coordinator.observe(editor, in: source)
        context.coordinator.load(editor, text: model.text, range: model.selection)
        model.editor = editor
        return source
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ManuscriptTextView else { return }
        if scroll.rulersVisible != showsLineNumbers {
            scroll.rulersVisible = showsLineNumbers
            editor.lineNumbers?.refresh()
        }
        let coordinator = context.coordinator
        coordinator.setFontSize(typography.size, for: editor)
        guard coordinator.revision != model.editorRevision else { return }
        coordinator.revision = model.editorRevision
        let changedBuffer = coordinator.active != model.active
        coordinator.active = model.active
        if changedBuffer || coordinator.loadedTextRevision != model.textRevision {
            coordinator.load(editor, text: model.text, range: model.selection)
        }
        if let range = model.revealRange {
            coordinator.isUpdating = true
            editor.folding.reveal(at: range.location, in: editor)
            editor.setSelectedRange(range)
            editor.lineNumbers?.needsDisplay = true
            editor.math?.refreshPreview()
            editor.scrollRangeToVisible(range)
            editor.assistance?.dismiss()
            if let indicator = model.revealIndicator {
                editor.showFindIndicator(for: indicator)
            }
            coordinator.isUpdating = false
            coordinator.styleVisibleIfNeeded(in: editor)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let model: Workspace
        var active: URL?
        var revision: Int
        private(set) var loadedTextRevision: UInt64?
        var isUpdating = false
        private var pendingTextEdit = false
        private var fontSize: Int
        private var base: [NSAttributedString.Key: Any]
        private var pendingStyle: Task<Void, Never>?
        private var pendingDiagnostics: Task<Void, Never>?
        private weak var observedEditor: ManuscriptTextView?
        private weak var observedClipView: NSClipView?
        private weak var observedStorage: NSTextStorage?
        private var lastStyle: (generation: UInt64, range: NSRange)?
        private var lastDiagnostics: (generation: UInt64, issues: [TeXStructure.Diagnostic])?
        private static let largeDocumentThreshold = 30_000
        private static let proseTokens = try! NSRegularExpression(
            pattern: #"\\%|%[^\r\n]*|\\[A-Za-z@]+\*?|\\[^ \r\n]|[{}\[\]&]|\${1,2}"#
        )
        private static let mathSubtokens = try! NSRegularExpression(
            pattern: #"\\[A-Za-z@]+\*?|\\[^ \r\n]|[{}\[\]_^&]|\d+(?:\.\d+)?"#
        )
        private static let commentTokens = try! NSRegularExpression(
            pattern: #"\\\\|\\%|%[^\r\n]*"#
        )

        init(_ model: Workspace) {
            self.model = model
            active = model.active
            revision = model.editorRevision
            fontSize = SourceTypography.shared.size
            base = Self.attributes(size: fontSize)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func observe(_ editor: ManuscriptTextView, in scroll: NSScrollView) {
            if let clip = observedClipView {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
            }
            if let storage = observedStorage {
                NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: storage)
            }
            scroll.contentView.postsBoundsChangedNotifications = true
            observedEditor = editor
            observedClipView = scroll.contentView
            observedStorage = editor.textStorage
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(viewportDidScroll(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scroll.contentView
            )
            if let storage = editor.textStorage {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(storageDidProcessEditing(_:)),
                    name: NSTextStorage.didProcessEditingNotification,
                    object: storage
                )
            }
        }

        @objc private func storageDidProcessEditing(_ notification: Notification) {
            guard let storage = notification.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            observedEditor?.noteTextChanged()
        }

        @objc private func viewportDidScroll(_ notification: Notification) {
            observedEditor?.lineNumbers?.needsDisplay = true
            guard !isUpdating, let editor = observedEditor else { return }
            editor.folding.syncInlineFormulaLayers(in: editor)
            styleVisibleIfNeeded(in: editor)
        }

        func refreshVisibleStyle(in editor: ManuscriptTextView) {
            let text = editor.string
            let target = visibleStyleRange(for: editor, in: text as NSString)
            style(editor, text: text, range: target, includeDiagnostics: false)
        }

        func styleVisibleIfNeeded(in editor: ManuscriptTextView) {
            guard let storage = editor.textStorage, storage.length > Self.largeDocumentThreshold,
                  let layout = editor.layoutManager, let container = editor.textContainer else { return }
            let visible = viewportCharacterRange(for: editor, layout: layout, container: container, length: storage.length)
            // A scroll changes the viewport, not the text generation.
            if let lastStyle, lastStyle.generation == editor.textGeneration,
               visible.location >= lastStyle.range.location,
               NSMaxRange(visible) <= NSMaxRange(lastStyle.range) {
                return
            }
            let target = visibleStyleRange(around: visible, in: storage.mutableString)
            style(editor, text: editor.string, range: target, includeDiagnostics: false)
        }

        private static func attributes(size: Int) -> [NSAttributedString.Key: Any] {
            let points = CGFloat(size)
            let font = NSFont(name: "Menlo", size: points) ?? NSFont.monospacedSystemFont(ofSize: points, weight: .regular)
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = ceil(points * 1.5)
            paragraph.maximumLineHeight = paragraph.minimumLineHeight
            paragraph.defaultTabInterval = ceil((" " as NSString).size(withAttributes: [.font: font]).width * 4)
            return [.font: font, .foregroundColor: PaperPalette.ink, .paragraphStyle: paragraph]
        }

        func setFontSize(_ size: Int, for editor: ManuscriptTextView) {
            guard fontSize != size, let layout = editor.layoutManager, let container = editor.textContainer,
                  let scroll = editor.enclosingScrollView else { return }
            let origin = scroll.contentView.bounds.origin
            let point = NSPoint(x: 0, y: max(0, origin.y - editor.textContainerOrigin.y))
            let character = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            let previousY = lineTop(for: character, in: layout)
            fontSize = size
            base = Self.attributes(size: size)
            normalizeTypography(in: editor)
            layout.ensureLayout(for: container)
            if let previousY, let newY = lineTop(for: character, in: layout) {
                let requested = NSPoint(x: origin.x, y: max(0, origin.y + newY - previousY))
                scroll.contentView.scroll(to: requested)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            editor.assistance?.dismiss()
            styleVisibleIfNeeded(in: editor)
            editor.math?.refreshPreview()
        }

        private func lineTop(for character: Int, in layout: NSLayoutManager) -> CGFloat? {
            guard let length = layout.textStorage?.length, character < length else { return nil }
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
        }

        private func normalizeTypography(in editor: ManuscriptTextView) {
            guard let storage = editor.textStorage else { return }
            isUpdating = true
            if storage.length > 0 {
                storage.addAttributes(base, range: NSRange(location: 0, length: storage.length))
            }
            editor.typingAttributes = base
            isUpdating = false
            editor.needsDisplay = true
            editor.lineNumbers?.refresh()
        }

        func load(_ editor: ManuscriptTextView, text: String, range: NSRange) {
            pendingStyle?.cancel()
            pendingDiagnostics?.cancel()
            lastStyle = nil
            lastDiagnostics = nil
            editor.assistance?.reset()
            let prepared = model.reloadedMath.flatMap { $0.revision == model.textRevision ? $0.map : nil }
            isUpdating = true
            editor.math?.beginReload(preservingBlockViews: prepared != nil)
            editor.folding.clear(in: editor)
            editor.resetCaretAnimation()
            editor.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: base))
            editor.noteTextChanged()
            if let prepared { editor.math?.installReloadedMap(prepared, in: editor) }
            loadedTextRevision = model.textRevision
            editor.typingAttributes = base
            let source = text as NSString
            let target = visibleStyleRange(for: editor, in: source)
            let isLarge = source.length > Self.largeDocumentThreshold
            style(editor, text: text, range: target, includeDiagnostics: !isLarge)
            if isLarge {
                scheduleDiagnostics(for: editor, text: text, delay: .zero)
            }
            editor.setSelectedRange(range)
            isUpdating = false
            editor.math?.finishReload()
        }

        func undoManager(for view: NSTextView) -> UndoManager? { model.undoManager }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            if let editor = view as? ManuscriptTextView, !isUpdating {
                if replacementString != nil { pendingTextEdit = true }
                editor.assistance?.willEdit(range, replacement: replacementString)
                editor.folding.change(range, replacement: replacementString, in: editor)
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            pendingTextEdit = false
            guard !isUpdating, let editor = notification.object as? ManuscriptTextView else { return }
            if model.undoManager.isUndoing || model.undoManager.isRedoing {
                editor.assistance?.reset()
                editor.math?.breakSnippetSequence()
                normalizeTypography(in: editor)
            }
            let text = editor.string
            model.edit(text, knownChanged: true)
            loadedTextRevision = model.textRevision
            model.select(editor.selectedRange())
            editor.assistance?.didEdit()
            editor.math?.scheduleRefreshPreview()
            pendingStyle?.cancel()
            pendingDiagnostics?.cancel()
            let isLarge = (editor.textStorage?.length ?? 0) > Self.largeDocumentThreshold
            pendingStyle = Task { [weak self, weak editor] in
                try? await Task.sleep(for: .milliseconds(85))
                guard !Task.isCancelled, let self, let editor, !editor.hasMarkedText() else { return }
                let current = editor.string
                let source = current as NSString
                let target = self.visibleStyleRange(for: editor, in: source)
                self.style(editor, text: current, range: target, includeDiagnostics: !isLarge)
            }
            if isLarge {
                scheduleDiagnostics(for: editor, text: text, delay: .milliseconds(220))
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? ManuscriptTextView)?.lineNumbers?.needsDisplay = true
            guard !isUpdating, let editor = notification.object as? ManuscriptTextView else { return }
            model.select(editor.selectedRange())
            editor.typingAttributes = base
            editor.assistance?.selectionChanged()
            if pendingTextEdit && (editor.textStorage?.length ?? 0) > 40_000 {
                editor.math?.scheduleRefreshPreview()
            } else {
                editor.math?.refreshPreview()
            }
        }

        private func viewportCharacterRange(for editor: NSTextView, layout: NSLayoutManager,
                                            container: NSTextContainer, length: Int) -> NSRange {
            guard length > 0 else { return NSRange(location: 0, length: 0) }
            let viewport = editor.visibleRect
            let rect = NSRect(x: 0, y: max(0, viewport.minY - editor.textContainerOrigin.y),
                              width: max(1, container.size.width), height: max(1, viewport.height + editor.textContainerOrigin.y))
            let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container)
            let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let location = min(max(0, range.location), length)
            return NSRange(location: location, length: min(range.length, length - location))
        }

        private func visibleStyleRange(for editor: NSTextView, in source: NSString) -> NSRange {
            let length = source.length
            guard length > Self.largeDocumentThreshold,
                  let layout = editor.layoutManager,
                  let container = editor.textContainer else {
                return NSRange(location: 0, length: length)
            }
            let visible = viewportCharacterRange(for: editor, layout: layout, container: container, length: length)
            return visibleStyleRange(around: visible, in: source)
        }

        private func visibleStyleRange(around visible: NSRange, in source: NSString) -> NSRange {
            let length = source.length
            let start = max(0, visible.location - 3_000)
            let end = min(length, NSMaxRange(visible) + (visible.length == 0 ? 8_000 : 3_000))
            let lineStart = source.lineRange(for: NSRange(location: start, length: 0)).location
            let lineEnd = end < length ? NSMaxRange(source.lineRange(for: NSRange(location: end, length: 0))) : length
            return NSRange(location: lineStart, length: max(0, lineEnd - lineStart))
        }

        private func scheduleDiagnostics(for editor: ManuscriptTextView, text: String, delay: Duration) {
            pendingDiagnostics?.cancel()
            let isBib = model.active?.pathExtension.lowercased() == "bib"
            let generation = editor.textGeneration
            let revision = model.textRevision
            pendingDiagnostics = Task { [weak self, weak editor] in
                if delay > .zero {
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                }
                let diagnostics: [TeXStructure.Diagnostic] = if isBib {
                    []
                } else {
                    await Task.detached(priority: .utility) {
                        TeXStructure.diagnostics(in: text)
                    }.value
                }
                guard !Task.isCancelled, let self, let editor,
                      editor.textGeneration == generation, self.model.textRevision == revision else { return }
                self.lastDiagnostics = (generation, diagnostics)
                if let layout = editor.layoutManager, let storage = editor.textStorage {
                    let target = self.visibleStyleRange(for: editor, in: storage.mutableString)
                    self.applyDiagnostics(diagnostics, to: layout, range: target)
                }
                self.model.updateSyntaxIssues(diagnostics)
            }
        }

        private func applyDiagnostics(_ diagnostics: [TeXStructure.Diagnostic], to layout: NSLayoutManager, range: NSRange) {
            layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
            layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: range)
            let limit = NSMaxRange(range)
            for issue in diagnostics {
                let issueRange = NSRange(location: issue.offset, length: issue.length)
                let visibleIssue = NSIntersectionRange(issueRange, range)
                guard visibleIssue.length > 0, NSMaxRange(visibleIssue) <= limit else { continue }
                layout.addTemporaryAttributes([
                    .underlineStyle: NSUnderlineStyle.patternDot.rawValue | NSUnderlineStyle.single.rawValue,
                    .underlineColor: NSColor.systemOrange
                ], forCharacterRange: visibleIssue)
            }
        }

        private func style(_ editor: ManuscriptTextView, text: String, range: NSRange, includeDiagnostics: Bool) {
            guard let layout = editor.layoutManager else { return }
            let source = text as NSString
            let isBib = model.active?.pathExtension.lowercased() == "bib"
            let generation = editor.textGeneration
            lastStyle = (generation, range)
            // Highlighting is draw-only. Typing, wrapping and caret geometry use the source font.
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            Self.proseTokens.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let tokenRange = match?.range else { return }
                let token = source.substring(with: tokenRange)
                guard !token.hasPrefix("%") else { return }
                let color = token.hasPrefix("$") ? PaperPalette.mathDelimiter : PaperPalette.command
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: tokenRange)
            }
            if !isBib {
                let mathMap: TeXMathMap? = if let math = editor.math {
                    math.syncContext(for: text)
                } else if source.length <= Self.largeDocumentThreshold {
                    TeXMathMap(text)
                } else {
                    nil
                }
                if let mathMap {
                    let mathText = mathMap.code as String
                    let rangeEnd = NSMaxRange(range)
                    let startIndex = Self.firstRegionIndex(atOrAfter: range.location, in: mathMap.regions)
                    for region in mathMap.regions[startIndex...] {
                        if region.opening.location >= rangeEnd { break }
                        let body = NSIntersectionRange(region.body, range)
                        if body.length > 0 {
                            layout.addTemporaryAttribute(.foregroundColor, value: PaperPalette.math, forCharacterRange: body)
                            Self.mathSubtokens.enumerateMatches(in: mathText, range: body) { match, _, _ in
                                guard let subrange = match?.range, subrange.length > 0 else { return }
                                let first = mathMap.code.character(at: subrange.location)
                                let color: NSColor
                                if first == 92 {
                                    color = PaperPalette.mathCommand
                                } else if first >= 48 && first <= 57 {
                                    color = PaperPalette.mathNumber
                                } else {
                                    color = PaperPalette.command
                                }
                                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: subrange)
                            }
                        }
                        if !region.delimiter.hasPrefix("\\begin") {
                            let opening = NSIntersectionRange(region.opening, range)
                            if opening.length > 0 {
                                layout.addTemporaryAttribute(.foregroundColor, value: PaperPalette.mathDelimiter, forCharacterRange: opening)
                            }
                            if let closing = region.closing {
                                let closingRange = NSIntersectionRange(closing, range)
                                if closingRange.length > 0 {
                                    layout.addTemporaryAttribute(.foregroundColor, value: PaperPalette.mathDelimiter, forCharacterRange: closingRange)
                                }
                            }
                        }
                    }
                }
            }
            Self.commentTokens.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let commentRange = match?.range, commentRange.length > 0,
                      source.character(at: commentRange.location) == 37 else { return }
                layout.addTemporaryAttribute(.foregroundColor, value: PaperPalette.comment, forCharacterRange: commentRange)
            }
            if includeDiagnostics {
                let diagnostics = isBib ? [] : TeXStructure.diagnostics(in: text)
                lastDiagnostics = (generation, diagnostics)
                applyDiagnostics(diagnostics, to: layout, range: range)
                let revision = model.textRevision
                DispatchQueue.main.async { [weak self, weak editor] in
                    guard let self, editor?.textGeneration == generation, self.model.textRevision == revision else { return }
                    self.model.updateSyntaxIssues(diagnostics)
                }
            } else if let lastDiagnostics, lastDiagnostics.generation == generation {
                applyDiagnostics(lastDiagnostics.issues, to: layout, range: range)
            }
        }

        private static func firstRegionIndex(atOrAfter offset: Int, in regions: [TeXMathRegion]) -> Int {
            var lower = 0
            var upper = regions.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                let region = regions[middle]
                let end = region.closing.map(NSMaxRange) ?? NSMaxRange(region.body)
                if end <= offset { lower = middle + 1 }
                else { upper = middle }
            }
            return lower
        }
    }
}

struct PDFPaper: NSViewRepresentable {
    @ObservedObject var model: Workspace

    func makeNSView(context: Context) -> PaperView {
        let view = PaperView()
        view.workspace = model
        view.backgroundColor = PaperPalette.desk
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        view.minScaleFactor = 0.2
        view.maxScaleFactor = 4
        view.setAccessibilityLabel("PDF 预览")
        view.setAccessibilityHelp("双击 PDF 正文跳转到源稿。按住 Option 并滚动可缩放。")
        model.preview = view
        return view
    }

    func updateNSView(_ view: PaperView, context: Context) {
        guard view.loadedPreviewRevision != model.pdfRevision else { return }
        view.load(model.pdfData)
        view.loadedPreviewRevision = model.pdfRevision
    }
}

final class PaperView: PDFView {
    weak var workspace: Workspace?
    var loadedPreviewRevision: UInt64?
    private var loadedData: Data?
    private var fitsWidth = true
    private var previewMonitor: Any?
    private var zoomScrollGesture = false
    private var observers: [NSObjectProtocol] = []
    private var highlights: [(PDFPage, PDFAnnotation)] = []
    private var syncPageText: [Int: PDFSyncText.PageText] = [:]
    private var highlightTask: Task<Void, Never>?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        backgroundColor = PaperPalette.desk
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard window != nil else { return }
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportState() }
            })
        }
        previewMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, let workspace = self.workspace, workspace.showingPreview,
                  event.window === self.window else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            guard self.visibleRect.contains(point) else { return event }
            if event.type == .scrollWheel {
                return self.handleScrollZoom(event, at: point) ? nil : event
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let reverseClick = modifiers == .command || (modifiers.isEmpty && event.clickCount == 2)
            guard reverseClick, let page = self.page(for: point, nearest: false) else { return event }
            self.syncToSource(at: self.convert(point, to: page), on: page)
            return nil
        }
        reportState()
    }

    func syncToSource(at coordinate: CGPoint, on page: PDFPage) {
        guard let workspace, loadedPreviewRevision == workspace.pdfRevision, let document else { return }
        let bounds = page.bounds(for: .mediaBox)
        let index = document.index(for: page)
        let query = searchableText(at: index, in: document).flatMap {
            PDFSyncText.ReverseQuery(page: $0, clickedAt: coordinate, on: page,
                previous: searchableText(at: index - 1, in: document), next: searchableText(at: index + 1, in: document))
        }
        workspace.syncToSource(Typesetter.PDFLocation(page: index + 1,
            x: coordinate.x - bounds.minX, y: bounds.maxY - coordinate.y), text: query)
    }

    override func layout() {
        super.layout()
        if let scroll = documentView?.enclosingScrollView {
            scroll.autohidesScrollers = true
        }
        if fitsWidth { applyWidth() }
    }

    func load(_ data: Data?) {
        guard loadedData != data else { return }
        let index = currentPage.flatMap { document?.index(for: $0) } ?? 0
        let destination = currentDestination
        let previousScale = scaleFactor
        clearHighlight()
        syncPageText.removeAll()
        loadedData = data
        document = data.flatMap(PDFDocument.init(data:))
        guard let document, document.pageCount > 0 else {
            reportState()
            return
        }
        if fitsWidth { applyWidth() } else { scaleFactor = previousScale }
        if let page = document.page(at: min(index, document.pageCount - 1)) {
            if let destination, index < document.pageCount {
                go(to: PDFDestination(page: page, at: destination.point))
            } else {
                let bounds = page.bounds(for: displayBox)
                go(to: PDFDestination(page: page, at: NSPoint(x: bounds.minX, y: bounds.maxY)))
            }
        }
        reportState()
    }

    func fitWidth() {
        fitsWidth = true
        applyWidth()
    }

    func changeZoom(increase: Bool) {
        fitsWidth = false
        if increase { zoomIn(nil) } else { zoomOut(nil) }
    }

    func handleScrollZoom(_ event: NSEvent, at point: NSPoint) -> Bool {
        if !event.momentumPhase.isEmpty {
            let handled = zoomScrollGesture
            if event.momentumPhase.contains(.ended) { zoomScrollGesture = false }
            return handled
        }
        if event.phase.isEmpty || event.phase.contains(.began) { zoomScrollGesture = false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .option else { return false }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return zoomScrollGesture }
        guard let page = page(for: point, nearest: true) else { return false }
        zoomScrollGesture = !event.phase.isEmpty

        let steps = event.hasPreciseScrollingDeltas ? delta / 30 : delta
        let next = min(maxScaleFactor, max(minScaleFactor, scaleFactor * pow(1.15, steps)))
        guard next != scaleFactor else { return true }
        let anchor = convert(point, to: page)
        fitsWidth = false
        scaleFactor = next
        layoutSubtreeIfNeeded()
        if let scroll = documentView?.enclosingScrollView {
            let clip = scroll.contentView
            let cursor = clip.convert(point, from: self)
            let moved = clip.convert(convert(anchor, from: page), from: self)
            var viewport = clip.bounds
            viewport.origin.x += moved.x - cursor.x
            viewport.origin.y += moved.y - cursor.y
            clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
            scroll.reflectScrolledClipView(clip)
        }
        return true
    }

    func locate(_ matches: [Typesetter.ForwardMatch], text: PDFSyncText?, displayMath: Bool = false) -> Bool {
        guard let document else { return false }
        clearHighlight()
        let byPage = Dictionary(grouping: matches, by: { $0.location.page - 1 })
        guard let first = matches.first, let initialPage = document.page(at: first.location.page - 1) else { return false }
        let initialBox = first.rect(on: initialPage, displayBox: displayBox)

        let target: (page: PDFPage, rects: [CGRect])
        if let text, let located = locateText(text, in: document, near: byPage) {
            target = located
        } else if displayMath || (byPage.count == 1 && matches.allSatisfy({
            initialBox.insetBy(dx: -3, dy: -3).intersects($0.rect(on: initialPage, displayBox: displayBox))
        })) {
            guard !initialBox.isEmpty else { return false }
            target = (initialPage, [initialBox])
        } else {
            return false
        }

        let (page, rects) = target
        guard let rect = rects.first else { return false }
        for box in rects {
            let marker = PDFAnnotation(bounds: box, forType: .square, withProperties: nil)
            marker.color = PaperPalette.accent.withAlphaComponent(0.85)
            marker.interiorColor = PaperPalette.accent.withAlphaComponent(0.24)
            let border = PDFBorder()
            border.lineWidth = 0.75
            marker.border = border
            page.addAnnotation(marker)
            highlights.append((page, marker))
        }
        let horizontalOffset = documentView?.enclosingScrollView?.contentView.bounds.minX
        go(to: rect, on: page)
        if let paper = documentView, let scroll = paper.enclosingScrollView {
            let clip = scroll.contentView
            let center = clip.convert(convert(NSPoint(x: rect.midX, y: rect.midY), from: page), from: self)
            var visible = clip.bounds
            // PDFKit reveals the target on both axes. Keep the reader's horizontal pan.
            visible.origin.x = horizontalOffset ?? visible.origin.x
            visible.origin.y = center.y - visible.height / 2
            clip.scroll(to: clip.constrainBoundsRect(visible).origin)
            scroll.reflectScrolledClipView(clip)
        }
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.clearHighlight() }
        }
        return true
    }

    private func locateText(_ query: PDFSyncText, in document: PDFDocument,
                            near hints: [Int: [Typesetter.ForwardMatch]]) -> (PDFPage, [CGRect])? {
        let pages = Set(hints.keys.flatMap { [$0 - 1, $0, $0 + 1] })
        var ranked: [(page: PDFPage, range: NSRange, rects: [CGRect], score: Int)] = []
        for index in pages.sorted() where (0..<document.pageCount).contains(index) {
            guard let page = document.page(at: index), let pageText = searchableText(at: index, in: document) else { continue }
            let boxes = (hints[index] ?? []).map { $0.rect(on: page, displayBox: displayBox).insetBy(dx: -3, dy: -3) }
            let matches = Dictionary(grouping: query.matches(on: pageText,
                previous: searchableText(at: index - 1, in: document),
                next: searchableText(at: index + 1, in: document)), by: \.range)
            for (range, alternatives) in matches {
                guard let score = alternatives.map(\.score).max(),
                      score >= (boxes.isEmpty ? 12 : 2),
                      let selection = page.selection(for: range) else { continue }
                let rects = selection.selectionsByLine().compactMap { lineSelection -> CGRect? in
                    let raw = lineSelection.bounds(for: page)
                    guard !raw.isEmpty else { return nil }
                    let target = lineSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return Self.tightenedRect(raw, matching: target, on: page, hints: boxes)
                }
                guard !rects.isEmpty else { continue }
                let withinHint = rects.contains { rect in
                    boxes.contains { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) }
                }
                // Geometry breaks close ties. A match away from the hinted line needs supporting text.
                guard withinHint || score >= (boxes.isEmpty ? 12 : 7) else { continue }
                let rankedScore = score + (withinHint ? 2 : boxes.isEmpty ? -4 : 0)
                ranked.append((page, range, rects, rankedScore))
            }
        }
        ranked.sort { $0.score > $1.score }
        guard let best = ranked.first else { return nil }
        if ranked.dropFirst().contains(where: { item in
            guard best.score - item.score < 2 else { return false }
            return item.page !== best.page || NSIntersectionRange(item.range, best.range).length == 0
        }) {
            return nil
        }
        return (best.page, best.rects.map { $0.insetBy(dx: -2, dy: -1) })
    }

    private static func tightenedRect(_ rect: CGRect, matching target: String,
                                      on page: PDFPage, hints: [CGRect]) -> CGRect {
        let hintHeight = hints.lazy.map { max(0, $0.height - 6) }.filter { $0 > 4 && $0 < 24 }.min() ?? 13
        let expectedHeight = max(16, hintHeight * 1.45)
        guard rect.height > expectedHeight, rect.width > 2, !target.isEmpty else { return rect }

        let minX = rect.minX + min(1, rect.width * 0.25)
        let maxX = rect.maxX - min(1, rect.width * 0.25)
        func matchesTarget(atY y: CGFloat) -> Bool {
            guard let text = page.selection(from: CGPoint(x: minX, y: y), to: CGPoint(x: maxX, y: y))?
                .string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return false
            }
            return text == target || target.contains(text) || text.contains(target)
        }

        for hint in hints where hint.height > 4 && hint.height < 28
            && hint.minX <= rect.maxX && hint.maxX >= rect.minX
            && hint.minY >= rect.minY - 2 && hint.maxY <= rect.maxY + 2 {
            if matchesTarget(atY: hint.midY) {
                let low = max(rect.minY, hint.minY - 1)
                let high = min(rect.maxY, max(hint.maxY + 1, low + 13))
                return CGRect(x: rect.minX, y: low, width: rect.width, height: high - low)
            }
        }

        let step = max(1.0, rect.height / 40)
        var hitMinY: CGFloat?
        var hitMaxY: CGFloat?
        var y = rect.minY + 0.5
        while y < rect.maxY {
            if matchesTarget(atY: y) {
                hitMinY = hitMinY.map { min($0, y) } ?? y
                hitMaxY = hitMaxY.map { max($0, y) } ?? y
            }
            y += step
        }
        guard let low = hitMinY, let high = hitMaxY else { return rect }
        let bandMin = max(rect.minY, low - 1)
        let bandMax = min(rect.maxY, high + 1)
        let band = CGRect(x: rect.minX, y: bandMin, width: rect.width, height: bandMax - bandMin)
        guard band.height > expectedHeight else { return band }

        // PDFKit can merge blank interline space into a line near tall math. Anchor on the tight edge.
        let trimTop = rect.maxY - band.maxY
        let trimBottom = band.minY - rect.minY
        let clampedHeight = min(band.height, max(13.5, hintHeight * 1.25))
        if trimBottom > trimTop + 3 {
            return CGRect(x: band.minX, y: band.maxY - clampedHeight, width: band.width, height: clampedHeight)
        }
        if trimTop > trimBottom + 3 {
            return CGRect(x: band.minX, y: band.minY, width: band.width, height: clampedHeight)
        }
        return band
    }

    private func searchableText(at index: Int, in document: PDFDocument) -> PDFSyncText.PageText? {
        if let cached = syncPageText[index] { return cached }
        guard (0..<document.pageCount).contains(index), let text = document.page(at: index)?.string else { return nil }
        let pageText = PDFSyncText.PageText(text)
        syncPageText[index] = pageText
        return pageText
    }

    private func applyWidth() {
        guard let page = document?.page(at: 0), bounds.width > 80 else { return }
        let width = page.bounds(for: displayBox).width
        guard width > 0 else { return }
        let scale = min(maxScaleFactor, max(minScaleFactor, (bounds.width - 57) / width))
        if abs(scaleFactor - scale) > 0.004 { scaleFactor = scale }
    }

    private func reportState() {
        let count = document?.pageCount ?? 0
        let page = currentPage.flatMap { document?.index(for: $0) }.map { $0 + 1 } ?? 0
        let zoom = Int((scaleFactor * 100).rounded())
        DispatchQueue.main.async { [weak self] in
            guard let model = self?.workspace else { return }
            if model.pageCount != count { model.pageCount = count }
            if model.page != page { model.page = page }
            if model.zoom != zoom { model.zoom = zoom }
        }
    }

    private func clearHighlight() {
        highlightTask?.cancel()
        for (page, marker) in highlights { page.removeAnnotation(marker) }
        highlights.removeAll()
    }

    private func stopObserving() {
        if let previewMonitor { NSEvent.removeMonitor(previewMonitor) }
        previewMonitor = nil
        zoomScrollGesture = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }
}
