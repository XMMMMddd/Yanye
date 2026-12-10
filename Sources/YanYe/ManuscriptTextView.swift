import AppKit
import SwiftUI

final class ManuscriptTextView: NSTextView {
    var assistance: EditorAssistance?
    var math: EditorMath?
    weak var aiWriting: AIWriting?
    let folding = SourceFolding()
    private(set) var textGeneration: UInt64 = 0
    var reduceMotion = false {
        didSet {
            guard reduceMotion, !oldValue else { return }
            folding.cancelFoldTransition()
            lineNumbers?.stopMarkAnimations()
            bookmarkJumpLayer?.removeAnimation(forKey: CALayer.editorOpacityAnimationKey)
            math?.inline.stopPreviewAnimations()
            resetCaretAnimation()
        }
    }
    lazy var input = SourceInputController(editor: self)
    private var caretAnimator: CaretAnimator?
    private var pendingBlinkReset = false
    private var needsInsertionUpdate = false
    private var windowKeyObservers: [NSObjectProtocol] = []
    private var bookmarkJumpOffset: Int?
    private var bookmarkJumpLayer: CALayer?
    private var snapsVerticalSelection = false

    var lineNumbers: SourceLineNumbers? { enclosingScrollView?.verticalRulerView as? SourceLineNumbers }

    func noteTextChanged() {
        textGeneration &+= 1
        clearBookmarkJumpHighlight()
        lineNumbers?.refresh()
    }

    func highlightBookmarkJump(at offset: Int, number: Int) {
        clearBookmarkJumpHighlight()
        bookmarkJumpOffset = offset
        updateBookmarkJumpLayer()
        bookmarkJumpLayer?.animateEditorOpacity(from: 0, spring: reduceMotion ? nil : .smooth)
        lineNumbers?.highlightBookmarkJump(number)
    }

    func clearBookmarkJumpHighlight() {
        guard bookmarkJumpOffset != nil else { return }
        bookmarkJumpOffset = nil
        bookmarkJumpLayer?.removeFromSuperlayer()
        bookmarkJumpLayer = nil
        lineNumbers?.highlightBookmarkJump(nil)
    }

    private func updateBookmarkJumpLayer() {
        guard let offset = bookmarkJumpOffset, let storage = textStorage,
              let layout = layoutManager, let container = textContainer, let layer else { return }
        let fragment: NSRect
        if offset == storage.length {
            guard layout.extraLineFragmentTextContainer === container else { return }
            fragment = layout.extraLineFragmentRect
        } else {
            let glyph = layout.glyphIndexForCharacter(at: offset)
            fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        guard fragment.height > 0 else { return }
        let origin = textContainerOrigin
        let frame = NSRect(x: 2, y: origin.y + fragment.minY + 1, width: max(0, bounds.width - 4),
                           height: max(0, fragment.height - 2))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let highlight = bookmarkJumpLayer ?? CALayer()
            highlight.name = "BookmarkJumpLine"
            highlight.frame = frame
            highlight.cornerRadius = 4
            highlight.backgroundColor = PaperPalette.accent.withAlphaComponent(0.13).cgColor
            if highlight.superlayer == nil { layer.insertSublayer(highlight, at: 0) }
            bookmarkJumpLayer = highlight
            CATransaction.commit()
        }
    }

