import AppKit

@MainActor
final class EditorMath {
    weak var editor: ManuscriptTextView?
    weak var model: Workspace?
    let preview: MathPreview
    let inline: InlineMath
    private let projection: InlineFormulaProjection
    private var cached: (generation: UInt64, source: String?, map: TeXMathMap)?
    private var deferredRefreshTask: Task<Void, Never>?
    private var backgroundMapTask: Task<Void, Never>?
    private var backgroundMapGeneration: UInt64?
    private var isReloading = false
    var onBackgroundMapReady: (() -> Void)?

    init(editor: ManuscriptTextView, model: Workspace) {
        self.editor = editor
        self.model = model
        preview = MathPreview(editor: editor)
        inline = InlineMath(editor: editor)
        projection = InlineFormulaProjection(editor: editor)
        projection.onRender = { [weak self] in self?.refreshPreview() }
    }

    private var isTeXBuffer: Bool {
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
        backgroundMapGeneration = nil
        hidePreview()
        if !preservingBlockViews { inline.clear() }
    }

    func installReloadedMap(_ map: TeXMathMap, in editor: ManuscriptTextView) {
        cached = (editor.textGeneration, nil, map)
    }

    func finishReload() {
        isReloading = false
        refreshPreview()
    }

    private struct RecentExpansion {
        let range: NSRange
        let raw: String
        let expanded: String
    }

    private var recent: RecentExpansion?

    func expandTyped(_ value: String, at selection: NSRange) -> Bool {
        let previous = recent
        recent = nil
        guard isTeXBuffer, let editor, let assistance = editor.assistance, value.count == 1 else { return false }
        let input = editor.string as NSString
        let context = map(for: editor.string)
        let cursor = selection.location
        guard !context.isIgnored(at: cursor), !context.isIgnored(at: NSMaxRange(selection)) else { return false }
        let scope = context.snippetScope(at: cursor)
        let store = MathSnippetStore.shared
        let replacesPadding = assistance.isInSnippet && selection.length == 1 && cursor > 0
            && NSMaxRange(selection) < input.length
            && input.substring(with: NSRange(location: cursor - 1, length: 3)) == "$ $"

        if let previous, selection.length == 0, NSMaxRange(previous.range) == cursor,
           input.substring(with: previous.range) == previous.expanded {
            let raw = previous.raw + value
            let updated = input.replacingCharacters(in: previous.range, with: raw) as NSString
            let end = previous.range.location + (raw as NSString).length
            if let match = store.expansion(in: updated, selection: NSRange(location: end, length: 0),
                                           key: value, scope: scope, longerThan: (previous.raw as NSString).length),
               match.expansion.range.location == previous.range.location {
                assistance.insertSnippet(match.expansion.snippet, replacing: previous.range)
                rememberPrefix(of: match.rule, raw: raw, snippet: match.expansion.snippet,
                               at: previous.range.location, scope: scope)
                return true
            }
            if canContinue(raw, scope: scope) {
                let expanded = previous.expanded + value
                recent = RecentExpansion(range: NSRange(location: previous.range.location, length: (expanded as NSString).length),
                                         raw: raw, expanded: expanded)
                return false
            }
        }

        if selection.length > 0, !replacesPadding {
            guard context.snippetScope(at: NSMaxRange(selection)).mode == scope.mode,
                  let match = store.expansion(in: input, selection: selection, key: value, scope: scope) else { return false }
            assistance.insertSnippet(match.expansion.snippet, replacing: selection)
            return true
        }

        let updated = input.replacingCharacters(in: selection, with: value) as NSString
        let end = cursor + (value as NSString).length
        guard let match = store.expansion(in: updated, selection: NSRange(location: end, length: 0),
                                          key: value, scope: scope),
              match.expansion.range.location <= cursor else { return false }
        let range = NSRange(location: match.expansion.range.location,
                            length: NSMaxRange(selection) - match.expansion.range.location)
        let snippet = match.expansion.snippet
        assistance.insertSnippet(snippet, replacing: range)
        rememberPrefix(of: match.rule, raw: match.rule.trigger, snippet: snippet, at: range.location, scope: scope)
        return true
    }

    private func rememberPrefix(of rule: MathSnippetRule, raw: String, snippet: TeXSnippet, at location: Int, scope: SnippetScope) {
        guard !rule.regex, snippet.groups.isEmpty, canContinue(raw, scope: scope) else { return }
        recent = RecentExpansion(range: NSRange(location: location, length: (snippet.text as NSString).length),
                                 raw: raw, expanded: snippet.text)
    }

    private func canContinue(_ raw: String, scope: SnippetScope) -> Bool {
        MathSnippetStore.shared.compiled.contains {
            !$0.rule.regex && !$0.rule.visual && $0.rule.activation == .automatic &&
                $0.rule.trigger != raw && $0.rule.trigger.hasPrefix(raw) && $0.permits(scope)
        }
    }

