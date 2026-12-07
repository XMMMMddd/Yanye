import AppKit

@MainActor
final class SourceFolding: NSObject, @preconcurrency NSLayoutManagerDelegate {
    struct FormulaLayout: Equatable {
        var range: NSRange
        var anchor: Int
        let height: CGFloat
        let showsSource: Bool
    }

    struct InlineLayout: Equatable {
        var range: NSRange
        var body: NSRange
        let image: CGImage
        let size: NSSize
        let baseline: CGFloat

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.range == rhs.range && lhs.body == rhs.body && lhs.image === rhs.image
                && lhs.size == rhs.size && lhs.baseline == rhs.baseline
        }
    }

    private var hidden: [NSRange] = []
    private(set) var foldRevision = 0
    private(set) var formulas: [FormulaLayout] = []
    private var hiddenFormulaRanges: [NSRange] = []
    private(set) var inlineFormulas: [InlineLayout] = []
    private let inlineLayers = InlineFormulaLayers()

    private func changedSpans<T: Equatable>(from previous: [T], to next: [T], range: (T) -> NSRange) -> [NSRange] {
        guard previous != next else { return [] }
        var changed: [NSRange] = []
        var i = 0
        var j = 0
        while i < previous.count && j < next.count {
            if previous[i] == next[j] {
                i += 1
                j += 1
                continue
            }
            let lhs = range(previous[i])
            let rhs = range(next[j])
            if lhs.location < rhs.location {
                changed.append(lhs)
                i += 1
            } else if rhs.location < lhs.location {
                changed.append(rhs)
                j += 1
            } else {
                changed.append(NSUnionRange(lhs, rhs))
                i += 1
                j += 1
            }
        }
        while i < previous.count {
            changed.append(range(previous[i]))
            i += 1
        }
        while j < next.count {
            changed.append(range(next[j]))
            j += 1
        }
        guard let first = changed.first else { return [] }
        var merged: [NSRange] = [first]
        for span in changed.dropFirst() {
            let last = merged[merged.count - 1]
            if span.location <= NSMaxRange(last) + 4096 {
                merged[merged.count - 1] = NSUnionRange(last, span)
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    private func refreshHiddenFormulaRanges() {
        hiddenFormulaRanges = formulas.compactMap { formula in
            guard !formula.showsSource else { return nil }
            let length = formula.anchor - formula.range.location
            return length > 0 ? NSRange(location: formula.range.location, length: length) : nil
        }
    }

    func setInlineFormulas(_ value: [InlineLayout], in editor: NSTextView) {
        let spans = changedSpans(from: inlineFormulas, to: value, range: \.range)
        guard !spans.isEmpty else { return }
        inlineFormulas = value
        for span in spans {
            invalidate(in: editor, range: span)
        }
    }

    func setFormulas(_ value: [FormulaLayout], in editor: NSTextView) {
        let spans = changedSpans(from: formulas, to: value, range: \.range)
        guard !spans.isEmpty else { return }
        formulas = value
        refreshHiddenFormulaRanges()
        for span in spans {
            invalidate(in: editor, range: span)
        }
    }

    func isFolded(at offset: Int) -> Bool {
        hidden.contains { NSLocationInRange(offset, $0) }
    }

    func lineNumberLocation(in characters: NSRange) -> Int? {
        var start = characters.location
        // TextKit can put leading hidden glyphs in the same fragment as the first visible line.
        while let fold = hidden.first(where: { NSLocationInRange(start, $0) }) {
            start = NSMaxRange(fold)
        }
        guard NSLocationInRange(start, characters) else { return nil }
        if let formula = formulas.first(where: { !$0.showsSource && $0.range.location <= start && start <= $0.anchor }) {
            return NSLocationInRange(formula.anchor, characters) ? formula.range.location : nil
        }
        return start
    }

    func change(_ range: NSRange, replacement: String?, in editor: NSTextView) {
        guard let replacement else { return }
        let delta = (replacement as NSString).length - range.length
        if delta != 0 {
            formulas = formulas.map { formula in
                var shifted = formula
                if NSMaxRange(range) <= formula.range.location {
                    shifted.range.location += delta
                    shifted.anchor += delta
                } else if formula.showsSource, NSMaxRange(range) <= formula.anchor {
                    shifted.range.length += delta
                    shifted.anchor += delta
                }
                return shifted
            }
            refreshHiddenFormulaRanges()
        }
        var revealed: NSRange?
        inlineFormulas = inlineFormulas.compactMap { formula in
            if range.location >= NSMaxRange(formula.range) { return formula }
            guard NSMaxRange(range) <= formula.range.location else {
                revealed = revealed.map { NSUnionRange($0, formula.range) } ?? formula.range
                return nil
            }
            var shifted = formula
            shifted.range.location += delta
            shifted.body.location += delta
            return shifted
        }
        if let revealed { invalidate(in: editor, range: revealed) }
        if !inlineFormulas.isEmpty {
            inlineLayers.markDirty()
        }
        guard !hidden.isEmpty else { return }
        hidden = hidden.compactMap { fold in
            if NSMaxRange(range) < fold.location {
                return NSRange(location: fold.location + delta, length: fold.length)
            }
            return range.location > NSMaxRange(fold) ? fold : nil
        }
        foldRevision &+= 1
        invalidate(in: editor)
    }

    func clear(in editor: NSTextView) {
        inlineLayers.clear()
        guard !hidden.isEmpty || !formulas.isEmpty || !inlineFormulas.isEmpty else { return }
        if !hidden.isEmpty { foldRevision &+= 1 }
        hidden = []
        formulas = []
        hiddenFormulaRanges = []
        inlineFormulas = []
        invalidate(in: editor)
    }

    func fold(in editor: NSTextView, outline: [ManuscriptHeading]) {
        let source = editor.string as NSString
        let selection = editor.selectedRange()
        guard let index = outline.lastIndex(where: { $0.offset <= selection.location }) else { return }
        let heading = outline[index]
        guard heading.level != .abstract else { return }
        let header = source.lineRange(for: NSRange(location: heading.offset, length: 0))
        let next = outline.dropFirst(index + 1).first { $0.level.rawValue <= heading.level.rawValue }?.offset
        let finish = source.range(of: "\\end{document}", options: .backwards).location
        let end = next.map { source.lineRange(for: NSRange(location: $0, length: 0)).location }
            ?? (finish == NSNotFound ? source.length : finish)
        let begin = NSMaxRange(header)
        guard end > begin, !hidden.contains(where: { $0.location == begin }) else { return }
        hidden.append(NSRange(location: begin, length: end - begin))
        foldRevision &+= 1
        editor.setSelectedRange(NSRange(location: heading.offset, length: 0))
        invalidate(in: editor)
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    func unfold(in editor: NSTextView, outline: [ManuscriptHeading]) {
        let source = editor.string as NSString
        let caret = editor.selectedRange().location
        let heading = outline.last { $0.offset <= caret }
        let location = heading.map { NSMaxRange(source.lineRange(for: NSRange(location: $0.offset, length: 0))) }
        let count = hidden.count
        hidden.removeAll { $0.location == location || NSLocationInRange(caret, $0) }
        if hidden.count != count {
            foldRevision &+= 1
            invalidate(in: editor)
        }
    }

    func reveal(at location: Int, in editor: NSTextView) {
        let count = hidden.count
        hidden.removeAll { NSLocationInRange(location, $0) }
        if hidden.count != count {
            foldRevision &+= 1
            invalidate(in: editor)
        }
    }

    func drawIndicators(in editor: NSTextView, dirty: NSRect) {
        for range in hidden {
            guard let rect = indicator(for: range, in: editor), rect.intersects(dirty),
                  let icon = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "已折叠") else { continue }
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.6, respectFlipped: true, hints: nil)
        }
    }

    func clickIndicator(at point: NSPoint, in editor: NSTextView) -> Bool {
        guard point.x < editor.textContainerInset.width,
              let index = hidden.firstIndex(where: { indicator(for: $0, in: editor)?.contains(point) == true }) else { return false }
        hidden.remove(at: index)
        foldRevision &+= 1
        invalidate(in: editor)
        return true
    }

    private func indicator(for range: NSRange, in editor: NSTextView) -> NSRect? {
        guard let manager = editor.layoutManager, range.location > 0 else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: range.location - 1)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        return NSRect(x: editor.textContainerInset.width - 18, y: line.midY + editor.textContainerOrigin.y - 6,
                      width: 13, height: 13)
    }

    private func invalidate(in editor: NSTextView, range: NSRange? = nil) {
        let document = NSRange(location: 0, length: editor.textStorage?.length ?? 0)
        let range = range.map { NSIntersectionRange($0, document) } ?? document
        guard range.length > 0 else { return }
        inlineLayers.markDirty()
        editor.layoutManager?.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        // Folding changes line fragments as well as glyphs. Refresh hit testing and insertion points together.
        editor.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        editor.needsDisplay = true
        (editor as? ManuscriptTextView)?.lineNumbers?.needsDisplay = true
    }

    private func inlineIndex(atOrAfter offset: Int) -> Int {
        var lower = 0
        var upper = inlineFormulas.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(inlineFormulas[middle].range) <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private func inlineFormula(at offset: Int) -> InlineLayout? {
        let index = inlineIndex(atOrAfter: offset)
        guard index < inlineFormulas.count,
              NSLocationInRange(offset, inlineFormulas[index].range) else { return nil }
        return inlineFormulas[index]
    }

    func enteringInlineFormula(from offset: Int, movingRight: Bool) -> Int? {
        if movingRight, let formula = inlineFormula(at: offset), offset == formula.range.location {
            return formula.body.location
        }
        if !movingRight, offset > 0, let formula = inlineFormula(at: offset - 1), offset == NSMaxRange(formula.range) {
            return NSMaxRange(formula.body)
        }
        return nil
    }

    private func inlineFormulas(in glyphs: NSRange, manager: NSLayoutManager) -> ArraySlice<InlineLayout> {
        guard glyphs.length > 0, !inlineFormulas.isEmpty else { return [] }
        let start = manager.characterIndexForGlyph(at: glyphs.location)
        let last = manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
        let index = inlineIndex(atOrAfter: start)
        return inlineFormulas[index...].prefix(while: { $0.range.location <= last })
    }

    private func inlineRect(_ formula: InlineLayout, in editor: NSTextView, manager: NSLayoutManager) -> NSRect {
        let glyph = manager.glyphIndexForCharacter(at: formula.range.location)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = editor.textContainerOrigin
        let location = manager.location(forGlyphAt: glyph)
        return NSRect(x: origin.x + line.minX + location.x,
                      y: origin.y + line.minY + location.y - formula.baseline,
                      width: formula.size.width, height: formula.size.height)
    }

    func syncInlineFormulaLayers(in editor: NSTextView, force: Bool = false) {
        guard let manager = editor.layoutManager else { return }
        inlineLayers.sync(
            in: editor,
            formulas: inlineFormulas,
            inlineRect: { inlineRect($0, in: editor, manager: manager) },
            formulasInGlyphs: { inlineFormulas(in: $0, manager: $1) },
            force: force
        )
    }

    func inlineEditingPosition(at point: NSPoint, in editor: NSTextView) -> Int? {
        guard !inlineFormulas.isEmpty, let manager = editor.layoutManager, let container = editor.textContainer else { return nil }
        let rect = NSRect(x: 0, y: point.y - editor.textContainerOrigin.y, width: container.size.width, height: 1)
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: container)
        guard let formula = inlineFormulas(in: glyphs, manager: manager).first(where: {
            inlineRect($0, in: editor, manager: manager).insetBy(dx: 0, dy: -2).contains(point)
        }) else { return nil }
        return formula.body.location
    }

    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard range.length > 0, !hidden.isEmpty || !hiddenFormulaRanges.isEmpty || !inlineFormulas.isEmpty else { return 0 }
        let chunkStart = characterIndexes[0]
        let chunkEnd = characterIndexes[range.length - 1]
        let activeHidden = hidden.filter { $0.location <= chunkEnd && NSMaxRange($0) > chunkStart }
        let activeFormulas = hiddenFormulaRanges.filter { $0.location <= chunkEnd && NSMaxRange($0) > chunkStart }
        let inlineStart = inlineIndex(atOrAfter: chunkStart)
        let hasInline = inlineStart < inlineFormulas.count && inlineFormulas[inlineStart].range.location <= chunkEnd
        guard !activeHidden.isEmpty || !activeFormulas.isEmpty || hasInline else { return 0 }

        var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var modified = false
        for index in changed.indices {
            let offset = characterIndexes[index]
            if activeHidden.contains(where: { NSLocationInRange(offset, $0) })
                || activeFormulas.contains(where: { NSLocationInRange(offset, $0) }) {
                changed[index] = .null
            } else if hasInline, let formula = inlineFormula(at: offset) {
                changed[index] = offset == formula.range.location ? .controlCharacter : .null
            } else {
                continue
            }
            modified = true
        }
        guard modified else { return 0 }
        changed.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                manager.setGlyphs(glyphs, properties: base, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
            }
        }
        return range.length
    }

    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        guard let formula = inlineFormula(at: index) else { return action }
        return formula.range.location == index ? .whitespace : .zeroAdvancement
    }

    func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for container: NSTextContainer,
                       proposedLineFragment: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        let width = inlineFormula(at: characterIndex)?.size.width ?? 0
        return NSRect(x: 0, y: 0, width: width, height: 0)
    }

    func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect line: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard glyphs.length > 0, !formulas.isEmpty || !inlineFormulas.isEmpty else { return false }
        let start = manager.characterIndexForGlyph(at: glyphs.location)
        let last = manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
        if let formula = formulas.first(where: { start <= $0.anchor && $0.anchor <= last }) {
            let height = formula.height + (formula.showsSource ? line.pointee.height : 0)
            line.pointee.size.height = height
            used.pointee.size.height = height
            return true
        }
        let inline = inlineFormulas(in: glyphs, manager: manager).filter { $0.range.location >= start }
        guard let ascent = inline.map(\.baseline).max(),
              let descent = inline.map({ $0.size.height - $0.baseline }).max() else { return false }
        let top = ceil(max(0, ascent - baselineOffset.pointee))
        let bottom = ceil(max(0, descent - (line.pointee.height - baselineOffset.pointee)))
        guard top + bottom > 0 else { return false }
        line.pointee.size.height += top + bottom
        used.pointee.size.height += top + bottom
        baselineOffset.pointee += top
        return true
    }
}

