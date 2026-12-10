import AppKit
import WebKit

/// Rasterizes a batch of KaTeX formulas offscreen so the editor can draw them as text-colored masks.
@MainActor
private final class FormulaAtlas: NSObject, WKNavigationDelegate {
    static let fontSize: CGFloat = 24
    static let batchSize = 32
    private let web: WKWebView
    private var loaded = false
    private var warmed = false
    private var pending: (() -> Void)?

    struct Tile {
        let mask: CGImage
        let size: NSSize
        let baseline: CGFloat
    }

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 768, height: 2048), configuration: configuration)
        super.init()
        web.navigationDelegate = self
        if let url = Bundle.main.url(forResource: "preview", withExtension: "html", subdirectory: "MathPreview") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    func render(_ formulas: [PreviewFormula], completion: @escaping ([Tile?]) -> Void) {
        let start: () -> Void = { [weak self] in
            Task { [weak self] in
                let tiles = await self?.render(formulas)
                completion(tiles ?? Array(repeating: nil, count: formulas.count))
            }
        }
        if loaded {
            start()
        } else {
            pending = start
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        let run = pending
        pending = nil
        run?()
    }

    private func render(_ formulas: [PreviewFormula]) async -> [Tile?]? {
        let result = try? await web.callAsyncJavaScript("return await renderFormulaAtlas(formulas, size)",
            arguments: ["formulas": formulas.map(\.scriptArguments), "size": Self.fontSize], in: nil, contentWorld: .page)
        guard let boxes = result as? [Any], boxes.count == formulas.count else { return nil }
        let metrics = boxes.map { $0 as? [Double] }.map { $0?.count == 5 ? $0 : nil }
        let tiles = metrics.compactMap { $0 }
        guard let width = tiles.map({ $0[0] + $0[2] }).max(),
              let height = tiles.map({ $0[1] + $0[3] }).max(),
              width > 0, width <= web.bounds.width, height > 0, height <= web.bounds.height else { return nil }

        // Offscreen WebKit can report font metrics before painting newly loaded fonts into its backing store.
        try? await Task.sleep(for: .milliseconds(warmed ? 18 : 55))
        warmed = true
        let configuration = WKSnapshotConfiguration()
        configuration.rect = NSRect(x: 0, y: 0, width: width, height: height)
        guard let snapshot = try? await web.takeSnapshot(configuration: configuration),
              let original = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let gray = CGContext(data: nil, width: original.width, height: original.height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }

        gray.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height))
        guard let atlas = gray.makeImage(), let pixels = gray.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let scaleX = CGFloat(atlas.width) / width
        let scaleY = CGFloat(atlas.height) / height
        return metrics.map { metrics in
            guard let metrics else { return nil }
            let box = CGRect(x: metrics[0] * scaleX, y: metrics[1] * scaleY,
                             width: metrics[2] * scaleX, height: metrics[3] * scaleY).integral
            // Trim empty rows so KaTeX's line box does not enlarge ordinary prose.
            let columns = Int(box.minX)..<Int(box.maxX)
            let rows = Int(box.minY)..<Int(box.maxY)
            guard rows.upperBound <= atlas.height, columns.upperBound <= atlas.width else { return nil }
            func containsInk(_ y: Int) -> Bool {
                let row = pixels.advanced(by: y * gray.bytesPerRow)
                return columns.contains { row[$0] > 8 }
            }
            guard let first = rows.first(where: containsInk), let last = rows.last(where: containsInk) else { return nil }
            let top = max(rows.lowerBound, first - 1)
            let bottom = min(rows.upperBound, last + 2)
            let ink = CGRect(x: box.minX, y: CGFloat(top), width: box.width, height: CGFloat(bottom - top))
            guard let mask = atlas.cropping(to: ink) else { return nil }
            return Tile(mask: mask, size: NSSize(width: metrics[2], height: ink.height / scaleY),
                        baseline: metrics[4] - (ink.minY - box.minY) / scaleY)
        }
    }
}

@MainActor
final class InlineFormulaProjection {
    private enum Cached {
        case rendered(FormulaAtlas.Tile)
        case unsupported
    }

    private weak var editor: ManuscriptTextView?
    private lazy var atlas = FormulaAtlas()
    private var cache: [PreviewFormula: Cached] = [:]
    private var cachedScan: (code: NSString, definitions: [String: PreviewMacroDefinition], items: [PreviewInlineFormula])?
    private var lastProjection: (code: NSString, definitions: [String: PreviewMacroDefinition], editingRanges: [NSRange],
                                 fontName: String, fontSize: CGFloat, availableWidth: CGFloat, cacheVersion: Int,
                                 foldedCount: Int, foldRevision: Int)?
    private var cacheVersion = 0
    private var rendering = false
    private var updating = false
    private var prewarmedKey: (code: NSString, definitions: [String: PreviewMacroDefinition], window: NSRange, cacheVersion: Int)?
    private var prewarmTask: Task<Void, Never>?
    var onRender: (() -> Void)?