    func expandOnTab(allowFraction: Bool) -> Bool {
        recent = nil
        guard isTeXBuffer, let editor, let assistance = editor.assistance, !editor.hasMarkedText(),
              editor.selectedRange().length == 0 else { return false }
        let context = map(for: editor.string)
        let cursor = editor.selectedRange().location
        guard !context.isIgnored(at: cursor) else { return false }
        let scope = context.snippetScope(at: cursor)
        if let match = MathSnippetStore.shared.expansion(in: editor.string as NSString, selection: editor.selectedRange(),
                                                        key: nil, scope: scope) {
            assistance.insertSnippet(match.expansion.snippet, replacing: match.expansion.range)
            return true
        }
        guard allowFraction, scope.mode != .text, let region = context.region(at: cursor),
              let expansion = MathInput.expandFraction(in: editor.string as NSString, math: region, cursor: cursor) else { return false }
        assistance.insertSnippet(expansion.template, replacing: expansion.range)
        return true
    }

    func breakSnippetSequence() {
        recent = nil
    }

    func deleteEmptyMath() -> Bool {
        guard isTeXBuffer, let editor, editor.isEditable, !editor.hasMarkedText(),
              editor.selectedRanges.count == 1,
              let range = map(for: editor.string).emptyMathRange(containing: editor.selectedRange(),
                                                                in: editor.string as NSString) else { return false }
        recent = nil
        editor.assistance?.reset()
        editor.replace(range, with: "", caretOffset: 0)
        return true
    }

    func insertAlignmentKey(newLine: Bool, nextTabStop: Int? = nil) -> Bool {
        guard isTeXBuffer, let editor, !editor.hasMarkedText() else { return false }
        let selection = editor.selectedRange()
        guard selection.length == 0 else { return false }
        let context = map(for: editor.string)
        guard !context.isIgnored(at: selection.location),
              let region = context.alignment(at: selection.location),
              nextTabStop.map({ $0 > NSMaxRange(region.body) }) ?? true,
              let edit = MathInput.alignmentEdit(in: editor.string as NSString, code: context.code,
                  region: region, cursor: selection.location, newLine: newLine) else { return false }
        switch edit {
        case .insert(let text, let offset):
            editor.replace(NSRange(location: offset, length: 0), with: text, caretOffset: (text as NSString).length)
        case .move(let offset):
            editor.setSelectedRange(NSRange(location: offset, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
        }
        return true
    }

    func tabOut() -> Bool {
        guard isTeXBuffer, let editor, !editor.hasMarkedText(), editor.selectedRange().length == 0 else { return false }
        let context = map(for: editor.string)
        let cursor = editor.selectedRange().location
        guard !context.isIgnored(at: cursor), let region = context.region(at: cursor),
              let target = MathInput.tabOut(in: context.code, region: region, cursor: cursor) else { return false }
        editor.setSelectedRange(NSRange(location: target, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        return true
    }

    func scheduleRefreshPreview() {
        guard let editor else { return }
        deferredRefreshTask?.cancel()
        deferredRefreshTask = nil
        if (editor.textStorage?.length ?? 0) <= 40_000 {
            refreshPreview()
            return
        }
        deferredRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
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
        if let editor, (editor.textStorage?.length ?? 0) > 40_000 {
            if let cached, cached.generation == editor.textGeneration { return cached.map }
            scheduleBackgroundMap(for: editor)
            return nil
        }
        return map(for: source)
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
            self.inline.update(context, macros: macros)
        }
        refreshPreview()
    }

    func detachPreviews() {
        deferredRefreshTask?.cancel()
        deferredRefreshTask = nil
        backgroundMapTask?.cancel()
        backgroundMapTask = nil
        backgroundMapGeneration = nil
        hidePreview()
        inline.detach()
        if let editor { editor.folding.setInlineFormulas([], in: editor) }
    }

    private func currentMapIfReady(for editor: ManuscriptTextView) -> TeXMathMap? {
        let generation = editor.textGeneration
        if let cached, cached.generation == generation { return cached.map }
        guard (editor.textStorage?.length ?? 0) <= 40_000 else { return nil }
        return currentMap(for: editor)
    }

    private func scheduleBackgroundMap(for editor: ManuscriptTextView) {
        let generation = editor.textGeneration
        if cached?.generation == generation { return }
        if backgroundMapTask != nil, backgroundMapGeneration == generation { return }
        backgroundMapTask?.cancel()
        backgroundMapGeneration = generation
        let source = editor.string
        backgroundMapTask = Task { [weak self, weak editor] in
            let parsed = await Task.detached(priority: .utility) {
                TeXMathMap(source)
            }.value
            guard !Task.isCancelled, let self, let editor,
                  editor.textGeneration == generation else { return }
            self.backgroundMapTask = nil
            self.backgroundMapGeneration = nil
            self.cached = (generation, source, parsed)
            self.onBackgroundMapReady?()
            self.refreshPreview()
        }
    }

    private func currentMap(for editor: ManuscriptTextView) -> TeXMathMap {
        let generation = editor.textGeneration
        if let cached, cached.generation == generation { return cached.map }
        let source = editor.string
        let map = TeXMathMap(source)
        cached = (generation, source, map)
        return map
    }

    private func map(for source: String) -> TeXMathMap {
        let generation = editor?.textGeneration ?? 0
        if let cached {
            if editor != nil, cached.generation == generation { return cached.map }
            if editor == nil, cached.source == source { return cached.map }
        }
        let map = TeXMathMap(source)
        cached = (generation, source, map)
        return map
    }
}
