import AppKit

@MainActor
extension ManuscriptTextView {
    func performWriting(_ command: WritingCommand, model: Workspace) {
        guard !hasMarkedText() else { return }
        if command != .suggest && command != .syntaxHelp { assistance?.dismiss() }
        let source = string as NSString
        let selection = selectedRange()
        let line = source.lineRange(for: selection.length > 0
            ? NSRange(location: selection.location, length: max(0, selection.length - 1)) : selection)
        if let wrapper = command.wrapper {
            wrapSelection(wrapper)
            return
        }
        switch command {
        case .suggest: assistance?.showSuggestions(manual: true)
        case .syntaxHelp: assistance?.showHelp()
        case .comment: toggleComment(source, range: line, selection: selection)
        case .lowercase:
            let words = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}_]+"#)
            let word = words.matches(in: string, range: line).first {
                $0.range.location <= selection.location && NSMaxRange($0.range) >= selection.location
            }
            let target = selection.length > 0 ? selection : word?.range
            guard let target else { return }
            replace(target, with: source.substring(with: target).lowercased(with: .current), select: selection.length > 0,
                    caretOffset: selection.length == 0 ? selection.location - target.location : nil)
        case .format: model.formatSource()
        case .pipe: replace(selection, with: " %>% ")
        case .newTableRow:
            guard assistance?.isInSnippet != true else { return }
            replace(selection, with: "\\\\\n    & ")
        case .nextLine:
            let end = source.substring(with: line).trimmingCharacters(in: .newlines)
            replace(NSRange(location: line.location + (end as NSString).length, length: 0), with: "\n")
        case .previousLine:
            replace(NSRange(location: line.location, length: 0), with: "\n", caretOffset: 0)
        case .selectLine: setSelectedRange(line)
        case .fold:
            folding.fold(in: self, outline: Manuscript(string, countWords: false).headings)
            math?.refreshPreview()
        case .unfold:
            folding.unfold(in: self, outline: Manuscript(string, countWords: false).headings)
            math?.refreshPreview()
        case .promoteSection, .demoteSection:
            changeLevel(source, range: line, direction: command == .promoteSection ? -1 : 1)
        case .item: replace(selection, with: "\\item ")
        case .surround:
            let alert = NSAlert()
            alert.messageText = "包裹选中内容"
            alert.informativeText = "输入命令名，例如 emph 或 textbf。"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
            field.placeholderString = "emph"
            alert.accessoryView = field
            alert.addButton(withTitle: "插入")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let value = field.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "\\ "))
            if value.range(of: #"^[A-Za-z@]+\*?$"#, options: .regularExpression) != nil { wrapSelection(value) }
        default: break
        }
    }

    @discardableResult
    func replace(_ range: NSRange, with value: String, select: Bool = false, caretOffset: Int? = nil,
                 reveal: Bool = true) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage, range.location <= storage.length,
              range.length <= storage.length - range.location else { return false }
        let generation = textGeneration
        let originalLength = storage.length
        let count = value.utf16.count
        breakUndoCoalescing()
        input.resetTypingSequence()
        insertLiteralText(value, replacing: range)
        breakUndoCoalescing()
        guard textGeneration != generation || storage.length == originalLength - range.length + count,
              range.location <= storage.length, count <= storage.length - range.location,
              storage.mutableString.substring(with: NSRange(location: range.location, length: count)).utf16.elementsEqual(value.utf16)
        else { return false }
        if select { setSelectedRange(NSRange(location: range.location, length: count)) }
        if let caretOffset { setSelectedRange(NSRange(location: range.location + max(0, min(count, caretOffset)), length: 0)) }
        if reveal { scrollRangeToVisible(selectedRange()) }
        return true
    }

    func revealSelection(_ range: NSRange) {
        setSelectedRange(range)
        scrollRangeToVisible(range)
    }

    private func wrapSelection(_ name: String) {
        let selection = selectedRange()
        let prefix = "\\\(name){"
        let selected = (string as NSString).substring(with: selection)
        let offset = (prefix as NSString).length
        replace(selection, with: prefix + selected + "}", caretOffset: offset)
        if selection.length > 0 {
            setSelectedRange(NSRange(location: selection.location + offset, length: selection.length))
        }
    }

    private func toggleComment(_ source: NSString, range: NSRange, selection: NSRange) {
        let text = source.substring(with: range)
        let lineStart = try! NSRegularExpression(pattern: #"(?m)^[ \t]*(?=[^\r\n])"#)
        let input = text as NSString
        let prefixes = lineStart.matches(in: text, range: NSRange(location: 0, length: input.length))
        guard !prefixes.isEmpty else {
            replace(selection, with: "% ")
            return
        }
        let uncomment = prefixes.allSatisfy { input.character(at: NSMaxRange($0.range)) == 37 }
        let changed = NSMutableString(string: text)
        var deltaBeforeCaret = 0
        for prefix in prefixes.reversed() {
            let offset = NSMaxRange(prefix.range)
            if uncomment {
                let length = offset + 1 < input.length && input.character(at: offset + 1) == 32 ? 2 : 1
                changed.deleteCharacters(in: NSRange(location: offset, length: length))
                if offset < selection.location - range.location { deltaBeforeCaret -= length }
            } else {
                changed.insert("% ", at: offset)
                if offset <= selection.location - range.location { deltaBeforeCaret += 2 }
            }
        }
        let caret = max(0, selection.location - range.location + deltaBeforeCaret)
        replace(range, with: changed as String, select: selection.length > 0, caretOffset: selection.length == 0 ? caret : nil)
    }

    private func changeLevel(_ source: NSString, range: NSRange, direction: Int) {
        let text = source.substring(with: range)
        let levels = ["part", "chapter", "section", "subsection", "subsubsection", "paragraph", "subparagraph"]
        let expression = try! NSRegularExpression(pattern: #"\\(part|chapter|section|subsection|subsubsection|paragraph|subparagraph)(?=[*\s\[{])"#)
        let changed = NSMutableString(string: text)
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: changed.length))
        for match in matches.reversed() {
            guard let level = levels.firstIndex(of: changed.substring(with: match.range(at: 1))),
                  levels.indices.contains(level + direction) else { continue }
            changed.replaceCharacters(in: match.range(at: 1), with: levels[level + direction])
        }
        if text != changed as String { replace(range, with: changed as String, select: selectedRange().length > 0) }
    }
}
