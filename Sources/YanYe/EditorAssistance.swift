import AppKit

@MainActor
final class EditorAssistance {
    weak var editor: ManuscriptTextView?
    weak var model: Workspace?
    private let suggestionView = SuggestionsView()
    private let hint = NSPopover()
    private var viewportObservers: [NSObjectProtocol] = []
    private var result: TeXCompletion.Result?
    private var anchor: NSRange?
    private var suggestionsBelow: Bool?
    private var stops: [[NSRange]] = []
    private var stopIndex = 0
    private var mirrorEdit: (offset: Int, length: Int, text: String)?
    private var isInserting = false
    private var suppressed = false
    private var pending: Task<Void, Never>?

    init(editor: ManuscriptTextView, model: Workspace) {
        self.editor = editor
        self.model = model
        hint.behavior = .applicationDefined
        hint.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        suggestionView.accept = { [weak self] in self?.accept() }
    }

    var isSuggesting: Bool { suggestionView.viewIfLoaded?.superview != nil }
    var suggestionsFrame: NSRect? { isSuggesting ? suggestionView.view.frame : nil }
    var isInSnippet: Bool { !stops.isEmpty }
    var nextTabStop: Int? { stops.indices.contains(stopIndex + 1) ? stops[stopIndex + 1].first?.location : nil }

