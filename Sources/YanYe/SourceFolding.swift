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
        enum Appearance: Equatable {
            case mask(CGImage)
            case badge(light: CGImage, dark: CGImage)

            static func == (lhs: Self, rhs: Self) -> Bool {
                switch (lhs, rhs) {
                case (.mask(let a), .mask(let b)): a === b
                case (.badge(let l1, let d1), .badge(let l2, let d2)): l1 === l2 && d1 === d2
                default: false
                }
            }
        }

        enum Kind: Equatable {
            case formula
            case citation
            case reference
            case symbol
        }

        var range: NSRange
        var body: NSRange
        let appearance: Appearance
        let kind: Kind
        let size: NSSize
        let baseline: CGFloat

        var image: CGImage {
            switch appearance {
            case .mask(let mask): mask
            case .badge(let light, _): light
            }
        }

        init(kind: Kind = .formula, range: NSRange, body: NSRange, image: CGImage, size: NSSize, baseline: CGFloat) {
            self.range = range
            self.body = body
            self.appearance = .mask(image)
            self.kind = kind
            self.size = size
            self.baseline = baseline
        }

        init(kind: Kind = .citation, range: NSRange, body: NSRange, lightImage: CGImage, darkImage: CGImage, size: NSSize, baseline: CGFloat) {
            self.range = range
            self.body = body
            self.appearance = .badge(light: lightImage, dark: darkImage)
            self.kind = kind
            self.size = size
            self.baseline = baseline
        }
    }

    private var hidden: [NSRange] = []
    var manuallyFoldedRanges: [NSRange] { hidden }
    private(set) var foldRevision = 0
    private(set) var formulas: [FormulaLayout] = []
    private var hiddenFormulaRanges: [NSRange] = []
    private(set) var inlineFormulas: [InlineLayout] = []
    private(set) var inlineBadges: [InlineLayout] = []
    private(set) var inlineSymbols: [InlineLayout] = []
    private var inlineItems: [InlineLayout] = []
    private var cachedEnvironments: (generation: UInt64, blocks: [TeXEnvironmentBlock])?

    var inlineCitations: [InlineLayout] {
        inlineBadges.filter { $0.kind == .citation }
    }

    var inlineReferences: [InlineLayout] {
        inlineBadges.filter { $0.kind == .reference }
    }
    private let inlineLayers = InlineFormulaLayers()
    private let environmentLayers = EnvironmentFoldLayers()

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

    private func rebuildInlineItems() {
        var combined: [InlineLayout] = []
        combined.reserveCapacity(inlineFormulas.count + inlineBadges.count + inlineSymbols.count)
        combined.append(contentsOf: inlineFormulas)
        combined.append(contentsOf: inlineBadges)
        combined.append(contentsOf: inlineSymbols)
        guard combined.count > 1 else {
            inlineItems = combined
            return
        }
        func priority(_ kind: InlineLayout.Kind) -> Int {
            switch kind {
            case .formula: 0
            case .citation, .reference: 1
            case .symbol: 2
            }
        }
        combined.sort {
            if $0.range.location != $1.range.location { return $0.range.location < $1.range.location }
            return priority($0.kind) < priority($1.kind)
        }
        var merged: [InlineLayout] = []
        merged.reserveCapacity(combined.count)
        var lastEnd = 0
        for item in combined where item.range.location >= lastEnd {
            merged.append(item)
            lastEnd = NSMaxRange(item.range)
        }
        inlineItems = merged
    }

    func setInlineFormulas(_ value: [InlineLayout], in editor: NSTextView) {
        let spans = changedSpans(from: inlineFormulas, to: value, range: \.range)
        guard !spans.isEmpty else { return }
        inlineFormulas = value
        rebuildInlineItems()
        invalidateProjectionSpans(spans, in: editor)
        editor.window?.invalidateCursorRects(for: editor)
    }

    func setInlineBadges(_ value: [InlineLayout], in editor: NSTextView) {
        let spans = changedSpans(from: inlineBadges, to: value, range: \.range)
        guard !spans.isEmpty else { return }
        inlineBadges = value
        rebuildInlineItems()
        invalidateProjectionSpans(spans, in: editor)
        editor.window?.invalidateCursorRects(for: editor)
    }

    func setInlineSymbols(_ value: [InlineLayout], in editor: NSTextView) {
        let spans = changedSpans(from: inlineSymbols, to: value, range: \.range)
        guard !spans.isEmpty else { return }
        inlineSymbols = value
        rebuildInlineItems()
        invalidateProjectionSpans(spans, in: editor)
    }

    func setFormulas(_ value: [FormulaLayout], in editor: NSTextView) {
        let spans = changedSpans(from: formulas, to: value, range: \.range)
        guard !spans.isEmpty else { return }
        let regionsChanged = formulas.map(\.range) != value.map(\.range)
        formulas = value
        refreshHiddenFormulaRanges()
        invalidateProjectionSpans(spans, in: editor)
        if regionsChanged {
            editor.window?.invalidateCursorRects(for: editor)
        }
    }

    func isFolded(at offset: Int) -> Bool {
        hidden.contains { NSLocationInRange(offset, $0) }
    }

    func overlapsFold(_ range: NSRange) -> Bool {
        hidden.contains { NSIntersectionRange(range, $0).length > 0 }
    }

    private func isBlockFolded(_ block: TeXEnvironmentBlock) -> Bool {
        hidden.contains { $0.location == block.foldRange.location }
    }

    private func isHiddenInsideAnotherFold(_ range: NSRange) -> Bool {
        hidden.contains { $0 != range && NSLocationInRange(range.location, $0) }
    }

    private func environments(in editor: NSTextView) -> [TeXEnvironmentBlock] {
        let generation = (editor as? ManuscriptTextView)?.textGeneration ?? 0
        if editor is ManuscriptTextView, let cachedEnvironments, cachedEnvironments.generation == generation {
            return cachedEnvironments.blocks
        }
        let blocks = TeXEnvironmentScanner.scan(editor.string)
        if editor is ManuscriptTextView {
            cachedEnvironments = (generation, blocks)
        }
        return blocks
    }

    private func environmentsWithFoldControls(in editor: NSTextView) -> [TeXEnvironmentBlock] {
        let blocks = environments(in: editor)
        guard !blocks.isEmpty, !formulas.isEmpty else { return blocks }
        // A projected formula already uses its rendered view to reopen the source.
        // Its opening tag and any nested math environments share that interaction.
        var index = 0
        return blocks.filter { block in
            while index < formulas.count && NSMaxRange(formulas[index].range) <= block.openRange.location {
                index += 1
            }
            guard index < formulas.count else { return true }
            return !NSLocationInRange(block.openRange.location, formulas[index].range)
        }
    }

    func refreshEnvironmentIndicatorsIfNeeded(in editor: NSTextView) {
        let generation = (editor as? ManuscriptTextView)?.textGeneration ?? 0
        let previous = cachedEnvironments?.blocks
        guard cachedEnvironments?.generation != generation else { return }
        let updated = environments(in: editor)
        if previous != updated {
            editor.needsDisplay = true
            editor.window?.invalidateCursorRects(for: editor)
        }
    }

    private func innermostFoldableEnvironment(at caret: Int, in editor: NSTextView) -> TeXEnvironmentBlock? {
        environments(in: editor)
            .filter { block in
                !isBlockFolded(block)
                    && !isFolded(at: block.openRange.location)
                    && caret >= block.openLineRange.location
                    && (caret < NSMaxRange(block.foldRange) || caret <= NSMaxRange(block.closeRange))
            }
            .max { $0.openRange.location < $1.openRange.location }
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

    func projectedFormula(at offset: Int) -> FormulaLayout? {
        formulas.first { !$0.showsSource && NSLocationInRange(offset, $0.range) }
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
        func shift(_ list: [InlineLayout]) -> [InlineLayout] {
            list.compactMap { item in
                if range.location >= NSMaxRange(item.range) { return item }
                guard NSMaxRange(range) <= item.range.location else {
                    revealed = revealed.map { NSUnionRange($0, item.range) } ?? item.range
                    return nil
                }
                var shifted = item
                shifted.range.location += delta
                shifted.body.location += delta
                return shifted
            }
        }
        inlineFormulas = shift(inlineFormulas)
        inlineBadges = shift(inlineBadges)
        inlineSymbols = shift(inlineSymbols)
        rebuildInlineItems()
        if let revealed { invalidate(in: editor, range: revealed) }
        environmentLayers.cancelTransition()
        guard !hidden.isEmpty else { return }
        var unfoldedSpans: NSRange?
        var nextHidden: [NSRange] = []
        nextHidden.reserveCapacity(hidden.count)
        for fold in hidden {
            if NSMaxRange(range) < fold.location {
                nextHidden.append(NSRange(location: fold.location + delta, length: fold.length))
            } else if range.location >= NSMaxRange(fold) {
                nextHidden.append(fold)
            } else {
                unfoldedSpans = unfoldedSpans.map { NSUnionRange($0, fold) } ?? fold
            }
        }
        hidden = nextHidden
        if let unfoldedSpans {
            foldRevision &+= 1
            invalidateFoldRange(unfoldedSpans, in: editor)
            editor.window?.invalidateCursorRects(for: editor)
        }
    }

    func clear(in editor: NSTextView) {
        inlineLayers.clear()
        environmentLayers.clear()
        cachedEnvironments = nil
        guard !hidden.isEmpty || !formulas.isEmpty || !inlineItems.isEmpty else { return }
        if !hidden.isEmpty { foldRevision &+= 1 }
        hidden = []
        formulas = []
        hiddenFormulaRanges = []
        inlineFormulas = []
        inlineBadges = []
        inlineSymbols = []
        inlineItems = []
        invalidate(in: editor)
        editor.window?.invalidateCursorRects(for: editor)
    }

    func restoreManualFolds(_ ranges: [NSRange], in editor: NSTextView) {
        let length = editor.textStorage?.length ?? 0
        hidden = ranges.filter { $0.location >= 0 && $0.location < length && $0.length > 0 && $0.length <= length - $0.location }
        guard !hidden.isEmpty else { return }
        foldRevision &+= 1
        invalidate(in: editor)
        editor.window?.invalidateCursorRects(for: editor)
    }

    func fold(in editor: NSTextView, outline: [ManuscriptHeading]) {
        let source = editor.string as NSString
        let caret = min(editor.selectedRange().location, source.length)
        let caretLine = source.lineRange(for: NSRange(location: caret, length: 0))
        let enclosingHeading = outline.lastIndex(where: { $0.offset <= caret }).map { ($0, outline[$0]) }
        let headingOnCaretLine = outline.contains { $0.level != .abstract && NSLocationInRange($0.offset, caretLine) }

        if !headingOnCaretLine, let block = innermostFoldableEnvironment(at: caret, in: editor) {
            let headingOffset = enclosingHeading.flatMap { $0.1.level == .abstract ? nil : $0.1.offset }
            if headingOffset.map({ block.openRange.location > $0 }) ?? true {
                let transition = environmentLayers.prepareTransition(for: block.foldRange, isFolding: true, in: editor)
                hidden.append(block.foldRange)
                foldRevision &+= 1
                editor.setSelectedRange(NSRange(location: block.openRange.location, length: 0))
                invalidateFoldRange(block.foldRange, in: editor)
                editor.window?.invalidateCursorRects(for: editor)
                editor.scrollRangeToVisible(editor.selectedRange())
                environmentLayers.playTransition(transition, in: editor)
                return
            }
        }

        guard let (index, heading) = enclosingHeading, heading.level != .abstract else { return }
        let header = source.lineRange(for: NSRange(location: heading.offset, length: 0))
        let next = outline.dropFirst(index + 1).first { $0.level.rawValue <= heading.level.rawValue }?.offset
        let finish = source.range(of: "\\end{document}", options: .backwards).location
        let end = next.map { source.lineRange(for: NSRange(location: $0, length: 0)).location }
            ?? (finish == NSNotFound ? source.length : finish)
        let begin = NSMaxRange(header)
        guard end > begin, !hidden.contains(where: { $0.location == begin }) else { return }
        let foldRange = NSRange(location: begin, length: end - begin)
        let transition = environmentLayers.prepareTransition(for: foldRange, isFolding: true, in: editor)
        hidden.append(foldRange)
        foldRevision &+= 1
        editor.setSelectedRange(NSRange(location: heading.offset, length: 0))
        invalidateFoldRange(foldRange, in: editor)
        editor.window?.invalidateCursorRects(for: editor)
        editor.scrollRangeToVisible(editor.selectedRange())
        environmentLayers.playTransition(transition, in: editor)
    }

    func unfold(in editor: NSTextView, outline: [ManuscriptHeading]) {
        let source = editor.string as NSString
        let caret = min(editor.selectedRange().location, source.length)
        let currentLineEnd = source.length > 0 ? NSMaxRange(source.lineRange(for: NSRange(location: caret, length: 0))) : nil
        let heading = outline.last { $0.offset <= caret }
        let location = heading.map { NSMaxRange(source.lineRange(for: NSRange(location: $0.offset, length: 0))) }
        let removed = hidden.filter { $0.location == currentLineEnd || $0.location == location || NSLocationInRange(caret, $0) }
        guard let target = removed.reduce(nil, { partial, next in
            partial.map { NSUnionRange($0, next) } ?? next
        }) else { return }
        let transition = removed.count == 1 ? environmentLayers.prepareTransition(for: target, isFolding: false, in: editor) : nil
        hidden.removeAll { $0.location == currentLineEnd || $0.location == location || NSLocationInRange(caret, $0) }
        foldRevision &+= 1
        invalidateFoldRange(target, in: editor)
        editor.window?.invalidateCursorRects(for: editor)
        environmentLayers.playTransition(transition, in: editor)
    }

    func reveal(at location: Int, in editor: NSTextView) {
        let removed = hidden.filter { NSLocationInRange(location, $0) }
        guard let target = removed.reduce(nil, { partial, next in
            partial.map { NSUnionRange($0, next) } ?? next
        }) else { return }
        environmentLayers.cancelTransition()
        hidden.removeAll { NSLocationInRange(location, $0) }
        foldRevision &+= 1
        invalidateFoldRange(target, in: editor)
        editor.window?.invalidateCursorRects(for: editor)
    }

    func drawIndicators(in editor: NSTextView, dirty: NSRect) {
        // Gutter fold indicators are composited as Retina CALayers in EnvironmentFoldLayers
        // so left-margin coordinates (x < textContainerInset.width) are never clipped by NSTextView.
    }

    func clickIndicator(at point: NSPoint, in editor: NSTextView) -> Bool {
        if let badge = environmentLayers.visibleBadges.first(where: {
            $0.rect.insetBy(dx: -2, dy: -2).contains(point) && !containsProjectedFormula(at: $0.block.openRange.location)
        }) {
            toggleEnvironment(badge.block, in: editor)
            return true
        }
        let leftMargin = editor.textContainerInset.width + (editor.textContainer?.lineFragmentPadding ?? 0)
        guard point.x <= leftMargin + 1 else { return false }

        let envs = environmentsWithFoldControls(in: editor)
        let envByFoldStart = Dictionary(envs.map { ($0.foldRange.location, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, range) in hidden.enumerated() where !isHiddenInsideAnotherFold(range) {
            let rect = envByFoldStart[range.location].flatMap { environmentIndicatorRect(for: $0, in: editor) }
                ?? indicator(for: range, in: editor)
            if rect?.insetBy(dx: -3, dy: -4).contains(point) == true {
                let transition = environmentLayers.prepareTransition(for: range, isFolding: false, in: editor)
                hidden.remove(at: index)
                foldRevision &+= 1
                invalidateFoldRange(range, in: editor)
                editor.window?.invalidateCursorRects(for: editor)
                (editor as? ManuscriptTextView)?.math?.refreshPreview()
                environmentLayers.playTransition(transition, in: editor)
                return true
            }
        }

        for block in envs where !isBlockFolded(block) && !isFolded(at: block.openRange.location) {
            if environmentIndicatorRect(for: block, in: editor)?.insetBy(dx: -3, dy: -4).contains(point) == true {
                toggleEnvironment(block, in: editor)
                return true
            }
        }
        return false
    }

    func visibleFoldControlRects(in editor: NSTextView) -> [NSRect] {
        var rects = environmentLayers.visibleBadges
            .filter { !containsProjectedFormula(at: $0.block.openRange.location) }
            .map { $0.rect.insetBy(dx: -2, dy: -2) }
        let visible = editor.visibleRect
        let envs = environmentsWithFoldControls(in: editor)
        let envByFoldStart = Dictionary(envs.map { ($0.foldRange.location, $0) }, uniquingKeysWith: { first, _ in first })

        for range in hidden where !isHiddenInsideAnotherFold(range) {
            let rect = envByFoldStart[range.location].flatMap { environmentIndicatorRect(for: $0, in: editor) }
                ?? indicator(for: range, in: editor)
            if let rect, rect.intersects(visible) {
                rects.append(rect.insetBy(dx: -2, dy: -3))
            }
        }
        for block in envs where !isBlockFolded(block) && !isFolded(at: block.openRange.location) {
            if let rect = environmentIndicatorRect(for: block, in: editor), rect.intersects(visible) {
                rects.append(rect.insetBy(dx: -2, dy: -3))
            }
        }
        return rects
    }

    private func containsProjectedFormula(at offset: Int) -> Bool {
        formulas.contains { NSLocationInRange(offset, $0.range) }
    }

    private func toggleEnvironment(_ block: TeXEnvironmentBlock, in editor: NSTextView) {
        let transition: EnvironmentFoldLayers.PendingTransition?
        if let index = hidden.firstIndex(where: { $0.location == block.foldRange.location }) {
            transition = environmentLayers.prepareTransition(for: block.foldRange, isFolding: false, in: editor)
            hidden.remove(at: index)
        } else {
            transition = environmentLayers.prepareTransition(for: block.foldRange, isFolding: true, in: editor)
            hidden.append(block.foldRange)
            let selection = editor.selectedRange()
            if NSLocationInRange(selection.location, block.foldRange)
                || NSIntersectionRange(selection, block.foldRange).length > 0 {
                editor.setSelectedRange(NSRange(location: block.openRange.location, length: 0))
            }
        }
        foldRevision &+= 1
        invalidateFoldRange(block.foldRange, in: editor)
        editor.window?.invalidateCursorRects(for: editor)
        (editor as? ManuscriptTextView)?.math?.refreshPreview()
        environmentLayers.playTransition(transition, in: editor)
    }

    func cancelFoldTransition() {
        environmentLayers.cancelTransition()
    }

    private func indicatorItems(in editor: NSTextView, environments envs: [TeXEnvironmentBlock]) -> [EnvironmentFoldLayers.IndicatorItem] {
        var items: [EnvironmentFoldLayers.IndicatorItem] = []
        let envByFoldStart = Dictionary(envs.map { ($0.foldRange.location, $0) }, uniquingKeysWith: { first, _ in first })

        for range in hidden where !isHiddenInsideAnotherFold(range) {
            if let block = envByFoldStart[range.location] {
                if let rect = environmentIndicatorRect(for: block, in: editor) {
                    items.append(.init(key: block.openRange.location, rect: rect, style: .foldedEnv(block.kind)))
                }
            } else if let rect = indicator(for: range, in: editor) {
                items.append(.init(key: range.location, rect: rect, style: .foldedSection))
            }
        }

        for block in envs where !isBlockFolded(block) && !isFolded(at: block.openRange.location) {
            if let rect = environmentIndicatorRect(for: block, in: editor) {
                items.append(.init(key: block.openRange.location, rect: rect, style: .unfoldedEnv))
            }
        }
        return items
    }

    private func environmentIndicatorRect(for block: TeXEnvironmentBlock, in editor: NSTextView) -> NSRect? {
        guard let manager = editor.layoutManager,
              let length = editor.textStorage?.length,
              block.openRange.location < length else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: block.openRange.location)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let leftMargin = editor.textContainerInset.width + (editor.textContainer?.lineFragmentPadding ?? 0)
        let size: CGFloat = 12
        let x = max(1, ((leftMargin - size) * 0.5).rounded())
        let glyphY = manager.location(forGlyphAt: glyph).y
        let font = (editor.typingAttributes[.font] as? NSFont) ?? .monospacedSystemFont(ofSize: 16, weight: .regular)
        let centerY: CGFloat = if glyphY > 0 && glyphY < line.height - 0.5 {
            editor.textContainerOrigin.y + line.minY + glyphY - font.capHeight * 0.46
        } else {
            editor.textContainerOrigin.y + line.midY
        }
        return NSRect(x: x, y: (centerY - size * 0.5).rounded(), width: size, height: size)
    }

    private func indicator(for range: NSRange, in editor: NSTextView) -> NSRect? {
        guard let manager = editor.layoutManager, range.location > 0 else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: range.location - 1)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let leftMargin = editor.textContainerInset.width + (editor.textContainer?.lineFragmentPadding ?? 0)
        let size: CGFloat = 12
        let x = max(1, ((leftMargin - size) * 0.5).rounded())
        return NSRect(x: x, y: (line.midY + editor.textContainerOrigin.y - size * 0.5).rounded(),
                      width: size, height: size)
    }

    func invalidateTypography(in editor: NSTextView) {
        let length = editor.textStorage?.length ?? 0
        if length > 0 {
            let full = NSRange(location: 0, length: length)
            editor.layoutManager?.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
            editor.layoutManager?.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
        }
        editor.needsDisplay = true
        (editor as? ManuscriptTextView)?.lineNumbers?.needsDisplay = true
    }

    private func invalidateFoldRange(_ fold: NSRange, in editor: NSTextView) {
        guard let storage = editor.textStorage, storage.length > 0 else { return }
        let document = NSRange(location: 0, length: storage.length)
        let expanded = NSRange(location: max(0, fold.location - 1), length: fold.length + 2)
        let clipped = NSIntersectionRange(expanded, document)
        guard clipped.length > 0 else { return }
        // Invalidate whole enclosing lines (e.g. `}\n` after `\end{figure}%`).
        let target = storage.mutableString.lineRange(for: clipped)
        invalidate(in: editor, range: target)
        if let manager = editor.layoutManager, let container = editor.textContainer {
            let visible = editor.visibleRect
            let origin = editor.textContainerOrigin
            let visibleRect = NSRect(x: 0, y: max(0, visible.minY - origin.y),
                                     width: max(1, container.size.width),
                                     height: max(1, visible.height + origin.y + 400))
            manager.ensureLayout(forCharacterRange: target)
            manager.ensureLayout(forBoundingRect: visibleRect, in: container)
            // After AppKit materializes .null glyph chunks across a fold, re-typeset the
            // collapsed line range once so the first visible character after the fold keeps its advance.
            manager.invalidateLayout(forCharacterRange: target, actualCharacterRange: nil)
            manager.ensureLayout(forCharacterRange: target)
            manager.ensureLayout(forBoundingRect: visibleRect, in: container)
            editor.sizeToFit()
        }
    }

    private func invalidateProjectionSpans(_ spans: [NSRange], in editor: NSTextView) {
        // Manual folds already suppress these projections. Invalidating only the hidden glyphs
        // can make TextKit re-typeset from inside a collapsed line and clip the next visible line.
        for span in spans where !hidden.contains(where: { NSIntersectionRange($0, span) == span }) {
            invalidate(in: editor, range: span)
        }
    }

    private func invalidate(in editor: NSTextView, range: NSRange? = nil) {
        let document = NSRange(location: 0, length: editor.textStorage?.length ?? 0)
        let range = range.map { NSIntersectionRange($0, document) } ?? document
        guard range.length > 0 else { return }
        editor.layoutManager?.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        // Folding changes line fragments as well as glyphs. Refresh hit testing and insertion points together.
        editor.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        editor.needsDisplay = true
        (editor as? ManuscriptTextView)?.lineNumbers?.needsDisplay = true
    }

    private func inlineIndex(atOrAfter offset: Int) -> Int {
        var lower = 0
        var upper = inlineItems.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(inlineItems[middle].range) <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private func inlineItem(at offset: Int) -> InlineLayout? {
        let index = inlineIndex(atOrAfter: offset)
        guard index < inlineItems.count,
              NSLocationInRange(offset, inlineItems[index].range),
              !isFolded(at: inlineItems[index].range.location) else { return nil }
        return inlineItems[index]
    }

    func enteringInlineFormula(from offset: Int, movingRight: Bool) -> Int? {
        if movingRight, let item = inlineItem(at: offset), offset == item.range.location {
            return item.body.location
        }
        if !movingRight, offset > 0, let item = inlineItem(at: offset - 1), offset == NSMaxRange(item.range) {
            return NSMaxRange(item.body)
        }
        return nil
    }

    private func inlineItems(in glyphs: NSRange, manager: NSLayoutManager) -> [InlineLayout] {
        guard glyphs.length > 0, !inlineItems.isEmpty else { return [] }
        let start = manager.characterIndexForGlyph(at: glyphs.location)
        let last = manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
        let index = inlineIndex(atOrAfter: start)
        return inlineItems[index...]
            .prefix(while: { $0.range.location <= last })
            .filter { !isFolded(at: $0.range.location) }
    }

    private func inlineRect(_ item: InlineLayout, in editor: NSTextView, manager: NSLayoutManager) -> NSRect {
        let glyph = manager.glyphIndexForCharacter(at: item.range.location)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = editor.textContainerOrigin
        let location = manager.location(forGlyphAt: glyph)
        return NSRect(x: origin.x + line.minX + location.x,
                      y: origin.y + line.minY + location.y - item.baseline,
                      width: item.size.width, height: item.size.height)
    }

    func captureFoldStrip(in editor: NSTextView, rect: NSRect) -> CGImage? {
        let manager = editor.layoutManager
        let container = editor.textContainer
        let query = rect.offsetBy(dx: -editor.textContainerOrigin.x, dy: -editor.textContainerOrigin.y)
        if let manager, let container { manager.ensureLayout(forBoundingRect: query, in: container) }
        guard let rep = editor.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        inlineLayers.captureText {
            editor.effectiveAppearance.performAsCurrentDrawingAppearance {
                editor.cacheDisplay(in: rect, to: rep)
            }
        }
        guard let text = rep.cgImage else { return nil }
        guard !inlineItems.isEmpty, let manager, let container else { return text }

        // The moving strip can extend below the viewport. Use TextKit placement for the
        // entire captured range, including formulas with no onscreen CALayer yet.
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: query, in: container)
        let items = inlineItems(in: glyphs, manager: manager)
        guard !items.isEmpty else { return text }
        guard let context = CGContext(data: nil, width: text.width, height: text.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(text, in: CGRect(x: 0, y: 0, width: text.width, height: text.height))
        context.scaleBy(x: CGFloat(text.width) / rect.width, y: CGFloat(text.height) / rect.height)
        inlineLayers.drawSnapshotItems(items, in: editor, context: context, rect: rect) {
            inlineRect($0, in: editor, manager: manager)
        }
        return context.makeImage()
    }

    func syncInlineFormulaLayers(in editor: NSTextView) {
        guard let manager = editor.layoutManager else { return }
        inlineLayers.sync(
            in: editor,
            items: inlineItems,
            inlineRect: { inlineRect($0, in: editor, manager: manager) },
            itemsInGlyphs: { inlineItems(in: $0, manager: $1) }
        )
        let envs = environmentsWithFoldControls(in: editor)
        environmentLayers.sync(
            in: editor,
            blocks: envs,
            indicators: indicatorItems(in: editor, environments: envs),
            isFoldedAt: { isFolded(at: $0) },
            isBlockFolded: { isBlockFolded($0) }
        )
    }

    func inlineEditingPosition(at point: NSPoint, in editor: NSTextView) -> Int? {
        guard !inlineItems.isEmpty, let manager = editor.layoutManager, let container = editor.textContainer else { return nil }
        let rect = NSRect(x: 0, y: point.y - editor.textContainerOrigin.y, width: container.size.width, height: 1)
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: container)
        guard let item = inlineItems(in: glyphs, manager: manager).first(where: {
            inlineRect($0, in: editor, manager: manager).insetBy(dx: 0, dy: -2).contains(point)
        }) else { return nil }
        return item.body.location
    }

    func visibleInlineRects(in editor: NSTextView) -> [NSRect] {
        guard !inlineItems.isEmpty, let manager = editor.layoutManager, let container = editor.textContainer else { return [] }
        let visible = editor.visibleRect
        let origin = editor.textContainerOrigin
        let rect = NSRect(x: 0, y: max(0, visible.minY - origin.y),
                          width: max(1, container.size.width), height: max(1, visible.height + origin.y))
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container)
        return inlineItems(in: glyphs, manager: manager).compactMap { item in
            guard item.kind == .citation || item.kind == .reference else { return nil }
            let itemRect = inlineRect(item, in: editor, manager: manager)
            return itemRect.intersects(visible) ? itemRect : nil
        }
    }

    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        // TextKit is already generating this range. A glyph-count or geometry query here re-enters generation.
        guard range.length > 0, !hidden.isEmpty || !hiddenFormulaRanges.isEmpty || !inlineItems.isEmpty else { return 0 }
        let chunkStart = characterIndexes[0]
        let chunkEnd = characterIndexes[range.length - 1]
        let activeHidden = hidden.filter { $0.location <= chunkEnd && NSMaxRange($0) > chunkStart }
        let activeFormulas = hiddenFormulaRanges.filter { $0.location <= chunkEnd && NSMaxRange($0) > chunkStart }
        let inlineStart = inlineIndex(atOrAfter: chunkStart)
        let hasInline = inlineStart < inlineItems.count && inlineItems[inlineStart].range.location <= chunkEnd
        guard !activeHidden.isEmpty || !activeFormulas.isEmpty || hasInline else { return 0 }

        var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
        var modified = false
        for index in changed.indices {
            let offset = characterIndexes[index]
            if activeHidden.contains(where: { NSLocationInRange(offset, $0) })
                || activeFormulas.contains(where: { NSLocationInRange(offset, $0) }) {
                changed[index] = .null
            } else if hasInline, let item = inlineItem(at: offset) {
                changed[index] = offset == item.range.location ? .controlCharacter : .null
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
        guard let item = inlineItem(at: index) else { return action }
        return item.range.location == index ? .whitespace : .zeroAdvancement
    }

    func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for container: NSTextContainer,
                       proposedLineFragment: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        let width = inlineItem(at: characterIndex)?.size.width ?? 0
        return NSRect(x: 0, y: 0, width: width, height: 0)
    }

    func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect line: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard glyphs.length > 0, !formulas.isEmpty || !inlineItems.isEmpty else { return false }
        let start = manager.characterIndexForGlyph(at: glyphs.location)
        let last = manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
        if let formula = formulas.first(where: { start <= $0.anchor && $0.anchor <= last && !isFolded(at: $0.anchor) }) {
            let height = formula.height + (formula.showsSource ? line.pointee.height : 0)
            line.pointee.size.height = height
            used.pointee.size.height = height
            return true
        }
        let inline = inlineItems(in: glyphs, manager: manager).filter { $0.range.location >= start }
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
