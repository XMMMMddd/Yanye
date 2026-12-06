import AppKit
import WebKit

/// Rasterizes a batch of KaTeX formulas offscreen so the editor can draw them as text-colored masks.
@MainActor
private final class FormulaAtlas: NSObject, WKNavigationDelegate {
    static let fontSize: CGFloat = 24
    static let batchSize = 8
    private let web: WKWebView
    private var loaded = false
    private var pending: (() -> Void)?

    struct Tile {
        let mask: CGImage
        let size: NSSize
        let baseline: CGFloat
    }

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 768, height: 1024), configuration: configuration)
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

        // Offscreen WebKit can report font metrics before it has painted the glyphs into its backing store.
        try? await Task.sleep(for: .milliseconds(85))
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
    private var rendering = false
    private var updating = false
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

    func macroItem(at selection: NSRange, in map: TeXMathMap, definitions: [String: PreviewMacroDefinition]) -> PreviewInlineFormula? {
        let items = inlineItems(in: map, definitions: definitions)
        return items.first { item in
            guard map.region(at: item.range.location) == nil else { return false }
            return item.range.location < selection.location && NSMaxRange(selection) < NSMaxRange(item.range)
        }
    }

    func update(_ map: TeXMathMap, definitions: [String: PreviewMacroDefinition]) {
        guard let editor, !updating, let container = editor.textContainer else { return }
        updating = true
        defer { updating = false }

        let viewport = editor.visibleRect
        let x = editor.textContainerOrigin.x
        let first = editor.characterIndexForInsertion(at: NSPoint(x: x, y: viewport.minY))
        let last = editor.characterIndexForInsertion(at: NSPoint(x: x, y: viewport.maxY))
        let visible = NSRange(location: min(first, last), length: abs(last - first) + 1)
        let nearbyStart = max(0, visible.location - 500)
        let nearbyEnd = NSMaxRange(visible) + 1200
        let selections = editor.selectedRanges.map(\.rangeValue)
        let fontSize = (editor.typingAttributes[.font] as? NSFont)?.pointSize ?? 16
        let availableWidth = container.size.width - 2 * container.lineFragmentPadding
        let length = editor.textStorage?.length ?? 0
        var projected: [SourceFolding.InlineLayout] = []
        var nearby: [PreviewFormula] = []
        var requested = Set<PreviewFormula>()

        for item in inlineItems(in: map, definitions: definitions) {
            let range = item.range
            guard NSMaxRange(range) <= length, !editor.folding.isFolded(at: range.location) else { continue }
            let formula = item.formula

            if NSMaxRange(range) > nearbyStart && range.location < nearbyEnd, requested.insert(formula).inserted {
                nearby.append(formula)
            }
            guard case .rendered(let tile) = cache[formula], availableWidth > 1 else { continue }
            let editing = selections.contains { selection in
                if selection.length > 0 { return NSIntersectionRange(selection, range).length > 0 }
                return range.location < selection.location && selection.location < NSMaxRange(range)
            }
            guard !editing else { continue }
            let scale = min(fontSize / FormulaAtlas.fontSize, availableWidth / tile.size.width)
            let size = NSSize(width: tile.size.width * scale, height: tile.size.height * scale)
            projected.append(SourceFolding.InlineLayout(range: range, body: item.body, image: tile.mask,
                                                        size: size, baseline: tile.baseline * scale))
        }

        editor.folding.setInlineFormulas(projected, in: editor)
        let batch = Array(nearby.lazy.filter { self.cache[$0] == nil }.prefix(FormulaAtlas.batchSize))
        guard !rendering, !batch.isEmpty else { return }
        rendering = true
        atlas.render(batch) { [weak self] results in
            guard let self else { return }
            self.rendering = false
            for (formula, tile) in zip(batch, results) {
                self.cache[formula] = tile.map(Cached.rendered) ?? .unsupported
            }
            // Preserve the formulas needed by the current viewport when evicting.
            if self.cache.count > 384 {
                let keep = Set(nearby)
                let remove = Array(self.cache.keys.lazy.filter { !keep.contains($0) }.prefix(self.cache.count - 384))
                for key in remove { self.cache.removeValue(forKey: key) }
            }
            self.onRender?()
        }
    }
}