    func deferSuggestions() {
        guard !isInserting else { return }
        suppressed = false
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled, let self, !self.suppressed else { return }
            self.showSuggestions()
        }
    }

    func selectionChanged() {
        guard !isInserting, let editor else { return }
        if stops.indices.contains(stopIndex), let current = stops[stopIndex].first, !pendingEdit {
            let selection = editor.selectedRange()
            if selection.location < current.location || NSMaxRange(selection) > NSMaxRange(current) { stops = [] }
        }
        if let anchor, anchor != editor.selectedRange(), !pendingEdit {
            dismiss()
        }
    }

    private var pendingEdit = false
    func willEdit(_ range: NSRange, replacement: String?) {
        guard !isInserting else { return }
        pendingEdit = true
        mirrorEdit = nil
        guard let replacement, stops.indices.contains(stopIndex), let active = stops[stopIndex].first else { return }
        guard range.location >= active.location, NSMaxRange(range) <= NSMaxRange(active) else {
            stops = []
            return
        }
        if stops[stopIndex].count > 1 {
            mirrorEdit = (range.location - active.location, range.length, replacement)
        }
        adjustStops(changing: range, by: (replacement as NSString).length - range.length, occurrence: 0)
    }

    func didEdit() {
        guard !isInserting else { return }
        if let editor, let edit = mirrorEdit, stops.indices.contains(stopIndex) {
            let selection = editor.selectedRange()
            isInserting = true
            for occurrence in stops[stopIndex].indices.dropFirst().reversed() {
                let stop = stops[stopIndex][occurrence]
                guard edit.offset + edit.length <= stop.length else { continue }
                let range = NSRange(location: stop.location + edit.offset, length: edit.length)
                adjustStops(changing: range, by: (edit.text as NSString).length - edit.length, occurrence: occurrence)
                editor.insertText(edit.text, replacementRange: range)
            }
            editor.setSelectedRange(selection)
            isInserting = false
        }
        mirrorEdit = nil
        pendingEdit = false
        deferSuggestions()
    }

    private func adjustStops(changing range: NSRange, by delta: Int, occurrence: Int) {
        for group in stops.indices {
            for index in stops[group].indices {
                if group == stopIndex && index == occurrence {
                    stops[group][index].length += delta
                } else if stops[group][index].location >= NSMaxRange(range) {
                    stops[group][index].location += delta
                }
            }
        }
    }

    func reset() {
        dismiss()
        stops = []
        mirrorEdit = nil
        pendingEdit = false
    }

    func dismiss() {
        pending?.cancel()
        suppressed = true
        result = nil
        anchor = nil
        suggestionsBelow = nil
        if isSuggesting {
            suggestionView.view.removeFromSuperview()
            editor?.math?.preview.position()
        }
        for observer in viewportObservers { NotificationCenter.default.removeObserver(observer) }
        viewportObservers.removeAll()
        if hint.isShown { hint.close() }
    }

    func showSuggestions(manual: Bool = false) {
        guard let editor, let model, editor.window?.firstResponder === editor, !editor.hasMarkedText(),
              editor.selectedRange().length == 0, model.active?.pathExtension.lowercased() != "bib" else {
            dismiss()
            return
        }
        let selection = editor.selectedRange()
        let index = model.completionIndex()
        guard let result = TeXCompletion.suggestions(in: editor.string, cursor: selection.location, index: index),
              !result.suggestions.isEmpty else {
            dismiss()
            let source = editor.string as NSString
            if manual || (selection.location > 0 && [123, 91].contains(source.character(at: selection.location - 1))) {
                showHelp()
            }
            return
        }
        if !manual, !isSuggesting, result.suggestions.count == 1,
           (editor.string as NSString).substring(with: result.range) == result.suggestions[0].snippet {
            return
        }
        if hint.isShown { hint.close() }
        self.result = result
        anchor = selection
        let prefixRange = NSRange(location: result.range.location, length: selection.location - result.range.location)
        let prefix = (editor.string as NSString).substring(with: prefixRange)
        suggestionView.update(result.suggestions, prefix: prefix)
        let appearing = !isSuggesting
        if appearing {
            editor.addSubview(suggestionView.view, positioned: .above, relativeTo: nil)
            observeViewport(editor)
        }
        positionSuggestions()
        if appearing, isSuggesting {
            EditorMotion.reveal(suggestionView.view, offset: suggestionsBelow == true ? -4 : 4)
        }
    }

    private func observeViewport(_ editor: NSTextView) {
        guard let clip = editor.enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            viewportObservers.append(NotificationCenter.default.addObserver(forName: name, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positionSuggestions() }
            })
        }
    }

    private func positionSuggestions() {
        guard isSuggesting, let editor, let result,
              let caret = caretRect(editor) else { return }
        let viewport = editor.visibleRect.insetBy(dx: 5, dy: 5)
        guard editor.visibleRect.intersects(caret), viewport.width > 40 else {
            dismiss()
            return
        }
        let start = caretRect(editor, at: result.range.location) ?? caret
        let sameLine = start.minY < caret.maxY && start.maxY > caret.minY
        let x = sameLine ? start.minX : caret.minX
        let size = suggestionView.preferredContentSize
        let above = caret.minY - viewport.minY - 2
        let below = viewport.maxY - caret.maxY - 2
        let useBelow: Bool
        if let previous = suggestionsBelow,
           suggestionView.height(fitting: previous ? below : above) > 0 {
            useBelow = previous
        } else {
            useBelow = below >= size.height || below >= above
        }
        let height = suggestionView.height(fitting: useBelow ? below : above)
        guard height > 0 else {
            dismiss()
            return
        }
        suggestionsBelow = useBelow
        let width = min(size.width, viewport.width)
        suggestionView.view.frame = NSRect(
            x: min(max(x, viewport.minX), viewport.maxX - width),
            y: useBelow ? caret.maxY + 2 : caret.minY - height - 2,
            width: width, height: height
        ).integral
        suggestionView.revealSelection()
        editor.math?.preview.position()
    }

    func showHelp() {
        guard let editor, let model, !editor.hasMarkedText(), let rect = caretRect(editor) else { return }
        dismiss()
        let selection = editor.selectedRange()
        let cursor = selection.location
        let source = editor.string as NSString
        let index = model.completionIndex()
        if let issue = model.syntaxIssues.first(where: { $0.offset <= cursor && cursor <= $0.offset + $0.length }) {
            displayHint("语法提示", detail: issue.message, rect: rect, editor: editor)
            return
        }
        let line = source.lineRange(for: NSRange(location: cursor, length: 0))
        let tokens = try! NSRegularExpression(pattern: #"\\[A-Za-z@]+\*?"#)
        let identifier = tokens.matches(in: editor.string, range: line).first {
            $0.range.location <= cursor && NSMaxRange($0.range) >= cursor
        }.map { source.substring(with: $0.range) }
        if let information = TeXCompletion.signature(in: editor.string, cursor: cursor, index: index) ??
            identifier.flatMap({ TeXCompletion.help(for: $0, index: index) }) {
            displayHint(information.syntax, detail: information.detail, rect: rect, editor: editor)
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let editor, !editor.hasMarkedText(), let key = KeyStroke(event: event) else { return false }
        if key.key == "escape", key.modifiers == 0, isSuggesting || hint.isShown || isInSnippet {
            dismiss()
            stops = []
            return true
        }
        if isSuggesting, anchor != editor.selectedRange(), key.modifiers == 0,
           ["up", "down", "enter", "tab"].contains(key.key) {
            showSuggestions(manual: true)
        }
        if isSuggesting, key.modifiers == 0 {
            switch key.key {
            case "up": suggestionView.move(-1); return true
            case "down": suggestionView.move(1); return true
            case "enter", "tab": accept(); return true
            default: break
            }
        }
        if key == KeyStroke("tab") { return advanceStop(1) }
        if key == KeyStroke("shift+tab") { return advanceStop(-1) }
        return false
    }

    private func accept() {
        guard let editor, let result, let choice = suggestionView.selected,
              editor.selectedRange() == anchor else { dismiss(); return }
        insertSnippet(choice.snippet, replacing: result.range)
        let input = editor.string as NSString
        let position = editor.selectedRange().location
        if position > 0, input.character(at: position - 1) == 123 {
            let index = model?.completionIndex() ?? TeXIndex()
            if let result = TeXCompletion.suggestions(in: editor.string, cursor: position, index: index),
               !result.suggestions.isEmpty {
                showSuggestions(manual: true)
            }
        }
    }

    func insertSnippet(_ template: String, replacing range: NSRange) {
        insertSnippet(TeXSnippet(template), replacing: range)
    }

    func insertSnippet(_ parsed: TeXSnippet, replacing range: NSRange) {
        guard let editor else { return }
        let start = range.location
        dismiss()
        if parsed.groups.isEmpty {
            editor.breakUndoCoalescing()
            editor.insertText(parsed.text, replacementRange: range)
            editor.breakUndoCoalescing()
            dismiss()
            return
        }
        isInserting = true
        editor.breakUndoCoalescing()
        editor.insertText(parsed.text, replacementRange: range)
        editor.breakUndoCoalescing()
        stops = parsed.groups.map { $0.map { NSRange(location: start + $0.location, length: $0.length) } }
        let end = NSRange(location: start + (parsed.text as NSString).length, length: 0)
        if stops.last != [end] {
            stops.append([end])
        }
        stopIndex = 0
        editor.setSelectedRange(stops[0][0])
        if stops.count == 1 { stops = [] }
        editor.scrollRangeToVisible(editor.selectedRange())
        isInserting = false
    }

    private func advanceStop(_ direction: Int) -> Bool {
        guard let editor, stops.indices.contains(stopIndex) else { return false }
        let target = stopIndex + direction
        guard stops.indices.contains(target) else { return false }
        dismiss()
        isInserting = true
        stopIndex = target
        editor.setSelectedRange(stops[target][0])
        editor.scrollRangeToVisible(editor.selectedRange())
        if target == stops.count - 1 { stops = [] }
        isInserting = false
        return true
    }

    private func caretRect(_ editor: NSTextView, at offset: Int? = nil) -> NSRect? {
        let position = offset.map { NSRange(location: $0, length: 0) } ?? editor.selectedRange()
        let onScreen = editor.firstRect(forCharacterRange: position, actualRange: nil)
        guard let window = editor.window, onScreen.height > 0 else { return nil }
        let rect = editor.convert(window.convertFromScreen(onScreen), from: nil)
        return NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: max(1, rect.height))
    }

    private func displayHint(_ title: String, detail: String, rect: NSRect, editor: NSTextView) {
        let primary = NSTextField(wrappingLabelWithString: title)
        primary.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        let secondary = NSTextField(wrappingLabelWithString: detail)
        secondary.font = .systemFont(ofSize: 11)
        secondary.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [primary, secondary])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        primary.preferredMaxLayoutWidth = 310
        secondary.preferredMaxLayoutWidth = 310
        let controller = NSViewController()
        controller.view = stack
        hint.contentViewController = controller
        hint.contentSize = stack.fittingSize
        anchor = editor.selectedRange()
        hint.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        hint.show(relativeTo: rect, of: editor, preferredEdge: .maxY)
        editor.window?.makeFirstResponder(editor)
    }
}