    init(editor: ManuscriptTextView) {
        self.editor = editor
    }

    private func inlineItems(in map: TeXMathMap, definitions: [String: PreviewMacroDefinition]) -> [PreviewInlineFormula] {
        if let cachedScan, cachedScan.code === map.code, cachedScan.definitions == definitions {
            return cachedScan.items
        }
        let items = PreviewMacroInline.inlineItems(in: map, definitions: definitions)
        cachedScan = (map.code, definitions, items)
        return items
    }

    private func itemIndex(atOrAfter offset: Int, in items: [PreviewInlineFormula]) -> Int {
        var lower = 0
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(items[middle].range) < offset { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private func editingFormulaRanges(for selections: [NSRange], in items: [PreviewInlineFormula]) -> [NSRange] {
        guard !items.isEmpty, !selections.isEmpty else { return [] }
        var ranges: [NSRange] = []
        for selection in selections {
            let start = itemIndex(atOrAfter: selection.location, in: items)
            var index = start
            while index < items.count {
                let range = items[index].range
                if selection.length > 0 {
                    if range.location >= NSMaxRange(selection) { break }
                    if NSIntersectionRange(selection, range).length > 0 {
                        ranges.append(range)
                    }
                } else {
                    if range.location > selection.location { break }
                    if selection.location <= NSMaxRange(range) {
                        ranges.append(range)
                    }
                }
                index += 1
            }
        }
        return ranges
    }

    func macroItem(at selection: NSRange, in map: TeXMathMap, definitions: [String: PreviewMacroDefinition]) -> PreviewInlineFormula? {
        let items = inlineItems(in: map, definitions: definitions)
        let start = itemIndex(atOrAfter: selection.location, in: items)
        for item in items[start...] {
            if item.range.location >= selection.location { break }
            if NSMaxRange(selection) < NSMaxRange(item.range) {
                return map.region(at: item.range.location) == nil ? item : nil
            }
        }
        return nil
    }

    func update(_ map: TeXMathMap, definitions: [String: PreviewMacroDefinition]) {
        guard let editor, !updating, let container = editor.textContainer, let layout = editor.layoutManager else { return }
        updating = true
        defer { updating = false }

        let selections = editor.selectedRanges.map(\.rangeValue)
        let activeFont = editor.typingAttributes[.font] as? NSFont
        let fontName = activeFont?.fontName ?? ""
        let fontSize = activeFont?.pointSize ?? 16
        let availableWidth = container.size.width - 2 * container.lineFragmentPadding
        let foldedCount = editor.folding.inlineFormulas.count
        let foldRevision = editor.folding.foldRevision
        let items = inlineItems(in: map, definitions: definitions)
        let editingRanges = editingFormulaRanges(for: selections, in: items)
        let projectionUnchanged = lastProjection.map {
            $0.code === map.code && $0.definitions == definitions && $0.editingRanges == editingRanges &&
            $0.fontName == fontName && $0.fontSize == fontSize && $0.availableWidth == availableWidth &&
            $0.cacheVersion == cacheVersion && $0.foldedCount == foldedCount && $0.foldRevision == foldRevision
        } == true

        let viewport = editor.visibleRect
        let rect = NSRect(x: 0, y: max(0, viewport.minY - editor.textContainerOrigin.y),
                          width: max(1, container.size.width), height: max(1, viewport.height + editor.textContainerOrigin.y))
        let visibleGlyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container)
        let visible = layout.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        let length = editor.textStorage?.length ?? 0
        let nearbyStart = max(0, visible.location - 2000)
        let nearbyEnd = min(length, NSMaxRange(visible) + 3500)
        let prewarmStart = max(0, visible.location - 40_000)
        let prewarmEnd = min(length, NSMaxRange(visible) + 40_000)
        let prewarmWindow = NSRange(location: prewarmStart, length: max(0, prewarmEnd - prewarmStart))

        let allPrewarmed = prewarmedKey.map {
            $0.code === map.code && $0.definitions == definitions &&
            $0.cacheVersion == cacheVersion &&
            NSIntersectionRange($0.window, NSRange(location: nearbyStart, length: max(0, nearbyEnd - nearbyStart))) == NSRange(location: nearbyStart, length: max(0, nearbyEnd - nearbyStart))
        } == true
        if projectionUnchanged && (allPrewarmed || rendering) { return }

        var projected: [SourceFolding.InlineLayout] = []
        var priority: [PreviewFormula] = []
        var background: [PreviewFormula] = []
        var requestedPriority = Set<PreviewFormula>()
        var requestedBackground = Set<PreviewFormula>()
        let center = (visible.location + NSMaxRange(visible)) / 2
        let allowBackgroundPrewarm = cache.count < 900

        if !projectionUnchanged {
            projected.reserveCapacity(items.count)
            let editingSet = Set(editingRanges)
            for item in items {
                let range = item.range
                guard NSMaxRange(range) <= length, !editor.folding.isFolded(at: range.location) else { continue }
                let formula = item.formula

                if cache[formula] == nil {
                    if NSMaxRange(range) > nearbyStart && range.location < nearbyEnd {
                        if requestedPriority.insert(formula).inserted { priority.append(formula) }
                    } else if allowBackgroundPrewarm, NSMaxRange(range) > prewarmStart && range.location < prewarmEnd,
                              requestedBackground.insert(formula).inserted {
                        background.append(formula)
                    }
                }
                guard case .rendered(let tile) = cache[formula], availableWidth > 1, !editingSet.contains(range) else { continue }
                let scale = min(fontSize / FormulaAtlas.fontSize, availableWidth / tile.size.width)
                let size = NSSize(width: tile.size.width * scale, height: tile.size.height * scale)
                projected.append(SourceFolding.InlineLayout(range: range, body: item.body, image: tile.mask,
                                                            size: size, baseline: tile.baseline * scale))
            }
            editor.folding.setInlineFormulas(projected, in: editor)
            lastProjection = (map.code, definitions, editingRanges, fontName, fontSize, availableWidth, cacheVersion,
                              editor.folding.inlineFormulas.count, foldRevision)
        } else {
            let startIndex = itemIndex(atOrAfter: prewarmStart, in: items)
            for item in items[startIndex...] {
                let range = item.range
                if range.location >= prewarmEnd { break }
                guard NSMaxRange(range) <= length, !editor.folding.isFolded(at: range.location) else { continue }
                let formula = item.formula
                guard cache[formula] == nil else { continue }
                if NSMaxRange(range) > nearbyStart && range.location < nearbyEnd {
                    if requestedPriority.insert(formula).inserted { priority.append(formula) }
                } else if allowBackgroundPrewarm, requestedBackground.insert(formula).inserted {
                    background.append(formula)
                }
            }
        }

        let batch: [PreviewFormula]
        let isBackground: Bool
        if !priority.isEmpty {
            batch = Array(priority.prefix(FormulaAtlas.batchSize))
            isBackground = false
        } else if !background.isEmpty {
            // Pre-warm nearby document formulas closest to the current viewport so scrolling stays instant.
            let startIndex = itemIndex(atOrAfter: prewarmStart, in: items)
            let nearCenter = items[startIndex...]
                .prefix(while: { $0.range.location < prewarmEnd })
                .filter { cache[$0.formula] == nil }
                .sorted { abs($0.range.location - center) < abs($1.range.location - center) }
            var unique: [PreviewFormula] = []
            var seen = Set<PreviewFormula>()
            for item in nearCenter {
                if seen.insert(item.formula).inserted {
                    unique.append(item.formula)
                    if unique.count >= FormulaAtlas.batchSize { break }
                }
            }
            batch = unique
            isBackground = true
        } else {
            prewarmedKey = (map.code, definitions, prewarmWindow, cacheVersion)
            return
        }
        prewarmedKey = nil

        guard !rendering, !batch.isEmpty else { return }
        prewarmTask?.cancel()
        prewarmTask = nil
        let startBatch: () -> Void = { [weak self] in
            guard let self, !self.rendering else { return }
            self.rendering = true
            self.atlas.render(batch) { [weak self] results in
                guard let self else { return }
                self.rendering = false
                for (formula, tile) in zip(batch, results) {
                    self.cache[formula] = tile.map(Cached.rendered) ?? .unsupported
                }
                self.cacheVersion &+= 1
                // Preserve the formulas needed near the viewport when evicting.
                if self.cache.count > 1024 {
                    let keep = Set(items.lazy.filter {
                        NSMaxRange($0.range) > nearbyStart && $0.range.location < nearbyEnd
                    }.map(\.formula))
                    let remove = Array(self.cache.keys.lazy.filter { !keep.contains($0) }.prefix(self.cache.count - 1024))
                    for key in remove { self.cache.removeValue(forKey: key) }
                }
                self.onRender?()
            }
        }
        if isBackground {
            prewarmTask = Task {
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                startBatch()
            }
        } else {
            startBatch()
        }
    }
}
