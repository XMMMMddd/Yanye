import AppKit
import CoreText
import SwiftUI

final class SourceLineNumbers: NSRulerView, NSViewToolTipOwner {
    static let preferenceKey = "ShowsSourceLineNumbers"

    private var generation: UInt64?
    private var lineStarts = [0]
    private var widthUpdatePending = false
    private var lineDiff = GitLineDiff.empty
    private var diffFile: URL?
    private var diffChanged = false
    private var drawnLines = Set<Int>()
    private enum Mark: CaseIterable {
        case added, modified, deletedAbove, deletedBelow
    }
    private var markLayers: [Int: [Mark: CALayer]] = [:]
    private let padding: CGFloat = 8
    private let bookmarkColumnWidth: CGFloat = 24
    private var showsLineNumbers = true
    private var bookmarkFile: URL?
    private var bookmarkOffsets: [Int: Int] = [:]
    private var animatedBookmarks = Set<Int>()
    private var jumpedBookmark: Int?
    private struct BookmarkBadge {
        let layer: CALayer
        let number: Int
        let toolTip: NSView.ToolTipTag
    }
    private var bookmarkBadges: [Int: BookmarkBadge] = [:]
    private var aiButtons: [UUID: NSButton] = [:]
    private var buildError: (diagnostic: TeXBuildDiagnostic, offset: Int, action: () -> Void)?
    private var buildErrorButton: NSButton?

    func updateBookmarks(_ offsets: [Int: Int], file: URL?, showsLineNumbers: Bool? = nil, animating: Bool = true) {
        let showNumbers = showsLineNumbers ?? self.showsLineNumbers
        let visible = showNumbers || !offsets.isEmpty || !activeAIJobs.isEmpty || buildError != nil
        guard bookmarkOffsets != offsets || bookmarkFile != file || self.showsLineNumbers != showNumbers ||
                scrollView?.rulersVisible != visible else { return }
        if animating, file == bookmarkFile {
            animatedBookmarks.formUnion(offsets.keys.filter { bookmarkOffsets[$0] != offsets[$0] })
        } else {
            animatedBookmarks.removeAll()
        }
        if bookmarkFile != file || !visible {
            for line in Array(bookmarkBadges.keys) { removeBookmarkBadge(on: line) }
        }
        bookmarkOffsets = offsets
        bookmarkFile = file
        self.showsLineNumbers = showNumbers
        if let scrollView, scrollView.rulersVisible != visible {
            if visible { ruleThickness = bookmarkColumnWidth + (showNumbers ? 38 : 0) }
            scrollView.rulersVisible = visible
        }
        refresh()
    }

    func highlightBookmarkJump(_ number: Int?) {
        if let previous = jumpedBookmark { animatedBookmarks.remove(previous) }
        jumpedBookmark = number
        if let number { animatedBookmarks.insert(number) }
        needsDisplay = true
    }

    func updateLineDiff(_ diff: GitLineDiff, file: URL?) {
        guard lineDiff != diff || diffFile != file else { return }
        diffChanged = diffFile == file
        if diffFile != file {
            for layers in markLayers.values { layers.values.forEach { $0.removeFromSuperlayer() } }
            markLayers.removeAll()
            drawnLines.removeAll()
            diffFile = file
        }
        lineDiff = diff
        needsDisplay = true
    }

    func stopMarkAnimations() {
        for layers in markLayers.values {
            for layer in layers.values { layer.removeAnimation(forKey: CALayer.editorOpacityAnimationKey) }
        }
        for badge in bookmarkBadges.values { badge.layer.removeAnimation(forKey: CALayer.editorOpacityAnimationKey) }
        animatedBookmarks.removeAll()
    }