@MainActor
private final class SuggestionsView: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private final class SuggestionTable: NSTableView {
        override var acceptsFirstResponder: Bool { false }
    }

    private final class SelectionRow: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            guard isSelected else { return }
            PaperPalette.activeRow.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 0), xRadius: 4, yRadius: 4).fill()
        }
    }

    private final class Surface: NSView {
        override func makeBackingLayer() -> CALayer {
            let layer = super.makeBackingLayer()
            layer.cornerRadius = 7
            layer.borderWidth = 1
            layer.masksToBounds = true
            return layer
        }

        override func updateLayer() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.cornerRadius = 7
                layer?.backgroundColor = PaperPalette.floating.cgColor
                layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }

        override var wantsUpdateLayer: Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }
    }

    private let rowHeight: CGFloat = 22
    private let padding: CGFloat = 3
    private let table = SuggestionTable()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion"))
    private let nameFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var items: [TeXSuggestion] = []
    private var prefix = ""
    var accept: (() -> Void)?

    var selected: TeXSuggestion? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    override func loadView() {
        column.minWidth = 40
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.delegate = self
        table.dataSource = self
        table.rowHeight = rowHeight
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.target = self
        table.doubleAction = #selector(useSelected)
        table.setAccessibilityLabel("LaTeX 补全候选")
        table.backgroundColor = .clear

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        let wrapper = Surface()
        wrapper.identifier = NSUserInterfaceItemIdentifier("LaTeXSuggestions")
        wrapper.wantsLayer = true
        wrapper.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: padding),
            scroll.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -padding)
        ])
        view = wrapper
    }

    func update(_ suggestions: [TeXSuggestion], prefix: String) {
        _ = view
        let previous = selected?.name
        items = suggestions
        self.prefix = prefix
        table.reloadData()
        let row = items.firstIndex { $0.name == previous } ?? 0
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        preferredContentSize = NSSize(width: 250,
                                      height: rowHeight * CGFloat(min(5, items.count)) + 2 * padding)
    }

    func height(fitting available: CGFloat) -> CGFloat {
        let rows = floor((available - 2 * padding) / rowHeight)
        guard rows >= 1 else { return 0 }
        return min(preferredContentSize.height, rows * rowHeight + 2 * padding)
    }

    func revealSelection() {
        view.layoutSubtreeIfNeeded()
        table.sizeLastColumnToFit()
        if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
    }

    func move(_ distance: Int) {
        guard !items.isEmpty else { return }
        let row = (table.selectedRow + distance + items.count) % items.count
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SelectionRow()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let symbol = item.symbol == "function" ? "cube" : item.symbol
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        let icon = NSImageView(image: image)
        icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        icon.contentTintColor = PaperPalette.accent
        icon.widthAnchor.constraint(equalToConstant: 15).isActive = true

        let name = NSTextField(labelWithString: item.name)
        name.font = nameFont
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let title = NSMutableAttributedString(string: item.name, attributes: [.font: nameFont, .foregroundColor: PaperPalette.ink])
        if !prefix.isEmpty {
            let match = (item.name as NSString).range(of: prefix, options: [.caseInsensitive, .anchored])
            if match.location != NSNotFound {
                title.addAttribute(.foregroundColor, value: PaperPalette.accent, range: match)
            }
        }
        name.attributedStringValue = title

        let detail = NSTextField(labelWithString: item.detail)
        detail.identifier = NSUserInterfaceItemIdentifier("SuggestionDetail")
        detail.font = .systemFont(ofSize: nameFont.pointSize)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        detail.lineBreakMode = .byTruncatingTail
        detail.alphaValue = row == table.selectedRow ? 1 : 0
        detail.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let rowView = NSStackView(views: [icon, name, detail])
        rowView.alignment = .centerY
        rowView.spacing = 6
        rowView.edgeInsets = NSEdgeInsets(top: 0, left: 7, bottom: 0, right: 8)
        rowView.toolTip = "\(item.syntax)\n\(item.detail)"
        return rowView
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self,
                  let cell = rowView.view(atColumn: 0) as? NSStackView,
                  let detail = cell.arrangedSubviews.last else { return }
            detail.alphaValue = row == self.table.selectedRow ? 1 : 0
        }
    }

    @objc private func useSelected() { accept?() }
}
