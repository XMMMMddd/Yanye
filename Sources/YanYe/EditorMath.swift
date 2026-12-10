import AppKit

@MainActor
final class EditorMath {
    weak var editor: ManuscriptTextView?
    weak var model: Workspace?
    let preview: MathPreview
    let inline: InlineMath
    private let projection: InlineFormulaProjection
    private let citationProjection: InlineCitationProjection
    private let symbolProjection: InlineSymbolProjection
    private var cached: (generation: UInt64, map: TeXMathMap)?
    private var deferredRefreshTask: Task<Void, Never>?
    private var backgroundMapTask: Task<Void, Never>?
    private var isReloading = false
    var onBackgroundMapReady: (() -> Void)?

    init(editor: ManuscriptTextView, model: Workspace) {
        self.editor = editor
        self.model = model
        preview = MathPreview(editor: editor)
        inline = InlineMath(editor: editor)
        projection = InlineFormulaProjection(editor: editor)
        citationProjection = InlineCitationProjection(editor: editor)
        symbolProjection = InlineSymbolProjection(editor: editor)
        projection.onRender = { [weak self] in self?.refreshPreview() }
    }

    var isTeXBuffer: Bool {
        model?.active.map(Self.supportsPreview) ?? true
    }

    nonisolated static func supportsPreview(for file: URL) -> Bool {
        ["tex", "sty", "cls"].contains(file.pathExtension.lowercased())
    }

    func beginReload(preservingBlockViews: Bool) {
        isReloading = true
        deferredRefreshTask?.cancel()
        deferredRefreshTask = nil
        backgroundMapTask?.cancel()
        backgroundMapTask = nil
        hidePreview()
        if !preservingBlockViews { inline.clear() }
    }

    func installReloadedMap(_ map: TeXMathMap, in editor: ManuscriptTextView) {
        cached = (editor.textGeneration, map)
    }

    func finishReload() {
        isReloading = false
        refreshPreview()
    }

    func scheduleRefreshPreview() {
        guard let editor else { return }
        if (editor.textStorage?.length ?? 0) <= 40_000 {
            refreshPreview()
            return
        }
        guard deferredRefreshTask == nil, backgroundMapTask == nil else { return }
        deferredRefreshTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.deferredRefreshTask = nil
            self.refreshPreview()
        }
    }

    func refreshPreview() {
        guard !isReloading else { return }
        deferredRefreshTask?.cancel()
        deferredRefreshTask = nil
        guard let editor, let window = editor.window, !editor.hasMarkedText(),
              isTeXBuffer else {
            preview.hide()
            return
        }
        guard let context = currentMapIfReady(for: editor) else {
            scheduleBackgroundMap(for: editor)
            return
        }
        let selection = editor.selectedRange()
        let definitions = model?.previewMacroDefinitions() ?? [:]
        let macros = context.regions.isEmpty ? [:] : definitions.mapValues(\.replacement)
        projection.update(context, definitions: definitions)
        citationProjection.update(context, enabled: SourceTypography.shared.foldsCitations)
        symbolProjection.update(context, enabled: SourceTypography.shared.rendersProseSymbols)
        inline.update(context, macros: macros)
        guard window.firstResponder === editor, !context.isIgnored(at: selection.location) else {
            preview.hide()
            return
        }
        if let region = context.region(at: selection.location, includingOpener: true), region.closing != nil,
           InlineMath.standaloneRange(region, in: context.code) == nil,
           NSMaxRange(selection) <= NSMaxRange(region.body) {
            let formula = region.expression(in: context.code).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formula.isEmpty, formula.utf16.count <= 12_000 else {
                preview.hide()
                return
            }
            let opening = !region.isDisplay || region.delimiter.hasPrefix("\\begin") ? region.opening.location : nil
            preview.show(PreviewFormula(formula, definitions: macros), display: region.isDisplay, opening: opening)
            return
        }
        if let item = projection.macroItem(at: selection, in: context, definitions: definitions) {
            preview.show(item.formula, display: false, opening: item.range.location)
            return
        }
        preview.hide()
    }

    func hidePreview() {
        preview.hide()
    }

    func syncContext(for source: String) -> TeXMathMap? {
        guard isTeXBuffer else { return nil }
        // Navigation can ask for the newly activated buffer before the view finishes loading it.
        guard let editor, editor.string == source else {
            return source.utf16.count <= 40_000 ? TeXMathMap(source) : nil
        }
        guard let map = currentMapIfReady(for: editor) else {
            scheduleBackgroundMap(for: editor)
            return nil
        }
        return map
    }

    func attachPreviews() {
        inline.attach { [weak self] in
            guard let self, !self.isReloading, let editor = self.editor, self.isTeXBuffer else { return }
            guard let context = self.currentMapIfReady(for: editor) else {
                self.scheduleBackgroundMap(for: editor)
                return
            }
            let definitions = self.model?.previewMacroDefinitions() ?? [:]
            let macros = context.regions.isEmpty ? [:] : definitions.mapValues(\.replacement)
            self.projection.update(context, definitions: definitions)
            self.citationProjection.update(context, enabled: SourceTypography.shared.foldsCitations)
            self.symbolProjection.update(context, enabled: SourceTypography.shared.rendersProseSymbols)
            self.inline.update(context, macros: macros)
        }
        refreshPreview()
    }

    func detachPreviews() {
        deferredRefreshTask?.cancel()
        deferredRefreshTask = nil
        backgroundMapTask?.cancel()
        backgroundMapTask = nil
        hidePreview()
        inline.detach()
        if let editor {
            editor.folding.setInlineFormulas([], in: editor)
            editor.folding.setInlineBadges([], in: editor)
            editor.folding.setInlineSymbols([], in: editor)
        }
    }

    private func currentMapIfReady(for editor: ManuscriptTextView) -> TeXMathMap? {
        let generation = editor.textGeneration
        if let cached, cached.generation == generation { return cached.map }
        guard (editor.textStorage?.length ?? 0) <= 40_000 else { return nil }
        return currentMap(for: editor)
    }

    private func scheduleBackgroundMap(for editor: ManuscriptTextView) {
        let generation = editor.textGeneration
        guard cached?.generation != generation, backgroundMapTask == nil else { return }
        let source = editor.string
        backgroundMapTask = Task { [weak self, weak editor] in
            let parsed = await Task.detached(priority: .utility) {
                TeXMathMap(source)
            }.value
            guard !Task.isCancelled, let self, let editor else { return }
            self.backgroundMapTask = nil
            guard editor.textGeneration == generation else {
                self.refreshPreview()
                return
            }
            self.cached = (generation, parsed)
            self.onBackgroundMapReady?()
            self.refreshPreview()
        }
    }

    func currentMap(for editor: ManuscriptTextView) -> TeXMathMap {
        let generation = editor.textGeneration
        if let cached, cached.generation == generation { return cached.map }
        let map = TeXMathMap(editor.string)
        cached = (generation, map)
        return map
    }
}
