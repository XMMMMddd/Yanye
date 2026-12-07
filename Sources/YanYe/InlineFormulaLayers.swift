import AppKit
import QuartzCore

/// Composites rendered inline TeX masks in a GPU CALayer pool instead of CPU draw(_:) clipping.
@MainActor
final class InlineFormulaLayers {
    private final class HostView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    private struct TintKey: Hashable {
        let imageID: ObjectIdentifier
        let dark: Bool
    }

    private struct LayerEntry {
        let layer: CALayer
        var imageID: ObjectIdentifier?
        var dark: Bool?
    }

    private let hostView = HostView()
    private var active: [Int: LayerEntry] = [:]
    private var pool: [LayerEntry] = []
    private var tintedCache: [TintKey: CGImage] = [:]
    private var tintedOrder: [TintKey] = []
    private var syncedState: (bounds: NSRect, containerWidth: CGFloat, origin: NSPoint, dark: Bool)?

    init() {
        hostView.identifier = NSUserInterfaceItemIdentifier("InlineFormulaLayerHost")
        hostView.autoresizingMask = [.width, .height]
        hostView.wantsLayer = true
        hostView.layerContentsRedrawPolicy = .never
        hostView.isHidden = true
        hostView.setAccessibilityElement(false)
    }

    func markDirty() {
        syncedState = nil
    }

    func clear() {
        markDirty()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (_, var entry) in active {
            entry.layer.isHidden = true
            entry.layer.contents = nil
            entry.imageID = nil
            pool.append(entry)
        }
        active.removeAll()
        hostView.isHidden = true
        CATransaction.commit()
    }

    func sync(in editor: NSTextView, formulas: [SourceFolding.InlineLayout],
              inlineRect: (SourceFolding.InlineLayout) -> NSRect,
              formulasInGlyphs: (NSRange, NSLayoutManager) -> ArraySlice<SourceFolding.InlineLayout>,
              force: Bool = false) {
        guard !formulas.isEmpty, let manager = editor.layoutManager, let container = editor.textContainer else {
            if !active.isEmpty || !hostView.isHidden { clear() }
            return
        }

        attachIfNeeded(in: editor)
        if hostView.frame != editor.bounds {
            hostView.frame = editor.bounds
        }

        let visible = editor.visibleRect
        let containerWidth = container.size.width
        let origin = editor.textContainerOrigin
        let dark = editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        // A narrower viewport can still fit inside the cached band even though its text has rewrapped.
        if !force, let syncedState,
           syncedState.containerWidth == containerWidth,
           syncedState.origin == origin,
           syncedState.dark == dark,
           syncedState.bounds.contains(visible) {
            return
        }

        let band = visible.insetBy(dx: 0, dy: -120)
        let queryRect = NSRect(x: 0, y: max(0, band.minY - origin.y),
                               width: max(1, containerWidth), height: max(1, band.height + origin.y))
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: queryRect, in: container)
        let visibleFormulas = formulasInGlyphs(glyphs, manager)

        let scale = editor.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let rootLayer = hostView.layer

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        var nextActive: [Int: LayerEntry] = [:]
        nextActive.reserveCapacity(visibleFormulas.count)
        var idle = active

        for formula in visibleFormulas {
            let rect = inlineRect(formula)
            guard !rect.isEmpty, rect.intersects(band) else { continue }
            let key = formula.range.location
            var entry = idle.removeValue(forKey: key) ?? dequeueLayer(rootLayer: rootLayer, scale: scale)
            let imageID = ObjectIdentifier(formula.image)
            if entry.imageID != imageID || entry.dark != dark {
                entry.layer.contents = tintedImage(for: formula.image, dark: dark, editor: editor)
                entry.imageID = imageID
                entry.dark = dark
            }
            if entry.layer.contentsScale != scale {
                entry.layer.contentsScale = scale
            }
            if entry.layer.frame != rect {
                entry.layer.frame = rect
            }
            if entry.layer.isHidden {
                entry.layer.isHidden = false
            }
            nextActive[key] = entry
        }

        for (_, var unused) in idle {
            unused.layer.isHidden = true
            unused.layer.contents = nil
            unused.imageID = nil
            if pool.count < 96 {
                pool.append(unused)
            } else {
                unused.layer.removeFromSuperlayer()
            }
        }

        active = nextActive
        hostView.isHidden = active.isEmpty
        CATransaction.commit()

        syncedState = (band, containerWidth, origin, dark)
    }

    private func attachIfNeeded(in editor: NSTextView) {
        if hostView.superview !== editor {
            hostView.frame = editor.bounds
            if let caretHost = editor.subviews.first(where: { $0.identifier?.rawValue == "SmoothCaretHost" }) {
                editor.addSubview(hostView, positioned: .below, relativeTo: caretHost)
            } else {
                editor.addSubview(hostView)
            }
        }
    }

    private func dequeueLayer(rootLayer: CALayer?, scale: CGFloat) -> LayerEntry {
        if let reused = pool.popLast() {
            reused.layer.contentsScale = scale
            return reused
        }
        let layer = CALayer()
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.isOpaque = false
        layer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "contents": NSNull(),
            "hidden": NSNull(),
            "opacity": NSNull()
        ]
        rootLayer?.addSublayer(layer)
        return LayerEntry(layer: layer, imageID: nil, dark: nil)
    }

    private func tintedImage(for mask: CGImage, dark: Bool, editor: NSTextView) -> CGImage? {
        let key = TintKey(imageID: ObjectIdentifier(mask), dark: dark)
        if let cached = tintedCache[key] { return cached }

        let width = mask.width
        let height = mask.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        var color = CGColor(gray: 0, alpha: 1)
        editor.effectiveAppearance.performAsCurrentDrawingAppearance {
            color = PaperPalette.ink.cgColor
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.clip(to: rect, mask: mask)
        context.setFillColor(color)
        context.fill(rect)
        guard let rendered = context.makeImage() else { return nil }

        tintedCache[key] = rendered
        tintedOrder.append(key)
        if tintedOrder.count > 512 {
            let evicted = tintedOrder.removeFirst()
            tintedCache.removeValue(forKey: evicted)
        }
        return rendered
    }
}
