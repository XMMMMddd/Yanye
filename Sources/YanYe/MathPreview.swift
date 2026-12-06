import AppKit
import WebKit

@MainActor
final class MathPreview: NSObject, WKNavigationDelegate {
    private final class PreviewView: WKWebView {
        override var acceptsFirstResponder: Bool { false }
    }

    private final class Bubble: NSView {
        var pointer: (x: CGFloat, below: Bool)?
        static let tipHeight: CGFloat = 6

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let pointer else { return }
            var body = bounds.insetBy(dx: 0.5, dy: 0.5)
            body.size.height -= Self.tipHeight
            if pointer.below { body.origin.y += Self.tipHeight }
            let radius: CGFloat = 8
            let tipX = min(max(pointer.x, body.minX + radius + 5), body.maxX - radius - 5)

            let path = NSBezierPath()
            path.move(to: NSPoint(x: body.minX + radius, y: body.minY))
            if pointer.below {
                path.line(to: NSPoint(x: tipX - 5, y: body.minY))
                path.line(to: NSPoint(x: tipX, y: body.minY - Self.tipHeight))
                path.line(to: NSPoint(x: tipX + 5, y: body.minY))
            }
            path.appendArc(from: NSPoint(x: body.maxX, y: body.minY),
                           to: NSPoint(x: body.maxX, y: body.maxY), radius: radius)
            path.appendArc(from: NSPoint(x: body.maxX, y: body.maxY),
                           to: NSPoint(x: body.minX, y: body.maxY), radius: radius)
            if !pointer.below {
                path.line(to: NSPoint(x: tipX + 5, y: body.maxY))
                path.line(to: NSPoint(x: tipX, y: body.maxY + Self.tipHeight))
                path.line(to: NSPoint(x: tipX - 5, y: body.maxY))
            }
            path.appendArc(from: NSPoint(x: body.minX, y: body.maxY),
                           to: NSPoint(x: body.minX, y: body.minY), radius: radius)
            path.appendArc(from: NSPoint(x: body.minX, y: body.minY),
                           to: NSPoint(x: body.maxX, y: body.minY), radius: radius)
            path.close()
            PaperPalette.floating.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    private struct Request: Equatable {
        let formula: PreviewFormula
        let display: Bool
        let dark: Bool
        let fontSize: CGFloat
    }

    private weak var editor: ManuscriptTextView?
    private var webView: WKWebView?
    private let bubble = Bubble()
    private var loaded = false
    private var request: Request?
    private var renderedSize: NSSize?
    private var observers: [NSObjectProtocol] = []
    private var opening: Int?
    private var renderTask: Task<Void, Never>?

    init(editor: ManuscriptTextView) {
        self.editor = editor
        bubble.isHidden = true
    }

    func show(_ formula: PreviewFormula, display: Bool, opening: Int?) {
        guard let editor else { return }
        if webView == nil { makeView() }
        guard webView != nil else { return }
        if bubble.superview == nil {
            editor.addSubview(bubble, positioned: .below, relativeTo: nil)
            observeViewport(editor)
        }
        let points = (editor.typingAttributes[.font] as? NSFont)?.pointSize ?? 16
        let next = Request(formula: formula, display: display,
                           dark: editor.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
                           fontSize: points)
        let changed = request != next
        if changed, self.opening != opening || request?.display != display {
            renderedSize = nil
        }
        request = next
        self.opening = opening
        position()
        if changed { render(after: .milliseconds(90)) }
    }

