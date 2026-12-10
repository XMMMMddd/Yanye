import AppKit

@MainActor
final class SourceInputController {
    private weak var editor: ManuscriptTextView?
    private var acceptsTypedExpansion = false

    init(editor: ManuscriptTextView) {
        self.editor = editor
    }

    private struct RecentExpansion {
        let range: NSRange
        let raw: String
        let expanded: String
    }

    private var recent: RecentExpansion?

    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let editor else { return false }
        let key = KeyStroke(event: event)
        let tab = key == KeyStroke("tab")
        if let key, ["left", "right", "up", "down", "home", "end", "pageup", "pagedown", "escape"].contains(key.key) {
            resetTypingSequence()
        }
        let assistance = editor.assistance
        if tab, assistance?.isInSnippet != true {
            let completing = assistance?.isSuggesting == true
            if expandOnTab(allowFraction: !completing) { return true }
            if !completing, sizeDelimitersOnTab() { return true }
        }
        if tab, assistance?.isSuggesting != true,
           insertAlignmentKey(newLine: false, nextTabStop: assistance?.nextTabStop) { return true }
        if assistance?.handle(event) == true { return true }
        if key == KeyStroke("enter"), insertAlignmentKey(newLine: true) { return true }
        return tab && tabOut()
    }

    func interpretTyping(_ event: NSEvent, using interpret: () -> Void) {
        acceptsTypedExpansion = event.modifierFlags.intersection([.command, .control]).isEmpty && editor?.hasMarkedText() == false
        defer { acceptsTypedExpansion = false }
        interpret()
    }

    func handleTypedText(_ value: Any, replacementRange: NSRange) -> Bool {
        guard acceptsTypedExpansion, let text = value as? String, text.count == 1, let editor else { return false }
        acceptsTypedExpansion = false
        let range = replacementRange.location == NSNotFound ? editor.selectedRange() : replacementRange
        return expandTyped(text, at: range)
    }

    func resetTypingSequence() {
        recent = nil
    }

    func deleteStructure(direction: TeXElementDeletion.Direction) -> Bool {
        guard let editor, editor.isEditable, !editor.hasMarkedText(), editor.selectedRanges.count == 1,
              let source = editor.textStorage?.mutableString else { return false }
        let selection = editor.selectedRange()
        resetTypingSequence()
        if let math = editor.math, math.isTeXBuffer {
            if SourcePairDeletion.mayContainEmptyMath(in: source, selection: selection),
               let range = math.currentMap(for: editor).emptyMathRange(containing: selection, in: source) {
                editor.assistance?.reset()
                return editor.replace(range, with: "", caretOffset: 0)
            }
            if let edit = TeXElementDeletion.edit(in: source, selection: selection, direction: direction, mathBodyAt: { offset in
                let context = math.currentMap(for: editor)
                guard let region = context.mathBody(containing: NSRange(location: offset, length: 1)) else { return nil }
                return (context.code, region.body)
            }, projectArgumentCount: { name in
                editor.assistance?.model?.completionIndex().commands[name]?.argumentCount
            }), !math.currentMap(for: editor).overlapsIgnoredSource(edit.range) {
                return editor.replace(edit.range, with: edit.replacement, caretOffset: edit.caretOffset)
            }
        }
        guard let range = SourcePairDeletion.punctuationRange(in: source, selection: selection) else { return false }
        return editor.replace(range, with: "", caretOffset: 0)
    }

    private func expandTyped(_ value: String, at selection: NSRange) -> Bool {
        let previous = recent
        recent = nil
        guard let editor, editor.isEditable, editor.selectedRanges.count == 1,
              let math = editor.math, math.isTeXBuffer, let assistance = editor.assistance else { return false }
        let input = editor.string as NSString
        let cursor = selection.location
        guard cursor <= input.length, selection.length <= input.length - cursor,
              !TeXStructure.protectsLiteralInput(value, in: input, at: cursor) else { return false }
        let context = math.currentMap(for: editor)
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
                guard assistance.insertSnippet(match.expansion.snippet, replacing: previous.range) else { return false }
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
            guard context.snippetScope(at: NSMaxRange(selection)).mode == scope.mode else { return false }
            if let match = store.expansion(in: input, selection: selection, key: value, scope: scope) {
                return assistance.insertSnippet(match.expansion.snippet, replacing: selection)
            }
        } else {
            let updated = input.replacingCharacters(in: selection, with: value) as NSString
            let end = cursor + (value as NSString).length
            if let match = store.expansion(in: updated, selection: NSRange(location: end, length: 0),
                                           key: value, scope: scope),
               match.expansion.range.location <= cursor {
                let range = NSRange(location: match.expansion.range.location,
                                    length: NSMaxRange(selection) - match.expansion.range.location)
                let snippet = match.expansion.snippet
                guard assistance.insertSnippet(snippet, replacing: range) else { return false }
                rememberPrefix(of: match.rule, raw: match.rule.trigger, snippet: snippet, at: range.location, scope: scope)
                return true
            }
        }
        if value == "/", !replacesPadding, scope.mode != .text,
           let edit = MathInput.typedFraction(in: input, context: context, selection: selection) {
            return assistance.insertSnippet(edit.snippet, replacing: edit.range)
        }
        if scope.mode != .text,
           let edit = MathDelimiters.closingEdit(value, in: input, context: context, selection: selection) {
            return editor.replace(edit.range, with: edit.replacement, caretOffset: edit.caretOffset)
        }
        return false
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

    private func expandOnTab(allowFraction: Bool) -> Bool {
        resetTypingSequence()
        guard let editor, editor.isEditable, !editor.hasMarkedText(), editor.selectedRanges.count == 1,
              let math = editor.math, math.isTeXBuffer, let assistance = editor.assistance,
              editor.selectedRange().length == 0 else { return false }
        let context = math.currentMap(for: editor)
        let cursor = editor.selectedRange().location
        guard !context.isIgnored(at: cursor) else { return false }
        let scope = context.snippetScope(at: cursor)
        if let match = MathSnippetStore.shared.expansion(in: editor.string as NSString, selection: editor.selectedRange(),
                                                        key: nil, scope: scope) {
            return assistance.insertSnippet(match.expansion.snippet, replacing: match.expansion.range)
        }
        guard allowFraction, scope.mode != .text, let region = context.region(at: cursor),
              let edit = MathInput.fractionOnTab(in: editor.string as NSString, math: region, cursor: cursor) else { return false }
        return assistance.insertSnippet(edit.snippet, replacing: edit.range)
    }

    private func insertAlignmentKey(newLine: Bool, nextTabStop: Int? = nil) -> Bool {
        guard let editor, editor.isEditable, !editor.hasMarkedText(), editor.selectedRanges.count == 1,
              let math = editor.math, math.isTeXBuffer else { return false }
        let selection = editor.selectedRange()
        guard selection.length == 0 else { return false }
        let context = math.currentMap(for: editor)
        guard !context.isIgnored(at: selection.location),
              let region = context.alignment(at: selection.location),
              nextTabStop.map({ $0 > NSMaxRange(region.body) }) ?? true,
              let edit = MathInput.alignmentEdit(in: editor.string as NSString, code: context.code,
                  region: region, cursor: selection.location, newLine: newLine) else { return false }
        switch edit {
        case .insert(let text, let offset):
            return editor.replace(NSRange(location: offset, length: 0), with: text, caretOffset: (text as NSString).length)
        case .move(let offset):
            editor.revealSelection(NSRange(location: offset, length: 0))
            return true
        }
    }

    private func tabOut() -> Bool {
        guard let editor, !editor.hasMarkedText(), editor.selectedRanges.count == 1, editor.selectedRange().length == 0,
              let math = editor.math, math.isTeXBuffer else { return false }
        let context = math.currentMap(for: editor)
        let cursor = editor.selectedRange().location
        guard !context.isIgnored(at: cursor), let region = context.region(at: cursor),
              let target = MathInput.tabOut(in: context.code, region: region, cursor: cursor) else { return false }
        editor.revealSelection(NSRange(location: target, length: 0))
        return true
    }

    private func sizeDelimitersOnTab() -> Bool {
        guard let editor, editor.isEditable, !editor.hasMarkedText(), editor.selectedRanges.count == 1,
              editor.selectedRange().length == 0, let math = editor.math, math.isTeXBuffer,
              let source = editor.textStorage?.mutableString else { return false }
        let caret = editor.selectedRange().location
        guard caret > 0, MathDelimiters.isClosingDelimiter(source.character(at: caret - 1)) else { return false }
        let context = math.currentMap(for: editor)
        guard !context.isIgnored(at: caret - 1), context.snippetScope(at: caret - 1).mode != .text,
              let edit = MathDelimiters.followingEdit(in: source, context: context, caret: caret) else { return false }
        return editor.replace(edit.range, with: edit.replacement, caretOffset: edit.caretOffset)
    }
}
