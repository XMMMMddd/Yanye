import AppKit
import SwiftUI

struct SourceEditor: NSViewRepresentable {
    @ObservedObject var model: Workspace
    @ObservedObject private var typography = SourceTypography.shared
    @AppStorage(SourceLineNumbers.preferenceKey) private var showsLineNumbers = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> NSScrollView {
        let source = SourceScrollView()
        let container = NSTextContainer()
        let layout = SourceBracketLayoutManager()
        layout.allowsNonContiguousLayout = true
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.widthTracksTextView = true
        let editor = ManuscriptTextView(frame: source.contentView.bounds, textContainer: container)
        editor.reduceMotion = reduceMotion
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 10, height: 20)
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
        editor.alignment = typography.isJustified ? .justified : .natural
        editor.delegate = context.coordinator
        editor.assistance = EditorAssistance(editor: editor, model: model)
        editor.math = EditorMath(editor: editor, model: model)
        editor.aiWriting = model.aiWriting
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
        source.contentView.drawsBackground = false
        source.verticalScroller = SourceVerticalScroller()
        source.hasVerticalScroller = true
        source.hasHorizontalScroller = false
        source.autohidesScrollers = true
        let lineNumbers = SourceLineNumbers(scrollView: source, orientation: .verticalRuler)
        lineNumbers.wantsLayer = true
        lineNumbers.clipsToBounds = true
        lineNumbers.reservedThicknessForMarkers = 0
        source.verticalRulerView = lineNumbers
        source.hasVerticalRuler = true
        lineNumbers.updateBookmarks(model.activeLineBookmarkOffsets, file: model.active, showsLineNumbers: showsLineNumbers)
        context.coordinator.observe(editor, in: source)
        context.coordinator.load(editor, text: model.text, range: model.selection)
        model.editor = editor
        return source
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ManuscriptTextView else { return }
        editor.reduceMotion = reduceMotion
        editor.lineNumbers?.updateLineDiff(model.activeFileLineDiff, file: model.active)
        let coordinator = context.coordinator
        coordinator.setTypography(fontName: typography.fontName, size: typography.size,
                                  isJustified: typography.isJustified,
                                  foldsCitations: typography.foldsCitations,
                                  rendersProseSymbols: typography.rendersProseSymbols, for: editor)
        coordinator.synchronizeBuffer(in: editor)
        coordinator.updateBuildDiagnostic(in: editor)
        editor.lineNumbers?.updateBookmarks(model.activeLineBookmarkOffsets, file: model.active, showsLineNumbers: showsLineNumbers)
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private var diagnosticRevision: UInt64?
        private var displayedDiagnostic: TeXBuildDiagnostic?

        func updateBuildDiagnostic(in editor: ManuscriptTextView) {
            let diagnostic = model.activeBuildDiagnostic
            guard diagnostic != displayedDiagnostic || diagnosticRevision != model.textRevision else { return }
            displayedDiagnostic = diagnostic
            diagnosticRevision = model.textRevision
            if let diagnostic, let range = model.buildDiagnosticRange(diagnostic) {
                editor.lineNumbers?.updateBuildError(diagnostic, at: range.location, action: { [weak model] in model?.jumpToError() })
            } else {
                editor.lineNumbers?.updateBuildError(nil)
            }
        }
        private let model: Workspace
        private var active: URL?
        private var revision: Int
        private var loadedTextRevision: UInt64?
        private var pendingScrollRestore: EditorSession.Presentation?
        private var paneLayoutViewport: (state: EditorSession.Presentation, revision: Int, textRevision: UInt64, selection: [NSValue])?
        private var isUpdating = false
        private var pendingTextEdit = false
        private var fontSize: Int
        private var fontName: String
        private var isJustified: Bool
        private var foldsCitations: Bool
        private var rendersProseSymbols: Bool
        private var base: [NSAttributedString.Key: Any]
        private var pendingStyle: Task<Void, Never>?
        private var pendingDiagnostics: Task<Void, Never>?
        private weak var observedEditor: ManuscriptTextView?
        private weak var observedClipView: NSClipView?
        private weak var observedStorage: NSTextStorage?
        private var lastStyle: (generation: UInt64, range: NSRange)?
        private var lastDiagnostics: (generation: UInt64, issues: [TeXStructure.Diagnostic])?
        private var bracketIndex: (generation: UInt64, index: SourceBracketIndex)?
        private var pendingBracketIndex: (generation: UInt64, task: Task<Void, Never>)?
        private var clickedBracketCharacter: Int?
        private static let largeDocumentThreshold = 30_000
        private static let proseTokens = try! NSRegularExpression(
            pattern: #"\\%|%[^\r\n]*|\\[A-Za-z@]+\*?|\\[^ \r\n]|[{}\[\]&]|\${1,2}"#
        )
        private static let mathSubtokens = try! NSRegularExpression(
            pattern: #"(\\(?:[A-Za-z@]+\*?|[^ \r\n]))|(\d+(?:\.\d+)?|\.\d+)|([.,:;?，。；：？])|\p{Sm}|[{}\[\]_^&*!'/-]"#
        )
        private static let commentTokens = try! NSRegularExpression(
            pattern: #"\\\\|\\%|%[^\r\n]*"#
        )