@MainActor
extension ManuscriptTextView {
    func performWriting(_ command: WritingCommand, model: Workspace) {
        guard !hasMarkedText() else { return }
        if command != .suggest && command != .syntaxHelp { assistance?.dismiss() }
        let source = string as NSString
        let selection = selectedRange()
        let line = source.lineRange(for: selection.length > 0
            ? NSRange(location: selection.location, length: max(0, selection.length - 1)) : selection)
        if let wrapper = command.wrapper {
            wrapSelection(wrapper)
            return
        }
        switch command {
        case .suggest: assistance?.showSuggestions(manual: true)
        case .syntaxHelp: assistance?.showHelp()
        case .comment: toggleComment(source, range: line, selection: selection)
        case .lowercase:
            let words = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}_]+"#)
            let word = words.matches(in: string, range: line).first {
                $0.range.location <= selection.location && NSMaxRange($0.range) >= selection.location
            }
            let target = selection.length > 0 ? selection : word?.range
            guard let target else { return }
            replace(target, with: source.substring(with: target).lowercased(with: .current), select: selection.length > 0,
                    caretOffset: selection.length == 0 ? selection.location - target.location : nil)
        case .format: model.formatSource()
        case .pipe: insertText(" %>% ", replacementRange: selection)
        case .newTableRow:
            guard assistance?.isInSnippet != true else { return }
            insertText("\\\\\n    & ", replacementRange: selection)
        case .nextLine:
            let end = source.substring(with: line).trimmingCharacters(in: .newlines)
            replace(NSRange(location: line.location + (end as NSString).length, length: 0), with: "\n")
        case .previousLine:
            replace(NSRange(location: line.location, length: 0), with: "\n", caretOffset: 0)
        case .selectLine: setSelectedRange(line)
        case .fold:
            folding.fold(in: self, outline: model.manuscript.headings)
            math?.refreshPreview()
        case .unfold:
            folding.unfold(in: self, outline: model.manuscript.headings)
            math?.refreshPreview()
        case .promoteSection, .demoteSection:
            changeLevel(source, range: line, direction: command == .promoteSection ? -1 : 1)
        case .item: insertText("\\item ", replacementRange: selection)
        case .surround:
            let alert = NSAlert()
            alert.messageText = "包裹选中内容"
            alert.informativeText = "输入命令名，例如 emph 或 textbf。"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
            field.placeholderString = "emph"
            alert.accessoryView = field
            alert.addButton(withTitle: "插入")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let value = field.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "\\ "))
            if value.range(of: #"^[A-Za-z@]+\*?$"#, options: .regularExpression) != nil { wrapSelection(value) }
        default: break
        }
    }

    func replace(_ range: NSRange, with value: String, select: Bool = false, caretOffset: Int? = nil) {
        breakUndoCoalescing()
        insertText(value, replacementRange: range)
        let count = (value as NSString).length
        if select { setSelectedRange(NSRange(location: range.location, length: count)) }
        if let caretOffset { setSelectedRange(NSRange(location: range.location + min(count, caretOffset), length: 0)) }
        breakUndoCoalescing()
        scrollRangeToVisible(selectedRange())
    }

    private func wrapSelection(_ name: String) {
        let selection = selectedRange()
        let prefix = "\\\(name){"
        let selected = (string as NSString).substring(with: selection)
        let offset = (prefix as NSString).length
        replace(selection, with: prefix + selected + "}", caretOffset: offset)
        if selection.length > 0 {
            setSelectedRange(NSRange(location: selection.location + offset, length: selection.length))
        }
    }

    private func toggleComment(_ source: NSString, range: NSRange, selection: NSRange) {
        let text = source.substring(with: range)
        let lineStart = try! NSRegularExpression(pattern: #"(?m)^[ \t]*(?=[^\r\n])"#)
        let input = text as NSString
        let prefixes = lineStart.matches(in: text, range: NSRange(location: 0, length: input.length))
        guard !prefixes.isEmpty else {
            replace(selection, with: "% ")
            return
        }
        let uncomment = prefixes.allSatisfy { input.character(at: NSMaxRange($0.range)) == 37 }
        let changed = NSMutableString(string: text)
        var deltaBeforeCaret = 0
        for prefix in prefixes.reversed() {
            let offset = NSMaxRange(prefix.range)
            if uncomment {
                let length = offset + 1 < input.length && input.character(at: offset + 1) == 32 ? 2 : 1
                changed.deleteCharacters(in: NSRange(location: offset, length: length))
                if offset < selection.location - range.location { deltaBeforeCaret -= length }
            } else {
                changed.insert("% ", at: offset)
                if offset <= selection.location - range.location { deltaBeforeCaret += 2 }
            }
        }
        let caret = max(0, selection.location - range.location + deltaBeforeCaret)
        replace(range, with: changed as String, select: selection.length > 0, caretOffset: selection.length == 0 ? caret : nil)
    }

    private func changeLevel(_ source: NSString, range: NSRange, direction: Int) {
        let text = source.substring(with: range)
        let levels = ["part", "chapter", "section", "subsection", "subsubsection", "paragraph", "subparagraph"]
        let expression = try! NSRegularExpression(pattern: #"\\(part|chapter|section|subsection|subsubsection|paragraph|subparagraph)(?=[*\s\[{])"#)
        let changed = NSMutableString(string: text)
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: changed.length))
        for match in matches.reversed() {
            guard let level = levels.firstIndex(of: changed.substring(with: match.range(at: 1))),
                  levels.indices.contains(level + direction) else { continue }
            changed.replaceCharacters(in: match.range(at: 1), with: levels[level + direction])
        }
        if text != changed as String { replace(range, with: changed as String, select: selectedRange().length > 0) }
    }
}