    override func keyDown(with event: NSEvent) {
        if input.handleKeyDown(event) { return }
        input.interpretTyping(event) { super.keyDown(with: event) }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if input.handleTypedText(insertString, replacementRange: replacementRange) { return }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    func insertLiteralText(_ text: String, replacing range: NSRange) {
        super.insertText(text, replacementRange: range)
    }

    func synchronizeBuffer() {
        (delegate as? SourceEditor.Coordinator)?.synchronizeBuffer(in: self)
    }

    func currentPresentation() -> EditorSession.Presentation? {
        (delegate as? SourceEditor.Coordinator)?.currentPresentation(in: self)
    }

    func beginPaneLayout() {
        (delegate as? SourceEditor.Coordinator)?.beginPaneLayout(in: self)
    }

    func updatePaneLayout() {
        (delegate as? SourceEditor.Coordinator)?.updatePaneLayout(in: self)
    }

    func endPaneLayout() {
        (delegate as? SourceEditor.Coordinator)?.endPaneLayout(in: self)
    }

    override func deleteBackward(_ sender: Any?) {
        if input.deleteStructure(direction: .backward) { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if input.deleteStructure(direction: .forward) { return }
        super.deleteForward(sender)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, assistance?.isSuggesting == true { assistance?.dismiss() }
        if resigned {
            math?.hidePreview()
            input.resetTypingSequence()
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

    override func resetCursorRects() {
        super.resetCursorRects()
        for rect in folding.visibleInlineRects(in: self) + folding.visibleFoldControlRects(in: self) {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        assistance?.dismiss()
        input.resetTypingSequence()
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
            (delegate as? SourceEditor.Coordinator)?.didClickSource(at: point, in: self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let submenu = NSMenu(title: "彩色注释")
        for style in TeXCommentStyle.editableMenuCases {
            let item = NSMenuItem(title: style.menuTitle, action: #selector(applyColoredComment(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.image = commentSwatchImage(color: style.color)
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: "彩色注释", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        parent.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: "彩色注释")
        menu.insertItem(parent, at: 0)
        menu.insertItem(.separator(), at: 1)
        if let aiWriting, isEditable, math?.isTeXBuffer == true, !hasMarkedText(), selectedRanges.count == 1 {
            let action = aiWriting.preferredAction(in: self)
            if action == .rewrite {
                let aiMenu = NSMenu(title: "AI 写作")
                for choice: AIWritingAction in [.polish, .shorten, .translate, .rewrite, .derive] {
                    aiMenu.addItem(aiMenuItem(choice))
                }
                let group = NSMenuItem(title: "AI 写作", action: nil, keyEquivalent: "")
                group.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
                group.submenu = aiMenu
                menu.insertItem(group, at: 0)
            } else {
                let item = aiMenuItem(action)
                item.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
                menu.insertItem(item, at: 0)
            }
        }
        return menu
    }

    private func aiMenuItem(_ action: AIWritingAction) -> NSMenuItem {
        let item = NSMenuItem(title: action.title + (action.quickInstruction == nil ? "…" : ""),
                              action: #selector(runAIWriting(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = action.rawValue
        return item
    }

    @objc private func runAIWriting(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let action = AIWritingAction(rawValue: raw) else { return }
        aiWriting?.start(action, in: self)
    }

    @objc private func applyColoredComment(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = TeXCommentStyle(rawValue: raw),
              !hasMarkedText() else { return }
        let source = string as NSString
        let selection = selectedRange()

        if selection.length == 0 {
            let lineRange = source.lineRange(for: selection)
            var contentsEnd = lineRange.location
            source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: selection)
            let contentRange = NSRange(location: lineRange.location, length: max(0, contentsEnd - lineRange.location))
            let lineText = source.substring(with: contentRange)
            if let commentStart = findUnescapedCommentStart(in: lineText) {
                let replaceRange = NSRange(location: contentRange.location + commentStart,
                                           length: contentRange.length - commentStart)
                let existing = source.substring(with: replaceRange)
                let updated = TeXCommentStyle.retaggedComment(existing, to: style)
                let offset = (style.insertPrefix as NSString).length
                replace(replaceRange, with: updated, caretOffset: offset)
            } else {
                let prefix = selection.location > lineRange.location && !lineText.trimmingCharacters(in: .whitespaces).isEmpty
                    ? " " + style.insertPrefix
                    : style.insertPrefix
                replace(selection, with: prefix, caretOffset: (prefix as NSString).length)
            }
            return
        }

        let targetLineRange = source.lineRange(for: NSRange(location: selection.location, length: max(0, selection.length - 1)))
        let blockText = source.substring(with: targetLineRange)
        let lines = blockText.components(separatedBy: "\n")
        let updatedLines = lines.map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return line }
            let indentLen = line.prefix(while: { $0 == " " || $0 == "\t" }).count
            let indent = String(line.prefix(indentLen))
            let rest = String(line.dropFirst(indentLen))
            if rest.hasPrefix("%") {
                return indent + TeXCommentStyle.retaggedComment(rest, to: style)
            }
            return indent + style.insertPrefix + rest
        }
        replace(targetLineRange, with: updatedLines.joined(separator: "\n"), select: true)
    }

    private func findUnescapedCommentStart(in line: String) -> Int? {
        let ns = line as NSString
        var index = 0
        var escaped = false
        while index < ns.length {
            let c = ns.character(at: index)
            if escaped {
                escaped = false
            } else if c == 92 { // '\'
                escaped = true
            } else if c == 37 { // '%'
                return index
            }
            index += 1
        }
        return nil
    }

    private func commentSwatchImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 8, height: 8)).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    override func moveUp(_ sender: Any?) {
        snapDuringVerticalNavigation { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        snapDuringVerticalNavigation { super.moveDown(sender) }
    }

    override func pageUp(_ sender: Any?) {
        snapDuringVerticalNavigation { super.pageUp(sender) }
    }

    override func pageDown(_ sender: Any?) {
        snapDuringVerticalNavigation { super.pageDown(sender) }
    }

    private func snapDuringVerticalNavigation(_ move: () -> Void) {
        let previous = snapsVerticalSelection
        snapsVerticalSelection = true
        defer { snapsVerticalSelection = previous }
        move()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // Adjust AppKit's proposed range before it stores the preferred column for the next vertical move.
        if snapsVerticalSelection, !stillSelecting, ranges.count == 1,
           let target = softWrapSpaceStart(for: ranges[0].rangeValue, affinity: affinity) {
            super.setSelectedRanges([NSValue(range: NSRange(location: target, length: 0))],
                                    affinity: .downstream, stillSelecting: false)
        } else {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        }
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
        guard selectedRanges.count == 1,
              let target = softWrapSpaceStart(for: selectedRange(), affinity: selectionAffinity, at: point) else { return }
        setSelectedRange(NSRange(location: target, length: 0), affinity: .downstream, stillSelecting: false)
    }

    private func softWrapSpaceStart(for selection: NSRange, affinity: NSSelectionAffinity,
                                    at point: NSPoint? = nil) -> Int? {
        guard selection.length == 0, affinity == .upstream, !hasMarkedText(),
              let layout = layoutManager, let source = textStorage?.mutableString else { return nil }
        let end = selection.location
        guard end > 0, end < source.length, source.character(at: end - 1) == 32,
              source.rangeOfCharacter(from: .newlines, range: NSRange(location: end, length: 1)).location == NSNotFound
        else { return nil }
        let lineGlyph = layout.glyphIndexForCharacter(at: end - 1)
        let nextGlyph = layout.glyphIndexForCharacter(at: end)
        guard layout.isValidGlyphIndex(lineGlyph), layout.isValidGlyphIndex(nextGlyph) else { return nil }
        var glyphRange = NSRange()
        let lineRect = layout.lineFragmentRect(forGlyphAt: lineGlyph, effectiveRange: &glyphRange)
        let nextLine = layout.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil)
        guard nextLine.minY > lineRect.minY else { return nil }
        if let point {
            let yInContainer = point.y - textContainerOrigin.y
            guard lineRect.minY <= yInContainer, yInContainer <= lineRect.maxY else { return nil }
        }
        let lineStart = layout.characterIndexForGlyph(at: glyphRange.location)
        var target = end - 1
        while target > lineStart, source.character(at: target - 1) == 32 {
            target -= 1
        }
        return target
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
                DispatchQueue.main.async {
                    guard let self, self.window?.isKeyWindow == true, self.window?.firstResponder === self else { return }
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
        folding.cancelFoldTransition()
        needsDisplay = true
        folding.syncInlineFormulaLayers(in: self)
        math?.refreshPreview()
        caretAnimator?.updateAppearance(color: insertionPointColor)
        updateBookmarkJumpLayer()
    }

    override func layout() {
        super.layout()
        caretAnimator?.syncBounds()
        updateBookmarkJumpLayer()
        if needsInsertionUpdate, hasInsertionViewport {
            needsInsertionUpdate = false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder === self else { return }
                self.updateInsertionPointStateAndRestartTimer(true)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // The text view has laid out the visible glyphs before placing the formula layers.
        folding.syncInlineFormulaLayers(in: self)
        folding.drawIndicators(in: self, dirty: dirtyRect)
    }

    override func updateInsertionPointStateAndRestartTimer(_ flag: Bool) {
        if flag { pendingBlinkReset = true }
        // AppKit can request the insertion point while it is still ordering the window in.
        // Its blink-rect update lays out the visible glyphs, so wait for a real viewport.
        guard hasInsertionViewport else {
            needsInsertionUpdate = flag || needsInsertionUpdate
            caretAnimator?.hide()
            return
        }
        needsInsertionUpdate = false
        super.updateInsertionPointStateAndRestartTimer(flag)
        if !shouldDrawInsertionPoint || selectedRange().length > 0 || !isEditable {
            pendingBlinkReset = false
            caretAnimator?.hide()
        } else if flag {
            caretAnimator?.markActive()
        }
    }

    private var hasInsertionViewport: Bool {
        guard window?.isVisible == true, let clip = enclosingScrollView?.contentView,
              let container = textContainer, container.size.width > 0 else { return false }
        let viewport = visibleRect
        return !viewport.isEmpty && viewport.width <= clip.bounds.width && viewport.height <= clip.bounds.height
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard shouldDrawInsertionPoint, selectedRange().length == 0, isEditable else {
            caretAnimator?.hide()
            return
        }
        if reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            caretAnimator?.hide()
            super.drawInsertionPoint(in: fittedInsertionRect(rect), color: color, turnedOn: flag)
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

    func scrollRangeToCenter(_ range: NSRange) {
        guard let layout = layoutManager,
              let container = textContainer,
              let storage = textStorage,
              let scroll = enclosingScrollView else {
            scrollRangeToVisible(range)
            return
        }
        let totalLength = storage.length
        let loc = max(0, min(range.location, totalLength))
        let len = max(0, min(range.length, totalLength - loc))
        let clamped = NSRange(location: loc, length: len)

        scrollRangeToVisible(clamped)

        let targetRect: NSRect
        if totalLength == 0 {
            targetRect = .zero
        } else if loc >= totalLength {
            let extra = layout.extraLineFragmentRect
            if extra.height > 0 {
                targetRect = extra
            } else {
                let glyph = layout.glyphIndexForCharacter(at: totalLength - 1)
                targetRect = layout.isValidGlyphIndex(glyph)
                    ? layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                    : .zero
            }
        } else {
            let queryRange = len > 0 ? clamped : NSRange(location: loc, length: 1)
            let glyphRange = layout.glyphRange(forCharacterRange: queryRange, actualCharacterRange: nil)
            targetRect = glyphRange.length > 0
                ? layout.boundingRect(forGlyphRange: glyphRange, in: container)
                : .zero
        }

        let clip = scroll.contentView
        let viewportHeight = clip.bounds.height
        if viewportHeight > 0 {
            layout.ensureLayout(forBoundingRect: NSRect(
                x: 0,
                y: max(0, targetRect.midY - viewportHeight),
                width: max(1, container.size.width),
                height: viewportHeight * 2
            ), in: container)
            sizeToFit()
        }

        let targetMidY = textContainerOrigin.y + targetRect.midY
        var visible = clip.bounds
        visible.origin.y = targetMidY - visible.height / 2
        let constrained = clip.constrainBoundsRect(visible).origin
        if abs(constrained.y - clip.bounds.origin.y) > 0.5 {
            clip.scroll(to: constrained)
            scroll.reflectScrolledClipView(clip)
        }
        scroll.flashScrollers()
        lineNumbers?.needsDisplay = true
        folding.syncInlineFormulaLayers(in: self)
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