        init(_ model: Workspace) {
            self.model = model
            active = model.active
            revision = model.editorRevision
            fontSize = SourceTypography.shared.size
            fontName = SourceTypography.shared.fontName
            isJustified = SourceTypography.shared.isJustified
            foldsCitations = SourceTypography.shared.foldsCitations
            rendersProseSymbols = SourceTypography.shared.rendersProseSymbols
            base = Self.attributes(fontName: fontName, size: fontSize, justified: isJustified)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func observe(_ editor: ManuscriptTextView, in scroll: NSScrollView) {
            if let clip = observedClipView {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
                NotificationCenter.default.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification,
                                                          object: clip.enclosingScrollView)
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
            NotificationCenter.default.addObserver(self, selector: #selector(viewportWillStartLiveScroll(_:)),
                                                   name: NSScrollView.willStartLiveScrollNotification, object: scroll)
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
            if !isUpdating {
                let range = storage.editedRange
                let previous = NSRange(location: range.location, length: range.length - storage.changeInLength)
                model.adjustLineBookmarks(replacing: previous, length: range.length, in: storage.mutableString)
                model.aiWriting.update(file: model.active, replacing: previous, length: range.length)
                observedEditor?.lineNumbers?.updateBookmarks(model.activeLineBookmarkOffsets, file: model.active, animating: false)
            }
            observedEditor?.noteTextChanged()
            clickedBracketCharacter = nil
        }

        @objc private func viewportDidScroll(_ notification: Notification) {
            observedEditor?.lineNumbers?.needsDisplay = true
            guard !isUpdating, let editor = observedEditor else { return }
            editor.folding.cancelFoldTransition()
            editor.folding.syncInlineFormulaLayers(in: editor)
            styleVisibleIfNeeded(in: editor)
        }

        @objc private func viewportWillStartLiveScroll(_ notification: Notification) {
            cancelPaneLayout()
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

        private static func attributes(fontName: String, size: Int, justified: Bool) -> [NSAttributedString.Key: Any] {
            let points = CGFloat(size)
            let font = SourceTypography.font(named: fontName, size: points)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = justified ? .justified : .natural
            let naturalLineHeight = ceil(font.ascender - font.descender + font.leading + 2)
            paragraph.minimumLineHeight = max(ceil(points * 1.5), naturalLineHeight)
            paragraph.maximumLineHeight = paragraph.minimumLineHeight
            let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
            paragraph.defaultTabInterval = max(12, ceil(spaceWidth * 4))
            return [.font: font, .foregroundColor: PaperPalette.ink, .paragraphStyle: paragraph]
        }

        func setTypography(fontName: String, size: Int, isJustified: Bool, foldsCitations: Bool,
                           rendersProseSymbols: Bool, for editor: ManuscriptTextView) {
            let typographyChanged = self.fontSize != size || self.fontName != fontName || self.isJustified != isJustified
            let foldingChanged = self.foldsCitations != foldsCitations || self.rendersProseSymbols != rendersProseSymbols
            guard (typographyChanged || foldingChanged),
                  let layout = editor.layoutManager, let container = editor.textContainer,
                  let scroll = editor.enclosingScrollView else { return }
            if foldingChanged && !typographyChanged {
                self.foldsCitations = foldsCitations
                self.rendersProseSymbols = rendersProseSymbols
                editor.math?.refreshPreview()
                layout.ensureLayout(for: container)
                editor.folding.syncInlineFormulaLayers(in: editor)
                return
            }
            let origin = scroll.contentView.bounds.origin
            let point = NSPoint(x: 0, y: max(0, origin.y - editor.textContainerOrigin.y))
            let character = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            let previousY = lineTop(for: character, in: layout)
            self.fontSize = size
            self.fontName = fontName
            self.isJustified = isJustified
            self.foldsCitations = foldsCitations
            self.rendersProseSymbols = rendersProseSymbols
            base = Self.attributes(fontName: fontName, size: size, justified: isJustified)
            normalizeTypography(in: editor)
            editor.folding.invalidateTypography(in: editor)
            layout.ensureLayout(for: container)
            if let previousY, let newY = lineTop(for: character, in: layout) {
                let requested = NSPoint(x: origin.x, y: max(0, origin.y + newY - previousY))
                scroll.contentView.scroll(to: requested)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            editor.assistance?.dismiss()
            styleVisibleIfNeeded(in: editor)
            editor.math?.refreshPreview()
            layout.ensureLayout(for: container)
            editor.folding.syncInlineFormulaLayers(in: editor)
            if editor.window?.firstResponder === editor {
                editor.updateInsertionPointStateAndRestartTimer(true)
            }
        }

        private func lineTop(for character: Int, in layout: NSLayoutManager) -> CGFloat? {
            guard let length = layout.textStorage?.length, character < length else { return nil }
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil).minY
        }

        private func normalizeTypography(in editor: ManuscriptTextView) {
            guard let storage = editor.textStorage else { return }
            isUpdating = true
            editor.alignment = isJustified ? .justified : .natural
            if storage.length > 0 {
                storage.addAttributes(base, range: NSRange(location: 0, length: storage.length))
            }
            editor.typingAttributes = base
            isUpdating = false
            editor.needsDisplay = true
            editor.lineNumbers?.refresh()
        }

        func synchronizeBuffer(in editor: ManuscriptTextView) {
            guard revision != model.editorRevision else { return }
            cancelPaneLayout()
            editor.clearBookmarkJumpHighlight()
            revision = model.editorRevision
            let changedBuffer = active != model.active
            if changedBuffer { model.aiWriting.dismissPreview() }
            active = model.active
            let reloading = changedBuffer || loadedTextRevision != model.textRevision
            if reloading {
                load(editor, text: model.text, range: model.selection)
            }
            if let range = model.revealRange, !reloading || model.revealCentered {
                isUpdating = true
                pendingScrollRestore = nil
                editor.input.resetTypingSequence()
                editor.folding.reveal(at: range.location, in: editor)
                editor.setSelectedRange(range)
                editor.lineNumbers?.needsDisplay = true
                editor.math?.refreshPreview()
                if model.revealCentered {
                    editor.scrollRangeToCenter(range)
                } else {
                    editor.scrollRangeToVisible(range)
                }
                editor.assistance?.dismiss()
                if let indicator = model.revealIndicator {
                    editor.showFindIndicator(for: indicator)
                }
                isUpdating = false
                styleVisibleIfNeeded(in: editor)
                updateBracketMatch(in: editor)
            }
        }

        func currentPresentation(in editor: ManuscriptTextView) -> EditorSession.Presentation? {
            guard loadedTextRevision == model.textRevision else { return nil }
            if let pendingScrollRestore { return pendingScrollRestore }
            var state = EditorSession.Presentation(foldedRanges: editor.folding.manuallyFoldedRanges)
            guard let clip = editor.enclosingScrollView?.contentView, let layout = editor.layoutManager,
                  let container = editor.textContainer else { return state }
            let y = clip.bounds.minY
            state.scrollY = Double(y)
            if y >= editor.textContainerOrigin.y {
                let point = NSPoint(x: 0, y: y - editor.textContainerOrigin.y)
                let character = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
                if let top = lineTop(for: character, in: layout) {
                    state.topCharacter = character
                    state.topInset = Double(point.y - top)
                }
            }
            return state
        }

        func beginPaneLayout(in editor: ManuscriptTextView) {
            guard let state = currentPresentation(in: editor), state.scrollY != nil else { return }
            paneLayoutViewport = (state, model.editorRevision, model.textRevision, editor.selectedRanges)
        }

        func endPaneLayout(in editor: ManuscriptTextView) {
            updatePaneLayout(in: editor)
            paneLayoutViewport = nil
        }

        func cancelPaneLayout() {
            paneLayoutViewport = nil
            (observedClipView?.enclosingScrollView as? SourceScrollView)?.restoreNativeKnob()
        }

        func updatePaneLayout(in editor: ManuscriptTextView) {
            guard let saved = paneLayoutViewport else { return }
            guard model.editorRevision == saved.revision, model.textRevision == saved.textRevision,
                  editor.selectedRanges == saved.selection else {
                cancelPaneLayout()
                return
            }
            _ = restoreViewport(saved.state, in: editor)
        }

        @discardableResult
        private func restoreViewport(_ state: EditorSession.Presentation?, in editor: ManuscriptTextView) -> Bool {
            if let state, let y = state.scrollY, y.isFinite, let scroll = editor.enclosingScrollView,
               let layout = editor.layoutManager, let container = editor.textContainer {
                let clip = scroll.contentView
                let size = clip.bounds.size
                let origin = editor.textContainerOrigin.y
                var targetY = CGFloat(y)
                if let character = state.topCharacter, let inset = state.topInset, inset.isFinite,
                   character >= 0, character < (layout.textStorage?.length ?? 0) {
                    layout.ensureLayout(forCharacterRange: NSRange(location: character, length: 1))
                    if let top = lineTop(for: character, in: layout) { targetY = origin + top + CGFloat(inset) }
                }
                let target = NSRect(x: 0, y: max(0, targetY - origin), width: size.width, height: size.height)
                layout.ensureLayout(forBoundingRect: target, in: container)
                editor.sizeToFit()
                var viewport = clip.bounds
                viewport.origin.y = max(0, targetY)
                clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
                scroll.reflectScrolledClipView(clip)
                return true
            }
            return false
        }

        private func restoreViewport(in editor: ManuscriptTextView, range: NSRange) {
            if !restoreViewport(pendingScrollRestore, in: editor) { editor.scrollRangeToVisible(range) }
        }

        fileprivate func load(_ editor: ManuscriptTextView, text: String, range: NSRange) {
            pendingStyle?.cancel()
            pendingDiagnostics?.cancel()
            pendingBracketIndex?.task.cancel()
            pendingBracketIndex = nil
            lastStyle = nil
            lastDiagnostics = nil
            bracketIndex = nil
            clickedBracketCharacter = nil
            editor.assistance?.reset()
            editor.input.resetTypingSequence()
            let prepared = model.reloadedMath.flatMap { $0.revision == model.textRevision ? $0.map : nil }
            isUpdating = true
            editor.math?.beginReload(preservingBlockViews: prepared != nil)
            editor.folding.clear(in: editor)
            editor.resetCaretAnimation()
            (editor.layoutManager as? SourceBracketLayoutManager)?.highlightedBrackets = []
            editor.alignment = isJustified ? .justified : .natural
            editor.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: base))
            editor.noteTextChanged()
            let presentation = model.activeEditorPresentation
            editor.folding.restoreManualFolds(presentation.foldedRanges, in: editor)
            if let prepared { editor.math?.installReloadedMap(prepared, in: editor) }
            loadedTextRevision = model.textRevision
            pendingScrollRestore = presentation.scrollY == nil ? nil : presentation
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
            updateBracketMatch(in: editor)
            editor.math?.finishReload()
            if editor.window?.isVisible == true, editor.visibleRect.height > 0 {
                restoreViewport(in: editor, range: range)
                pendingScrollRestore = nil
            } else if presentation.scrollY != nil || range.location > 0 {
                let revision = model.editorRevision
                let textRevision = model.textRevision
                DispatchQueue.main.async { [weak self, weak editor] in
                    guard let self, let editor, self.model.editorRevision == revision,
                          self.model.textRevision == textRevision else { return }
                    guard self.model.selection == range else {
                        self.pendingScrollRestore = nil
                        return
                    }
                    editor.window?.contentView?.layoutSubtreeIfNeeded()
                    editor.math?.refreshPreview()
                    self.restoreViewport(in: editor, range: range)
                    self.pendingScrollRestore = nil
                }
            }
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
            cancelPaneLayout()
            updateBracketMatch(in: editor)
            if model.undoManager.isUndoing || model.undoManager.isRedoing {
                editor.assistance?.reset()
                editor.input.resetTypingSequence()
                normalizeTypography(in: editor)
            }
            let text = editor.string
            model.edit(text, knownChanged: true)
            loadedTextRevision = model.textRevision
            model.select(editor.selectedRange())
            editor.assistance?.didEdit()
            editor.folding.refreshEnvironmentIndicatorsIfNeeded(in: editor)
            editor.math?.scheduleRefreshPreview()
            editor.math?.inline.syncEditingPlacement()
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
            clickedBracketCharacter = nil
            updateBracketMatch(in: editor)
            editor.clearBookmarkJumpHighlight()
            model.select(editor.selectedRange())
            editor.typingAttributes = base
            editor.assistance?.selectionChanged()
            if pendingTextEdit && (editor.textStorage?.length ?? 0) > 40_000 {
                editor.math?.scheduleRefreshPreview()
            } else {
                editor.math?.refreshPreview()
            }
        }

