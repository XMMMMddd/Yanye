import AppKit

final class SourceLineNumbers: NSRulerView {
    static let preferenceKey = "ShowsSourceLineNumbers"

    private var generation: UInt64?
    private var lineStarts = [0]
    private var widthUpdatePending = false
    private let padding: CGFloat = 8

    func refresh() {
        needsDisplay = true
        guard scrollView?.rulersVisible == true, !widthUpdatePending else { return }
        widthUpdatePending = true
        // Retiling the scroll view must happen outside text-storage notifications and drawing.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.widthUpdatePending = false
            guard self.scrollView?.rulersVisible == true,
                  let editor = self.scrollView?.documentView as? ManuscriptTextView else { return }
            self.updateLineStarts(in: editor)
            let sample = String(repeating: "0", count: max(3, String(self.lineStarts.count).count)) as NSString
            let width = sample.size(withAttributes: [.font: self.labelFont(in: editor)]).width
            let thickness = ceil(width) + self.padding * 2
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
        for label in labels {
            let number = String(label.number) as NSString
            let color = label.number == currentLine ? PaperPalette.ink : PaperPalette.comment
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let width = number.size(withAttributes: attributes).width
            let baseline = convert(NSPoint(x: 0, y: label.baseline), from: editor).y
            number.draw(at: NSPoint(x: bounds.maxX - padding - width, y: (baseline - font.ascender).rounded()),
                        withAttributes: attributes)
        }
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
        let defaultBaseline = layout.defaultBaselineOffset(for: sourceFont)
        var labels: [(number: Int, baseline: CGFloat)] = []

        layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, fragment, _ in
            guard fragment.length > 0, rect.intersects(area) else { return }
            let characters = layout.characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
            guard let start = editor.folding.lineNumberLocation(in: characters) else { return }
            let index = self.lineIndex(containing: start)
            guard self.lineStarts[index] == start else { return }

            let glyph = layout.glyphIndexForCharacter(at: start)
            let glyphY = layout.location(forGlyphAt: glyph).y
            let baseline = glyphY > 0 && glyphY < rect.height - 0.5 ? glyphY : defaultBaseline
            labels.append((index + 1, origin.y + rect.minY + baseline))
        }

        let extra = layout.extraLineFragmentRect
        if lineStarts.last == storage.length, layout.extraLineFragmentTextContainer === container, extra.intersects(area) {
            labels.append((lineStarts.count, origin.y + extra.minY + defaultBaseline))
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