    func refresh() {
        needsDisplay = true
        guard !widthUpdatePending else { return }
        widthUpdatePending = true
        // Retiling the scroll view must happen outside text-storage notifications and drawing.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.widthUpdatePending = false
            guard let scroll = self.scrollView, let editor = scroll.documentView as? ManuscriptTextView else { return }
            let visible = self.showsLineNumbers || !self.bookmarkOffsets.isEmpty || !self.activeAIJobs.isEmpty || self.buildError != nil
            if scroll.rulersVisible != visible { scroll.rulersVisible = visible }
            guard visible else { return }
            self.updateLineStarts(in: editor)
            let sample = String(repeating: "0", count: max(3, String(self.lineStarts.count).count)) as NSString
            let width = sample.size(withAttributes: [.font: self.labelFont(in: editor)]).width
            let labelsWidth = self.showsLineNumbers ? ceil(width) + self.padding * 2 : 0
            let thickness = self.bookmarkColumnWidth + labelsWidth + (self.buildError == nil ? 0 : 18)
                + (!self.bookmarkOffsets.isEmpty && !self.activeAIJobs.isEmpty ? 12 : 0)
            if self.ruleThickness != thickness { self.ruleThickness = thickness }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        PaperPalette.source.setFill()
        bounds.intersection(dirtyRect).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
        guard let editor = scrollView?.documentView as? ManuscriptTextView else { return }

        let font = labelFont(in: editor)
        let labels = visibleLabels(in: editor)
        let currentLine = lineIndex(containing: editor.selectedRange().location) + 1
        var bookmarksByLine: [Int: Int] = [:]
        for (number, offset) in bookmarkOffsets {
            bookmarksByLine[lineIndex(containing: offset) + 1] = number
        }
        let barHeight = max(4, ceil(font.ascender - font.descender))
        let visible = Set(labels.map(\.number))
        updateAIButtons(labels: labels, bookmarks: bookmarksByLine, font: font, in: editor)
        positionBuildError(labels: labels, font: font, in: editor)
        let spring: Spring? = diffChanged && !editor.reduceMotion ? .smooth : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for label in labels {
            let number = String(label.number) as NSString
            let color = label.number == buildErrorLine(in: editor) ? NSColor.systemRed
                : label.number == currentLine ? PaperPalette.ink : PaperPalette.comment
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let width = number.size(withAttributes: attributes).width
            let baseline = convert(NSPoint(x: 0, y: label.baseline), from: editor).y
            let topY = (baseline - font.ascender).rounded()
            if showsLineNumbers {
                number.draw(at: NSPoint(x: bounds.maxX - padding - width, y: topY), withAttributes: attributes)
            }
            if showsLineNumbers, markLayers[label.number] != nil || lineDiff.marksByLine[label.number] != nil {
                updateMarks(on: label.number, topY: topY, barHeight: barHeight,
                            spring: drawnLines.contains(label.number) ? spring : nil)
            }
            if let bookmark = bookmarksByLine[label.number] {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: number as String, attributes: attributes))
                let inkBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                let center = topY + font.ascender - inkBounds.midY
                updateBookmarkBadge(on: label.number, number: bookmark, center: center, reduceMotion: editor.reduceMotion)
            }
        }
        for line in markLayers.keys.filter({ !showsLineNumbers || !visible.contains($0) }) {
            markLayers.removeValue(forKey: line)?.values.forEach { $0.removeFromSuperlayer() }
        }
        for line in bookmarkBadges.keys.filter({ !visible.contains($0) || bookmarksByLine[$0] == nil }) {
            removeBookmarkBadge(on: line)
        }
        CATransaction.commit()
        animatedBookmarks.removeAll()
        diffChanged = false
        drawnLines = visible
    }

    private var activeAIJobs: [AIWriting.Job] {
        (scrollView?.documentView as? ManuscriptTextView)?.aiWriting?.activeMarkers ?? []
    }

    func updateBuildError(_ diagnostic: TeXBuildDiagnostic?, at offset: Int = 0, action: @escaping () -> Void = {}) {
        guard buildError?.diagnostic != diagnostic || (diagnostic != nil && buildError?.offset != offset) else { return }
        buildError = diagnostic.map { ($0, offset, action) }
        if let diagnostic {
            let button = buildErrorButton ?? NSButton(frame: .zero)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.image = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            button.contentTintColor = .systemRed
            button.toolTip = "第 \(diagnostic.line) 行 · \(diagnostic.message)"
            button.setAccessibilityLabel(button.toolTip)
            button.identifier = NSUserInterfaceItemIdentifier("TeXBuildError")
            button.target = self
            button.action = #selector(openBuildError)
            if buildErrorButton == nil { addSubview(button) }
            buildErrorButton = button
        } else {
            buildErrorButton?.removeFromSuperview()
            buildErrorButton = nil
        }
        refresh()
    }

    private func buildErrorLine(in editor: ManuscriptTextView) -> Int? {
        guard let offset = buildError?.offset else { return nil }
        return lineIndex(containing: editor.folding.projectedFormula(at: offset)?.range.location ?? offset) + 1
    }

    private func positionBuildError(labels: [(number: Int, baseline: CGFloat)], font: NSFont, in editor: ManuscriptTextView) {
        guard let button = buildErrorButton else { return }
        guard let label = labels.first(where: { $0.number == buildErrorLine(in: editor) }) else { button.isHidden = true; return }
        let baseline = convert(NSPoint(x: 0, y: label.baseline), from: editor).y
        let x = bookmarkColumnWidth + (!bookmarkOffsets.isEmpty && !activeAIJobs.isEmpty ? 12 : 0)
        button.frame = NSRect(x: x, y: (baseline - font.capHeight / 2 - 8).rounded(), width: 16, height: 16)
        button.isHidden = false
    }

    @objc private func openBuildError() { buildError?.action() }

    private func updateAIButtons(labels: [(number: Int, baseline: CGFloat)], bookmarks: [Int: Int], font: NSFont,
                                 in editor: ManuscriptTextView) {
        var byLine: [Int: AIWriting.Job] = [:]
        let length = editor.textStorage?.length ?? 0
        for job in activeAIJobs {
            let offset = min(job.presentationAnchor.range.location, length)
            let visibleOffset = editor.folding.projectedFormula(at: offset)?.range.location ?? offset
            byLine[lineIndex(containing: visibleOffset) + 1] = job
        }
        var visible: Set<UUID> = []
        for label in labels {
            guard let job = byLine[label.number] else { continue }
            visible.insert(job.id)
            let button = aiButtons[job.id] ?? NSButton(frame: .zero)
            if aiButtons[job.id] == nil {
                button.isBordered = false
                button.imagePosition = .imageOnly
                button.target = self
                button.action = #selector(openAIRequest(_:))
                button.identifier = NSUserInterfaceItemIdentifier(job.id.uuidString)
                aiButtons[job.id] = button
                addSubview(button)
            }
            if button.toolTip != job.status || button.accessibilityIdentifier() != job.symbol {
                button.image = NSImage(systemSymbolName: job.symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
                button.contentTintColor = job.isStale ? .secondaryLabelColor : PaperPalette.accent
                button.toolTip = job.status
                button.setAccessibilityLabel(job.status)
                button.setAccessibilityIdentifier(job.symbol)
            }
            let baseline = convert(NSPoint(x: 0, y: label.baseline), from: editor).y
            let y = baseline - font.capHeight / 2 - 8
            let x: CGFloat = bookmarks[label.number] == nil ? 4 : 18
            button.frame = NSRect(x: x, y: y.rounded(), width: 16, height: 16)
        }
        for id in aiButtons.keys.filter({ !visible.contains($0) }) { aiButtons.removeValue(forKey: id)?.removeFromSuperview() }
    }

    @objc private func openAIRequest(_ button: NSButton) {
        guard let value = button.identifier?.rawValue, let id = UUID(uuidString: value),
              let editor = scrollView?.documentView as? ManuscriptTextView else { return }
        editor.aiWriting?.show(id, reveal: false)
    }

    private func updateBookmarkBadge(on lineNumber: Int, number: Int, center: CGFloat, reduceMotion: Bool) {
        guard let layer else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: [
            .font: font, .foregroundColor: PaperPalette.source
        ]))
        let ink = CTLineGetBoundsWithOptions(text, .useGlyphPathBounds)
        let size = NSSize(width: 15, height: 15)
        let scale = window?.backingScaleFactor ?? 1
        let x = bounds.minX + (bookmarkColumnWidth - size.width) / 2
        let y = center - size.height / 2
        let frame = NSRect(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale,
                           width: size.width, height: size.height)
        let existing = bookmarkBadges[lineNumber]
        let badge = existing?.layer ?? CALayer()
        let fill = PaperPalette.accent.cgColor
        if badge.contents == nil || existing?.number != number || badge.contentsScale != scale || badge.backgroundColor != fill {
            let width = Int(ceil(size.width * scale))
            let height = Int(ceil(size.height * scale))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.scaleBy(x: scale, y: scale)
            context.textPosition = CGPoint(x: size.width / 2 - ink.midX, y: size.height / 2 - ink.midY)
            CTLineDraw(text, context)
            badge.contents = context.makeImage()
            badge.contentsScale = scale
            badge.backgroundColor = fill
            badge.cornerRadius = size.height / 2
        }
        if existing?.layer.frame != frame || existing?.number != number {
            if let existing { removeToolTip(existing.toolTip) }
            badge.frame = frame
            let toolTip = addToolTip(frame, owner: self, userData: nil)
            bookmarkBadges[lineNumber] = BookmarkBadge(layer: badge, number: number, toolTip: toolTip)
        }
        if badge.superlayer == nil { layer.addSublayer(badge) }
        badge.borderWidth = jumpedBookmark == number ? 1 : 0
        badge.borderColor = PaperPalette.source.cgColor
        if animatedBookmarks.contains(number) {
            badge.animateEditorOpacity(from: jumpedBookmark == number ? 0.35 : 0, spring: reduceMotion ? nil : .smooth)
        }
    }

    private func removeBookmarkBadge(on line: Int) {
        guard let badge = bookmarkBadges.removeValue(forKey: line) else { return }
        removeToolTip(badge.toolTip)
        badge.layer.removeFromSuperlayer()
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        guard let (line, badge) = bookmarkBadges.first(where: { $0.value.toolTip == tag }) else { return "" }
        return "第 \(line) 行 · 书签 \(badge.number)"
    }

    private func updateMarks(on line: Int, topY: CGFloat, barHeight: CGFloat, spring: Spring?) {
        guard let layer else { return }
        let mark = lineDiff.marksByLine[line]
        var layers = markLayers[line] ?? [:]
        for style in Mark.allCases {
            let shown: Bool
            let color: NSColor
            let rect: NSRect
            switch style {
            case .added, .modified:
                shown = mark?.kind == (style == .added ? .added : .modified)
                color = (style == .added ? PaperPalette.mathDelimiter : PaperPalette.accent).withAlphaComponent(0.85)
                rect = NSRect(x: bounds.maxX - 4.5, y: topY, width: 2.5, height: barHeight)
            case .deletedAbove, .deletedBelow:
                shown = style == .deletedAbove ? mark?.deletedAbove == true : mark?.deletedBelow == true
                color = PaperPalette.mathCommand.withAlphaComponent(0.9)
                let y = style == .deletedAbove ? topY - 1 : topY + barHeight - 1
                rect = NSRect(x: bounds.maxX - 6.5, y: y, width: 5.5, height: 2)
            }
            guard shown || layers[style] != nil else { continue }
            let indicator: CALayer
            if let existing = layers[style] {
                indicator = existing
            } else {
                indicator = CALayer()
                indicator.opacity = 0
                indicator.cornerRadius = min(rect.width, rect.height) / 2
                layer.addSublayer(indicator)
                layers[style] = indicator
            }
            indicator.frame = rect
            indicator.backgroundColor = color.cgColor
            let opacity: Float = shown ? 1 : 0
            if indicator.opacity != opacity {
                let from = indicator.presentation()?.opacity ?? indicator.opacity
                indicator.opacity = opacity
                indicator.animateEditorOpacity(from: from, spring: spring)
            }
        }
        markLayers[line] = layers
    }

    func visibleLabels(in editor: ManuscriptTextView) -> [(number: Int, baseline: CGFloat)] {
        guard let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage else { return [] }
        updateLineStarts(in: editor)

        let origin = editor.textContainerOrigin
        let viewport = editor.visibleRect
        let area = NSRect(x: 0, y: viewport.minY - origin.y, width: container.size.width, height: viewport.height)
        let glyphs = layout.glyphRange(forBoundingRect: area, in: container)
        let sourceFont = editor.typingAttributes[.font] as? NSFont ?? .monospacedSystemFont(ofSize: 16, weight: .regular)
        let defaultLineHeight = layout.defaultLineHeight(for: sourceFont)
        let defaultBaseline = layout.defaultBaselineOffset(for: sourceFont)
        let descentSpace = defaultLineHeight - defaultBaseline
        var labels: [(number: Int, baseline: CGFloat)] = []

        func emptyBaseline(for fragmentHeight: CGFloat) -> CGFloat {
            fragmentHeight > defaultLineHeight ? max(defaultBaseline, fragmentHeight - descentSpace) : defaultBaseline
        }

        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, fragment, _ in
            guard fragment.length > 0, rect.intersects(area) else { return }
            let characters = layout.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
            guard let start = editor.folding.lineNumberLocation(in: characters) else { return }
            let index = self.lineIndex(containing: start)
            guard self.lineStarts[index] == start else { return }

            let glyph = layout.glyphIndexForCharacter(at: start)
            let glyphY = layout.location(forGlyphAt: glyph).y
            let baseline = glyphY > 0 && glyphY < rect.height - 0.5 ? glyphY : emptyBaseline(for: rect.height)
            labels.append((index + 1, origin.y + rect.minY + baseline))
        }

        let extra = layout.extraLineFragmentRect
        if lineStarts.last == storage.length, layout.extraLineFragmentTextContainer === container, extra.intersects(area) {
            labels.append((lineStarts.count, origin.y + extra.minY + emptyBaseline(for: extra.height)))
        }
        return labels
    }

    private func labelFont(in editor: NSTextView) -> NSFont {
        let size = (editor.typingAttributes[.font] as? NSFont)?.pointSize ?? 16
        return .monospacedDigitSystemFont(ofSize: max(9, size * 0.75), weight: .regular)
    }

    private func updateLineStarts(in editor: ManuscriptTextView) {
        guard generation != editor.textGeneration, let source = editor.textStorage?.mutableString else { return }
        generation = editor.textGeneration
        lineStarts.removeAll(keepingCapacity: true)
        lineStarts.append(0)
        let length = source.length
        var start = 0
        while start < length {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            if contentsEnd < end { lineStarts.append(end) }
            start = end
        }
    }

    private func lineIndex(containing location: Int) -> Int {
        var lower = 0
        var upper = lineStarts.count
        while lower + 1 < upper {
            let middle = (lower + upper) / 2
            if lineStarts[middle] <= location { lower = middle } else { upper = middle }
        }
        return lower
    }
}