        func didClickSource(at point: NSPoint, in editor: ManuscriptTextView) {
            clickedBracketCharacter = nil
            if editor.selectedRange().length == 0, let layout = editor.layoutManager,
               let container = editor.textContainer, editor.textStorage?.length ?? 0 > 0 {
                let origin = editor.textContainerOrigin
                let location = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
                let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: NSRect(origin: location, size: NSSize(width: 1, height: 1)),
                                               in: container)
                if glyphs.length > 0 {
                    let glyph = layout.glyphIndex(for: location, in: container)
                    if NSLocationInRange(glyph, glyphs),
                       layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(location) {
                        clickedBracketCharacter = layout.characterIndexForGlyph(at: glyph)
                    }
                }
            }
            updateBracketMatch(in: editor)
        }

        private func updateBracketMatch(in editor: ManuscriptTextView) {
            guard let layout = editor.layoutManager as? SourceBracketLayoutManager else { return }
            if let bracketIndex, bracketIndex.generation == editor.textGeneration,
               !editor.hasMarkedText(), editor.selectedRanges.count == 1 {
                layout.highlightedBrackets = bracketIndex.index.pair(at: editor.selectedRange(), clickedCharacter: clickedBracketCharacter)
            } else {
                layout.highlightedBrackets = []
            }
        }

        private func brackets(for context: TeXMathMap, in editor: ManuscriptTextView) -> SourceBracketIndex? {
            let generation = editor.textGeneration
            if let bracketIndex, bracketIndex.generation == generation { return bracketIndex.index }
            if context.code.length <= Self.largeDocumentThreshold {
                let index = SourceBracketIndex(context)
                bracketIndex = (generation, index)
                return index
            }
            guard pendingBracketIndex?.generation != generation else { return nil }
            pendingBracketIndex?.task.cancel()
            pendingBracketIndex = (generation, Task { [weak self, weak editor] in
                let index = await Task.detached(priority: .utility) { SourceBracketIndex(context) }.value
                guard !Task.isCancelled, let self, let editor else { return }
                self.pendingBracketIndex = nil
                guard editor.textGeneration == generation else { return }
                self.bracketIndex = (generation, index)
                self.refreshVisibleStyle(in: editor)
            })
            return nil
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
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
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
                                guard let match else { return }
                                let color: NSColor
                                if match.range(at: 1).location != NSNotFound {
                                    color = PaperPalette.mathCommand
                                } else if match.range(at: 2).location != NSNotFound {
                                    color = PaperPalette.mathNumber
                                } else if match.range(at: 3).location != NSNotFound {
                                    color = PaperPalette.ink
                                } else {
                                    color = PaperPalette.command
                                }
                                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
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
                    if let index = brackets(for: mathMap, in: editor) {
                        let colors = PaperPalette.bracketColors
                        for bracket in index.visible(in: range) {
                            let visible = NSIntersectionRange(bracket.range, range)
                            layout.addTemporaryAttribute(.foregroundColor, value: colors[bracket.depth % colors.count],
                                                         forCharacterRange: visible)
                        }
                    }
                    updateBracketMatch(in: editor)
                }
            }
            Self.commentTokens.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let commentRange = match?.range, commentRange.length > 0,
                      source.character(at: commentRange.location) == 37 else { return }
                let commentText = source.substring(with: commentRange)
                let classified = TeXCommentStyle.classify(commentText)
                layout.addTemporaryAttribute(.foregroundColor, value: classified.style.color, forCharacterRange: commentRange)
                if classified.tagLength > 0,
                   let badgeColor = classified.style.badgeBackgroundColor {
                    let tagRange = NSRange(location: commentRange.location, length: min(classified.tagLength, commentRange.length))
                    layout.addTemporaryAttribute(.backgroundColor, value: badgeColor, forCharacterRange: tagRange)
                }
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
