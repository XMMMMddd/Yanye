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
    private var processingTypedKey = false
    private var caretAnimator: CaretAnimator?
    private var pendingBlinkReset = false
    private var windowKeyObservers: [NSObjectProtocol] = []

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
              let layout = layoutManager else { return }
        let source = string as NSString
        var target = selection.location
        guard target > 0, target <= source.length else { return }
        let lineGlyph = layout.glyphIndexForCharacter(at: target - 1)
        guard lineGlyph < layout.numberOfGlyphs else { return }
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
        } else {
            super.moveRight(sender)
        }
    }

    override func moveLeft(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let position = folding.enteringInlineFormula(from: selection.location, movingRight: false) {
            revealInlineFormula(at: position)
        } else {
            super.moveLeft(sender)
        }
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
        math?.refreshPreview()
        caretAnimator?.updateAppearance(color: insertionPointColor)
    }

    override func layout() {
        super.layout()
        caretAnimator?.syncBounds()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        folding.drawInlineFormulas(in: self, dirty: dirtyRect)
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

        let length = (string as NSString).length
        if let layout = layoutManager, let container = textContainer, length > 0 {
            let yInContainer = rect.midY - origin.y
            let extra = layout.extraLineFragmentRect
            let inExtraLine = extra.height > 0 && yInContainer >= extra.minY && yInContainer <= extra.maxY
            if !inExtraLine {
                let point = NSPoint(x: max(0, rect.minX - origin.x), y: yInContainer)
                let position = min(selectedRange().location, length)
                let candidate = layout.glyphIndexForCharacter(at: min(position, length - 1))
                let glyph: Int
                if candidate < layout.numberOfGlyphs {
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
                if glyph < layout.numberOfGlyphs {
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

    func makeNSView(context: Context) -> NSScrollView {
        let source = NSTextView.scrollableTextView()
        let container = NSTextContainer()
        let layout = NSLayoutManager()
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
        layout.delegate = editor.folding
        editor.setAccessibilityLabel("LaTeX 源稿")
        source.documentView = editor
        source.borderType = .noBorder
        source.drawsBackground = true
        source.backgroundColor = PaperPalette.source
        source.hasHorizontalScroller = false
        source.autohidesScrollers = true
        context.coordinator.load(editor, text: model.text, range: model.selection)
        model.editor = editor
        return source
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ManuscriptTextView else { return }
        let coordinator = context.coordinator
        coordinator.setFontSize(typography.size, for: editor)
        guard coordinator.revision != model.editorRevision else { return }
        coordinator.revision = model.editorRevision
        let changedBuffer = coordinator.active != model.active
        coordinator.active = model.active
        if changedBuffer || editor.string != model.text {
            coordinator.load(editor, text: model.text, range: model.selection)
        }
        if let range = model.revealRange {
            coordinator.isUpdating = true
            editor.folding.reveal(at: range.location, in: editor)
            editor.setSelectedRange(range)
            editor.math?.refreshPreview()
            editor.scrollRangeToVisible(range)
            editor.assistance?.dismiss()
            if let indicator = model.revealIndicator {
                editor.showFindIndicator(for: indicator)
            }
            coordinator.isUpdating = false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let model: Workspace
        var active: URL?
        var revision: Int
        var isUpdating = false
        private var fontSize: Int
        private var base: [NSAttributedString.Key: Any]
        private var pendingStyle: Task<Void, Never>?
        private static let tokens = try! NSRegularExpression(
            pattern: #"\\%|%[^\r\n]*|(?<!\$)(\$\$?)(?!\$)(?:\\[^\r\n]|[^\\$%\r\n])*?\1(?!\$)|\${1,2}|\\\([^\r\n]*?\\\)|\\\[[^\r\n]*?\\\]|\\[A-Za-z@]+\*?|\\[^ \r\n]|[{}\[\]&]"#
        )

        init(_ model: Workspace) {
            self.model = model
            active = model.active
            revision = model.editorRevision
            fontSize = SourceTypography.shared.size
            base = Self.attributes(size: fontSize)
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
        }

        func load(_ editor: ManuscriptTextView, text: String, range: NSRange) {
            pendingStyle?.cancel()
            editor.assistance?.reset()
            editor.math?.hidePreview()
            editor.math?.inline.clear()
            editor.folding.clear(in: editor)
            editor.resetCaretAnimation()
            isUpdating = true
            editor.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: base))
            editor.typingAttributes = base
            style(editor, range: NSRange(location: 0, length: (text as NSString).length))
            editor.setSelectedRange(range)
            isUpdating = false
            editor.math?.refreshPreview()
        }

        func undoManager(for view: NSTextView) -> UndoManager? { model.undoManager }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            if let editor = view as? ManuscriptTextView, !isUpdating {
                editor.assistance?.willEdit(range, replacement: replacementString)
                editor.folding.change(range, replacement: replacementString, in: editor)
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating, let editor = notification.object as? ManuscriptTextView else { return }
            if model.undoManager.isUndoing || model.undoManager.isRedoing {
                editor.assistance?.reset()
                editor.math?.breakSnippetSequence()
                normalizeTypography(in: editor)
            }
            model.edit(editor.string)
            model.select(editor.selectedRange())
            editor.assistance?.didEdit()
            editor.math?.refreshPreview()
            pendingStyle?.cancel()
            pendingStyle = Task { [weak self, weak editor] in
                try? await Task.sleep(for: .milliseconds(85))
                guard !Task.isCancelled, let self, let editor, !editor.hasMarkedText() else { return }
                self.style(editor, range: NSRange(location: 0, length: (editor.string as NSString).length))
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating, let editor = notification.object as? ManuscriptTextView else { return }
            model.select(editor.selectedRange())
            editor.typingAttributes = base
            editor.assistance?.selectionChanged()
            editor.math?.refreshPreview()
        }

        private func style(_ editor: NSTextView, range: NSRange) {
            guard let layout = editor.layoutManager else { return }
            let text = editor.string
            let source = text as NSString
            // Highlighting is draw-only. Typing, wrapping and caret geometry use the source font.
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            Self.tokens.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let range = match?.range else { return }
                let token = source.substring(with: range)
                let color = token.hasPrefix("%") ? PaperPalette.comment :
                    (token.hasPrefix("$") || token.hasPrefix("\\(") || token.hasPrefix("\\[") ? PaperPalette.math : PaperPalette.command)
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
            }
            let diagnostics = model.active?.pathExtension.lowercased() == "bib" ? [] : TeXStructure.diagnostics(in: text)
            layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
            layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: range)
            for issue in diagnostics {
                layout.addTemporaryAttributes([
                    .underlineStyle: NSUnderlineStyle.patternDot.rawValue | NSUnderlineStyle.single.rawValue,
                    .underlineColor: NSColor.systemOrange
                ], forCharacterRange: NSRange(location: issue.offset, length: issue.length))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.text == text else { return }
                self.model.updateSyntaxIssues(diagnostics)
            }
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
        view.load(model.pdfData)
    }
}

final class PaperView: PDFView {
    weak var workspace: Workspace?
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
            guard reverseClick, let page = self.page(for: point, nearest: false),
                  let document = self.document else { return event }
            let coordinate = self.convert(point, to: page)
            let bounds = page.bounds(for: .mediaBox)
            let index = document.index(for: page)
            let query = self.searchableText(at: index, in: document).flatMap {
                PDFSyncText.ReverseQuery(page: $0, clickedAt: coordinate, on: page,
                    previous: self.searchableText(at: index - 1, in: document),
                    next: self.searchableText(at: index + 1, in: document))
            }
            workspace.syncToSource(Typesetter.PDFLocation(page: index + 1,
                x: coordinate.x - bounds.minX, y: bounds.maxY - coordinate.y), text: query)
            return nil
        }
        reportState()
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
                let rects = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { !$0.isEmpty }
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