    func hide() {
        bubble.removeFromSuperview()
        bubble.isHidden = true
        renderTask?.cancel()
        request = nil
        renderedSize = nil
        opening = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    private func makeView() {
        guard let url = Bundle.main.url(forResource: "preview", withExtension: "html", subdirectory: "MathPreview") else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = PreviewView(frame: NSRect(x: 0, y: 0, width: 320, height: 90), configuration: configuration)
        view.navigationDelegate = self
        view.setAccessibilityLabel("当前数学公式预览")
        view.underPageBackgroundColor = PaperPalette.floating
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        view.layer?.masksToBounds = true
        bubble.identifier = NSUserInterfaceItemIdentifier("MathPreview")
        bubble.addSubview(view)
        webView = view
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        render(after: .zero)
    }

    private func render(after delay: Duration) {
        renderTask?.cancel()
        guard loaded, let webView, let request else { return }
        renderTask = Task { [weak self, weak webView] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let webView else { return }
            let result = try? await webView.callAsyncJavaScript("return await renderFloatingPreview(formula, display, dark, size)",
                arguments: ["formula": request.formula.scriptArguments, "display": request.display,
                            "dark": request.dark, "size": request.fontSize],
                in: nil, contentWorld: .page)
            guard !Task.isCancelled, let self, self.request == request else { return }
            if let size = result as? [Double], size.count == 2 {
                self.renderedSize = NSSize(width: size[0], height: size[1])
            } else {
                self.renderedSize = nil
            }
            self.position()
        }
    }

    func position() {
        guard let editor, let window = editor.window, let webView, bubble.superview != nil,
              let request, let renderedSize else {
            bubble.isHidden = true
            return
        }
        func line(at position: Int) -> NSRect {
            let rect = editor.firstRect(forCharacterRange: NSRange(location: position, length: 0), actualRange: nil)
            return editor.convert(window.convertFromScreen(rect), from: nil)
        }

        let caret = line(at: editor.selectedRange().location)
        let viewport = editor.visibleRect.insetBy(dx: 7, dy: 4)
        guard caret.height > 0, caret.midY >= viewport.minY, caret.midY <= viewport.maxY, viewport.width > 44 else {
            bubble.isHidden = true
            return
        }

        let opener = opening.flatMap { offset in
            offset <= (editor.textStorage?.length ?? 0) ? line(at: offset) : nil
        }.flatMap { rect in
            rect.height > 0 && rect.midY >= viewport.minY && rect.midY <= viewport.maxY ? rect : nil
        }
        let anchor = opener.flatMap { request.display || abs($0.midY - caret.midY) < 1 ? $0 : nil } ?? caret
        let tip = request.display ? 0 : Bubble.tipHeight
        let width = min(request.display ? 410 : min(420, max(48, renderedSize.width + 20)), viewport.width)
        let height = (request.display ? 94 : min(108, max(30, renderedSize.height + 12))) + tip
        let gap: CGFloat = request.display ? 3 : 2
        let completion = editor.assistance?.suggestionsFrame
        func frames(at line: NSRect) -> [(frame: NSRect, below: Bool)] {
            let x = min(max(line.minX - (request.display ? 0 : 13), viewport.minX), viewport.maxX - width)
            let above = NSRect(x: x, y: line.minY - height - gap, width: width, height: height)
            let below = NSRect(x: x, y: line.maxY + gap, width: width, height: height)
            return [(above, false), (below, true)]
        }
        let aroundCaret = Array(frames(at: caret).reversed())
        let candidates = request.display
            ? (opener == nil ? aroundCaret : frames(at: anchor) + aroundCaret)
            : frames(at: anchor)
        guard let (frame, below) = candidates.first(where: { placement in
            viewport.contains(placement.frame) &&
                (placement.frame.maxY <= caret.minY || placement.frame.minY >= caret.maxY) &&
                completion?.intersects(placement.frame) != true
        }) else {
            bubble.isHidden = true
            return
        }

        let appearing = bubble.isHidden
        bubble.frame = frame
        bubble.pointer = request.display ? nil : (x: anchor.minX - frame.minX, below: below)
        if request.display {
            webView.frame = bubble.bounds
        } else {
            var content = bubble.bounds.insetBy(dx: 9, dy: 5)
            content.size.height -= tip
            if below { content.origin.y += tip }
            webView.frame = content
        }
        bubble.needsDisplay = true
        bubble.isHidden = false
        if appearing { EditorMotion.reveal(bubble, offset: 3) }
    }

    private func observeViewport(_ editor: NSTextView) {
        guard let clip = editor.enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.position() }
            })
        }
    }
}
