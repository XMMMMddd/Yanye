import AppKit
import PDFKit
import SwiftUI

struct PDFPaper: NSViewRepresentable {
    @ObservedObject var model: Workspace

    func makeNSView(context: Context) -> PaperView {
        let view = PaperView()
        view.workspace = model
        view.backgroundColor = PaperPalette.desk
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        view.minScaleFactor = 0.2
        view.maxScaleFactor = 4
        view.setAccessibilityLabel("PDF 预览")
        view.setAccessibilityHelp("双击 PDF 正文跳转到源稿。按住 Option 并滚动可缩放。")
        model.preview = view
        return view
    }

    func updateNSView(_ view: PaperView, context: Context) {
        guard view.loadedPreviewRevision != model.pdfRevision else { return }
        view.loadedPreviewRevision = model.pdfRevision
        view.load(model.pdfData)
    }
}

final class PaperView: PDFView {
    weak var workspace: Workspace?
    var loadedPreviewRevision: UInt64?
    private var loadedData: Data?
    private var fitsWidth = true
    private var previewMonitor: Any?
    private var zoomScrollGesture = false
    private var observers: [NSObjectProtocol] = []
    private weak var observedClipView: NSClipView?
    private var clipObserver: NSObjectProtocol?
    private var stateReportPending = false
    private var navigationPage: (page: PDFPage, scrollY: CGFloat)?
    private var highlights: [(PDFPage, PDFAnnotation)] = []
    private var syncPageText: [Int: PDFSyncText.PageText] = [:]
    private var highlightTask: Task<Void, Never>?
    private var paneLayoutAnchor: (page: PDFPage, point: NSPoint, horizontalOffset: CGFloat)?
    private var changingPaneLayout = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        backgroundColor = PaperPalette.desk
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard window != nil else { return }
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportState() }
            })
        }
        observeScrollIfNeeded()
        previewMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, let workspace = self.workspace, workspace.showingPreview,
                  event.window === self.window else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            guard self.visibleRect.contains(point) else { return event }
            if event.type == .scrollWheel {
                self.paneLayoutAnchor = nil
                return self.handleScrollZoom(event, at: point) ? nil : event
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let reverseClick = modifiers == .command || (modifiers.isEmpty && event.clickCount == 2)
            guard reverseClick, let page = self.page(for: point, nearest: false) else { return event }
            self.syncToSource(at: self.convert(point, to: page), on: page)
            return nil
        }
        reportState()
    }

    func syncToSource(at coordinate: CGPoint, on page: PDFPage) {
        guard let workspace, loadedPreviewRevision == workspace.pdfRevision, let document else { return }
        let bounds = page.bounds(for: .mediaBox)
        let index = document.index(for: page)
        let query = searchableText(at: index, in: document).flatMap {
            PDFSyncText.ReverseQuery(page: $0, clickedAt: coordinate, on: page,
                previous: searchableText(at: index - 1, in: document), next: searchableText(at: index + 1, in: document))
        }
        workspace.syncToSource(Typesetter.PDFLocation(page: index + 1,
            x: coordinate.x - bounds.minX, y: bounds.maxY - coordinate.y), text: query)
    }

    override func layout() {
        super.layout()
        if let scroll = documentView?.enclosingScrollView {
            scroll.autohidesScrollers = true
        }
        observeScrollIfNeeded()
        if fitsWidth && !changingPaneLayout { applyWidth() }
        reportState()
    }

    func load(_ data: Data?) {
        guard loadedData != data else {
            reportState()
            return
        }
        let previousPage = activePage()
        let index = activePageIndex() ?? 0
        let destination = currentDestination
        let previousScale = scaleFactor
        paneLayoutAnchor = nil
        navigationPage = nil
        clearHighlight()
        syncPageText.removeAll()
        loadedData = data
        document = data.flatMap(PDFDocument.init(data:))
        observeScrollIfNeeded()
        guard let document, document.pageCount > 0 else {
            reportState()
            return
        }
        if fitsWidth { applyWidth() } else { scaleFactor = previousScale }
        layoutSubtreeIfNeeded()
        if let page = document.page(at: min(index, document.pageCount - 1)) {
            if let destination, destination.page === previousPage, index < document.pageCount {
                go(to: PDFDestination(page: page, at: destination.point))
            } else {
                let bounds = page.bounds(for: displayBox)
                go(to: PDFDestination(page: page, at: NSPoint(x: bounds.minX, y: bounds.maxY)))
            }
            rememberNavigation(to: page)
        }
        reportState()
    }

    func fitWidth() {
        paneLayoutAnchor = nil
        fitsWidth = true
        applyWidth()
    }

    func changeZoom(increase: Bool) {
        paneLayoutAnchor = nil
        fitsWidth = false
        if increase { zoomIn(nil) } else { zoomOut(nil) }
    }

    func beginPaneLayout() {
        guard !changingPaneLayout else { return }
        changingPaneLayout = true
        guard let page = activePage(), let clip = documentView?.enclosingScrollView?.contentView else { return }
        let top = NSPoint(x: clip.bounds.midX, y: clip.isFlipped ? clip.bounds.minY : clip.bounds.maxY)
        paneLayoutAnchor = (page, convert(convert(top, from: clip), to: page), clip.bounds.minX)
    }

    func endPaneLayout() {
        guard changingPaneLayout else { return }
        updatePaneLayout()
        changingPaneLayout = false
        paneLayoutAnchor = nil
        reportState()
    }

    func updatePaneLayout() {
        guard changingPaneLayout, !isHiddenOrHasHiddenAncestor else { return }
        let anchor = paneLayoutAnchor
        if fitsWidth { applyWidth(for: anchor?.page) }
        guard let anchor, anchor.page.document === document,
              let scroll = documentView?.enclosingScrollView else { return }
        let clip = scroll.contentView
        let top = clip.convert(convert(anchor.point, from: anchor.page), from: self)
        var target = clip.bounds
        target.origin.y = top.y - (clip.isFlipped ? 0 : target.height)
        if !fitsWidth { target.origin.x = anchor.horizontalOffset }
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
        navigationPage = (anchor.page, clip.bounds.minY)
    }

    override func goToNextPage(_ sender: Any?) {
        paneLayoutAnchor = nil
        guard let document, document.pageCount > 0 else { return }
        let index = activePageIndex() ?? 0
        let next = min(document.pageCount - 1, index + 1)
        if let page = document.page(at: next) {
            go(to: page)
            rememberNavigation(to: page)
        }
    }

    override func goToPreviousPage(_ sender: Any?) {
        paneLayoutAnchor = nil
        guard let document, document.pageCount > 0 else { return }
        let index = activePageIndex() ?? 0
        let previous = max(0, index - 1)
        if let page = document.page(at: previous) {
            go(to: page)
            rememberNavigation(to: page)
        }
    }

    func handleScrollZoom(_ event: NSEvent, at point: NSPoint) -> Bool {
        if !event.momentumPhase.isEmpty {
            let handled = zoomScrollGesture
            if event.momentumPhase.contains(.ended) { zoomScrollGesture = false }
            return handled
        }
        if event.phase.isEmpty || event.phase.contains(.began) { zoomScrollGesture = false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .option else { return false }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return zoomScrollGesture }
        guard let page = page(for: point, nearest: true) else { return false }
        zoomScrollGesture = !event.phase.isEmpty

        let steps = event.hasPreciseScrollingDeltas ? delta / 30 : delta
        let next = min(maxScaleFactor, max(minScaleFactor, scaleFactor * pow(1.15, steps)))
        guard next != scaleFactor else { return true }
        paneLayoutAnchor = nil
        let anchor = convert(point, to: page)
        fitsWidth = false
        scaleFactor = next
        layoutSubtreeIfNeeded()
        if let scroll = documentView?.enclosingScrollView {
            let clip = scroll.contentView
            let cursor = clip.convert(point, from: self)
            let moved = clip.convert(convert(anchor, from: page), from: self)
            var viewport = clip.bounds
            viewport.origin.x += moved.x - cursor.x
            viewport.origin.y += moved.y - cursor.y
            clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
            scroll.reflectScrolledClipView(clip)
        }
        return true
    }

    func locate(_ matches: [Typesetter.ForwardMatch], text: PDFSyncText?, displayMath: Bool = false) -> Bool {
        paneLayoutAnchor = nil
        guard let document else { return false }
        clearHighlight()
        let byPage = Dictionary(grouping: matches, by: { $0.location.page - 1 })
        guard let first = matches.first, let initialPage = document.page(at: first.location.page - 1) else { return false }
        let initialBox = first.rect(on: initialPage, displayBox: displayBox)

        let target: (page: PDFPage, rects: [CGRect])
        if let text, let located = locateText(text, in: document, near: byPage) {
            target = located
        } else if displayMath || (byPage.count == 1 && matches.allSatisfy({
            initialBox.insetBy(dx: -3, dy: -3).intersects($0.rect(on: initialPage, displayBox: displayBox))
        })) {
            guard !initialBox.isEmpty else { return false }
            target = (initialPage, [initialBox])
        } else {
            return false
        }

        let (page, rects) = target
        guard let rect = rects.first else { return false }
        for box in rects {
            let marker = PDFAnnotation(bounds: box, forType: .square, withProperties: nil)
            marker.color = PaperPalette.accent.withAlphaComponent(0.85)
            marker.interiorColor = PaperPalette.accent.withAlphaComponent(0.24)
            let border = PDFBorder()
            border.lineWidth = 0.75
            marker.border = border
            page.addAnnotation(marker)
            highlights.append((page, marker))
        }
        let horizontalOffset = documentView?.enclosingScrollView?.contentView.bounds.minX
        go(to: rect, on: page)
        layoutSubtreeIfNeeded()
        if let paper = documentView, let scroll = paper.enclosingScrollView {
            let clip = scroll.contentView
            let center = clip.convert(convert(NSPoint(x: rect.midX, y: rect.midY), from: page), from: self)
            var visible = clip.bounds
            // PDFKit reveals the target on both axes. Keep the reader's horizontal pan.
            visible.origin.x = horizontalOffset ?? visible.origin.x
            visible.origin.y = center.y - visible.height / 2
            clip.scroll(to: clip.constrainBoundsRect(visible).origin)
            scroll.reflectScrolledClipView(clip)
            scroll.flashScrollers()
        }
        rememberNavigation(to: page)
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.clearHighlight() }
        }
        return true
    }

    private func locateText(_ query: PDFSyncText, in document: PDFDocument,
                            near hints: [Int: [Typesetter.ForwardMatch]]) -> (PDFPage, [CGRect])? {
        let pages = Set(hints.keys.flatMap { [$0 - 1, $0, $0 + 1] })
        var ranked: [(page: PDFPage, range: NSRange, rects: [CGRect], score: Int)] = []
        for index in pages.sorted() where (0..<document.pageCount).contains(index) {
            guard let page = document.page(at: index), let pageText = searchableText(at: index, in: document) else { continue }
            let boxes = (hints[index] ?? []).map { $0.rect(on: page, displayBox: displayBox).insetBy(dx: -3, dy: -3) }
            let matches = Dictionary(grouping: query.matches(on: pageText,
                previous: searchableText(at: index - 1, in: document),
                next: searchableText(at: index + 1, in: document)), by: \.range)
            for (range, alternatives) in matches {
                guard let score = alternatives.map(\.score).max(),
                      score >= (boxes.isEmpty ? 12 : 2),
                      let selection = page.selection(for: range) else { continue }
                let rects = selection.selectionsByLine().compactMap { lineSelection -> CGRect? in
                    let raw = Self.lineBounds(lineSelection, on: page, text: pageText.text)
                    guard !raw.isEmpty else { return nil }
                    let target = lineSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return Self.tightenedRect(raw, matching: target, on: page, hints: boxes)
                }
                guard !rects.isEmpty else { continue }
                let withinHint = rects.contains { rect in
                    boxes.contains { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) }
                }
                // Geometry breaks close ties. A match away from the hinted line needs supporting text.
                guard withinHint || score >= (boxes.isEmpty ? 12 : 7) else { continue }
                let rankedScore = score + (withinHint ? 2 : boxes.isEmpty ? -4 : 0)
                ranked.append((page, range, rects, rankedScore))
            }
        }
        ranked.sort { $0.score > $1.score }
        guard let best = ranked.first else { return nil }
        if ranked.dropFirst().contains(where: { item in
            guard best.score - item.score < 2 else { return false }
            return item.page !== best.page || NSIntersectionRange(item.range, best.range).length == 0
        }) {
            return nil
        }
        return (best.page, best.rects.map { $0.insetBy(dx: -2, dy: -1) })
    }

    private static func lineBounds(_ selection: PDFSelection, on page: PDFPage, text: NSString) -> CGRect {
        let bounds = selection.bounds(for: page)
        guard bounds.width > bounds.height * 2, selection.numberOfTextRanges(on: page) == 1 else { return bounds }
        let range = selection.range(at: 0, on: page)
        guard range.location != NSNotFound, NSMaxRange(range) <= text.length else { return bounds }
        let last = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
                                         options: .backwards, range: range).location
        guard last != NSNotFound, last > 0 else { return bounds }
        let glyph = text.rangeOfComposedCharacterSequence(at: last)
        guard glyph.location > 0, let tail = page.selection(for: glyph) else { return bounds }
        let trailing = tail.bounds(for: page)
        guard trailing.width > trailing.height * 2 else { return bounds }

        // PDFKit can extend the final glyph to a margin line number drawn after the body text.
        // Recover the glyph's origin from the preceding character and use its font's advance.
        let priorRange = text.rangeOfComposedCharacterSequence(at: glyph.location - 1)
        guard let previous = page.selection(for: priorRange)?.bounds(for: page),
              !previous.isEmpty, previous.width <= previous.height * 2,
              abs(previous.midY - trailing.midY) < trailing.height / 4 else { return bounds }
        let origin = previous.maxX
        guard min(abs(origin - trailing.minX), abs(origin - trailing.maxX)) <= 1,
              let advance = tail.attributedString?.size().width, advance > 0,
              advance <= trailing.height else { return bounds }
        let corrected = CGRect(x: origin, y: trailing.minY, width: advance, height: trailing.height)
        guard glyph.location > range.location else { return corrected }
        let prefix = NSRange(location: range.location, length: glyph.location - range.location)
        return page.selection(for: prefix)?.bounds(for: page).union(corrected) ?? corrected
    }

    private static func tightenedRect(_ rect: CGRect, matching target: String,
                                      on page: PDFPage, hints: [CGRect]) -> CGRect {
        let hintHeight = hints.lazy.map { max(0, $0.height - 6) }.filter { $0 > 4 && $0 < 24 }.min() ?? 13
        let expectedHeight = max(16, hintHeight * 1.45)
        guard rect.height > expectedHeight, rect.width > 2, !target.isEmpty else { return rect }

        let minX = rect.minX + min(1, rect.width * 0.25)
        let maxX = rect.maxX - min(1, rect.width * 0.25)
        func matchesTarget(atY y: CGFloat) -> Bool {
            guard let text = page.selection(from: CGPoint(x: minX, y: y), to: CGPoint(x: maxX, y: y))?
                .string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                return false
            }
            return text == target || target.contains(text) || text.contains(target)
        }

        for hint in hints where hint.height > 4 && hint.height < 28
            && hint.minX <= rect.maxX && hint.maxX >= rect.minX
            && hint.minY >= rect.minY - 2 && hint.maxY <= rect.maxY + 2 {
            if matchesTarget(atY: hint.midY) {
                let low = max(rect.minY, hint.minY - 1)
                let high = min(rect.maxY, max(hint.maxY + 1, low + 13))
                return CGRect(x: rect.minX, y: low, width: rect.width, height: high - low)
            }
        }

        let step = max(1.0, rect.height / 40)
        var hitMinY: CGFloat?
        var hitMaxY: CGFloat?
        var y = rect.minY + 0.5
        while y < rect.maxY {
            if matchesTarget(atY: y) {
                hitMinY = hitMinY.map { min($0, y) } ?? y
                hitMaxY = hitMaxY.map { max($0, y) } ?? y
            }
            y += step
        }
        guard let low = hitMinY, let high = hitMaxY else { return rect }
        let bandMin = max(rect.minY, low - 1)
        let bandMax = min(rect.maxY, high + 1)
        let band = CGRect(x: rect.minX, y: bandMin, width: rect.width, height: bandMax - bandMin)
        guard band.height > expectedHeight else { return band }

        // PDFKit can merge blank interline space into a line near tall math. Anchor on the tight edge.
        let trimTop = rect.maxY - band.maxY
        let trimBottom = band.minY - rect.minY
        let clampedHeight = min(band.height, max(13.5, hintHeight * 1.25))
        if trimBottom > trimTop + 3 {
            return CGRect(x: band.minX, y: band.maxY - clampedHeight, width: band.width, height: clampedHeight)
        }
        if trimTop > trimBottom + 3 {
            return CGRect(x: band.minX, y: band.minY, width: band.width, height: clampedHeight)
        }
        return band
    }

    private func searchableText(at index: Int, in document: PDFDocument) -> PDFSyncText.PageText? {
        if let cached = syncPageText[index] { return cached }
        guard (0..<document.pageCount).contains(index), let text = document.page(at: index)?.string else { return nil }
        let pageText = PDFSyncText.PageText(text)
        syncPageText[index] = pageText
        return pageText
    }

    private func applyWidth(for anchoredPage: PDFPage? = nil) {
        guard let page = anchoredPage ?? activePage() ?? document?.page(at: 0), bounds.width > 80 else { return }
        let width = page.bounds(for: displayBox).width
        guard width > 0 else { return }
        var padding: CGFloat = 57
        if let scroll = documentView?.enclosingScrollView,
           scroll.scrollerStyle == .legacy,
           let scroller = scroll.verticalScroller,
           !scroller.isHidden {
            padding += scroller.frame.width
        }
        let scale = min(maxScaleFactor, max(minScaleFactor, (bounds.width - padding) / width))
        let changed = abs(scaleFactor - scale) > 0.004
        if changed {
            scaleFactor = scale
            layoutSubtreeIfNeeded()
        }
        if let doc = documentView, let scroll = doc.enclosingScrollView {
            let clip = scroll.contentView
            let centeredX = (doc.frame.width - clip.bounds.width) / 2
            if abs(clip.bounds.origin.x - centeredX) > 1 {
                var next = clip.bounds
                next.origin.x = centeredX
                clip.scroll(to: clip.constrainBoundsRect(next).origin)
                scroll.reflectScrolledClipView(clip)
            }
        }
    }

    private func activePage() -> PDFPage? {
        guard let document else { return nil }
        let viewBounds = bounds
        if !viewBounds.isEmpty {
            if let navigationPage,
               viewBounds.intersects(convert(navigationPage.page.bounds(for: displayBox), from: navigationPage.page)) {
                return navigationPage.page
            }
            let center = NSPoint(x: viewBounds.midX, y: viewBounds.midY)
            var best: (page: PDFPage, area: CGFloat, distance: CGFloat)?
            for page in visiblePages {
                let frame = convert(page.bounds(for: displayBox), from: page)
                let visible = frame.intersection(viewBounds)
                guard !visible.isNull, visible.width > 0, visible.height > 0 else { continue }
                let area = visible.width * visible.height
                let distance = abs(frame.midY - center.y)
                if let current = best {
                    if area > current.area + 1 || (abs(area - current.area) <= 1 && distance < current.distance) {
                        best = (page, area, distance)
                    }
                } else {
                    best = (page, area, distance)
                }
            }
            if let best { return best.page }
            if let centerPage = page(for: center, nearest: true) {
                return centerPage
            }
        }
        return currentPage ?? document.page(at: 0)
    }

    private func activePageIndex() -> Int? {
        guard let document, let page = activePage() else { return nil }
        let index = document.index(for: page)
        return (0..<document.pageCount).contains(index) ? index : nil
    }

    private func rememberNavigation(to page: PDFPage) {
        layoutSubtreeIfNeeded()
        if let clip = documentView?.enclosingScrollView?.contentView {
            // At low zoom PDFKit can select another visible page without scrolling.
            navigationPage = (page, clip.bounds.minY)
        }
        reportState()
    }

    private func observeScrollIfNeeded() {
        guard window != nil,
              let clip = documentView?.enclosingScrollView?.contentView else { return }
        guard observedClipView !== clip else { return }
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        clip.postsBoundsChangedNotifications = true
        observedClipView = clip
        clipObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clip,
            queue: .main
        ) { [weak self, weak clip] _ in
            MainActor.assumeIsolated {
                guard let self, let clip else { return }
                if let navigationPage = self.navigationPage, navigationPage.scrollY != clip.bounds.minY {
                    self.navigationPage = nil
                }
                self.reportState()
            }
        }
    }

    private func reportState() {
        guard !stateReportPending, !changingPaneLayout else { return }
        stateReportPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stateReportPending = false
            guard !self.changingPaneLayout, let model = self.workspace, model.preview === self,
                  self.loadedPreviewRevision == model.pdfRevision else { return }
            let count = self.document?.pageCount ?? 0
            model.updatePDFViewport(.init(
                page: count > 0 ? (self.activePageIndex() ?? 0) + 1 : 0,
                pageCount: count,
                zoom: Int((self.scaleFactor * 100).rounded())
            ))
        }
    }

    private func clearHighlight() {
        highlightTask?.cancel()
        for (page, marker) in highlights { page.removeAnnotation(marker) }
        highlights.removeAll()
    }

    private func stopObserving() {
        if let previewMonitor { NSEvent.removeMonitor(previewMonitor) }
        previewMonitor = nil
        zoomScrollGesture = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        clipObserver = nil
        observedClipView = nil
    }
}
