import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Workspace: ObservableObject {
    enum Navigation: String, CaseIterable {
        case outline = "大纲"
        case files = "文件"
    }

    enum BuildState {
        case ready, running, success, failed

        var title: String {
            switch self {
            case .ready: "等待排版"
            case .running: "正在排版…"
            case .success: "排版完成"
            case .failed: "排版失败"
            }
        }

        var symbol: String {
            switch self {
            case .ready: "circle.dotted"
            case .running: "clock"
            case .success: "checkmark.circle"
            case .failed: "exclamationmark.circle"
            }
        }
    }

    @MainActor
    struct Buffer {
        var text: String
        var saved: String
        var selection = NSRange(location: 0, length: 0)
        var undoManager = UndoManager()
        var isDirty: Bool { text != saved }
    }

    static let texType = UTType(filenameExtension: "tex") ?? .plainText
    static let newSource = #"""
    \documentclass[11pt,a4paper]{article}
    \usepackage{amsmath}
    \usepackage[margin=29mm]{geometry}

    \title{Untitled}
    \author{}
    \date{}

    \begin{document}
    \maketitle

    \section{Introduction}

    \end{document}
    """#

    let isExample: Bool
    let root: URL?
    @Published private(set) var active: URL?
    @Published private(set) var files: [URL] = []
    @Published private(set) var text: String
    @Published private(set) var manuscript: Manuscript
    @Published private(set) var selection = NSRange(location: 0, length: 0)
    @Published private(set) var editorRevision = 0
    @Published private(set) var revealRange: NSRange?
    private(set) var revealIndicator: NSRange?
    @Published private(set) var isDirty = false
    @Published private(set) var buildState: BuildState = .ready
    @Published private(set) var buildDuration: TimeInterval?
    @Published private(set) var product: BuildProduct?
    @Published private(set) var pdfData: Data?
    @Published var recipe: TeXRecipe
    @Published var navigation = Navigation.outline
    @Published private var collapsedOutlineByFile: [URL?: Set<ManuscriptOutline.Key>] = [:]
    @Published var showingOutline = true
    @Published var showingPreview = true
    @Published var showingLog = false
    @Published var statusMessage: String?
    @Published var chordHint: String?
    @Published private(set) var syntaxIssues: [TeXStructure.Diagnostic] = []
    @Published private(set) var log = ""
    @Published var page = 0
    @Published var pageCount = 0
    @Published var zoom = 100

    weak var window: NSWindow?
    weak var editor: ManuscriptTextView?
    weak var preview: PaperView?
    var didSaveNewDocument: ((URL) -> Void)?
    private var buffers: [URL: Buffer] = [:]
    private var untitled: Buffer
    private var outlineTask: Task<Void, Never>?
    private var indexingTask: Task<Void, Never>?
    private var reverseSyncTask: Task<Void, Never>?
    private var forwardSyncTask: Task<Void, Never>?
    private var openedPDF: SyncTeXDocument?
    private var externalIndex = TeXIndex()
    private var cachedIndex: (source: String, index: TeXIndex, previewMacros: [String: PreviewMacroDefinition])?

    init(file: URL? = nil, example: Bool = false, template: ManuscriptTemplate = .blank) throws {
        let source: String
        isExample = example
        if let file {
            source = try String(contentsOf: file, encoding: .utf8)
            root = file
            active = file
            buffers[file] = Buffer(text: source, saved: source)
            let main = Self.resolveRoot(file, source: source)
            files = Self.projectFiles(in: main.deletingLastPathComponent(), including: [main, file])
            let pdf = main.deletingPathExtension().appendingPathExtension("pdf")
            if let data = try? Data(contentsOf: pdf) {
                pdfData = data
                openedPDF = SyncTeXDocument(pdf: pdf, source: main)
            }
        } else {
            root = nil
            if example, let sample = Bundle.main.url(forResource: "Example", withExtension: "tex"),
               let bundled = try? String(contentsOf: sample, encoding: .utf8) {
                source = bundled
            } else {
                source = template.source ?? Self.newSource
            }
        }
        untitled = Buffer(text: source, saved: source)
        text = source
        manuscript = Manuscript(source)
        recipe = .latexmk(Typesetter.rootEngine(for: source, file: file) ?? (file == nil ? .pdfLaTeX : .xeLaTeX))
        indexProject()
    }

    var mainFile: URL? {
        guard let entry = projectEntry else { return nil }
        let source = buffers[entry]?.text ?? ""
        return Self.resolveRoot(entry, source: source)
    }

    private var savedUntitled: URL?
    private var projectEntry: URL? { root ?? savedUntitled }

    var title: String {
        if let file = mainFile { return file.deletingPathExtension().lastPathComponent }
        return isExample ? "Notes on the Shape of a Manuscript" : "未命名文稿"
    }

    var fileName: String { active?.lastPathComponent ?? (isExample ? "example.tex" : "未命名.tex") }
    var undoManager: UndoManager { active.flatMap { buffers[$0]?.undoManager } ?? untitled.undoManager }
    var canExport: Bool { pdfData != nil }
    var syncDocument: SyncTeXDocument? {
        guard let document = product?.syncDocument ?? openedPDF, document.hasSyncData else { return nil }
        return document
    }

    var cursor: (line: Int, column: Int) {
        let source = text as NSString
        let offset = min(selection.location, source.length)
        let lineStart = source.lineRange(for: NSRange(location: offset, length: 0)).location
        let prefix = source.substring(to: offset)
        let line = prefix.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        let column = source.substring(with: NSRange(location: lineStart, length: offset - lineStart)).count + 1
        return (line, column)
    }

    var currentHeadingIndex: Int? {
        manuscript.headings.lastIndex { $0.offset <= selection.location }
    }

    var collapsedOutline: Set<ManuscriptOutline.Key> { collapsedOutlineByFile[active] ?? [] }

    func toggleOutlineBranch(_ key: ManuscriptOutline.Key) {
        var collapsed = collapsedOutline
        if !collapsed.insert(key).inserted { collapsed.remove(key) }
        collapsedOutlineByFile[active] = collapsed
    }

    func setOutlineCollapsed(_ collapsed: Bool) {
        collapsedOutlineByFile[active] = collapsed ? Set(manuscript.outline.rows.filter(\.hasChildren).map(\.id)) : []
    }

    func edit(_ source: String) {
        guard source != text else { return }
        text = source
        if let active { buffers[active]?.text = source } else { untitled.text = source }
        refreshDirty()
        outlineTask?.cancel()
        outlineTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            self.manuscript = Manuscript(source)
        }
    }

    func updateSyntaxIssues(_ issues: [TeXStructure.Diagnostic]) {
        if syntaxIssues != issues { syntaxIssues = issues }
    }

    func locateSyntaxIssue() {
        guard let issue = syntaxIssues.first(where: { $0.offset > selection.location }) ?? syntaxIssues.first else { return }
        jump(to: issue.offset)
        window?.makeFirstResponder(editor)
        DispatchQueue.main.async { [weak self] in self?.editor?.assistance?.showHelp() }
    }

    func completionIndex() -> TeXIndex {
        if let cachedIndex, cachedIndex.source == text { return cachedIndex.index }
        var result = externalIndex
        for (file, buffer) in buffers where file != active {
            result.read(buffer.text, name: relativeName(file), bibliography: file.pathExtension.lowercased() == "bib")
        }
        let activeName = active.map(relativeName) ?? fileName
        result.read(text, name: activeName, bibliography: active?.pathExtension.lowercased() == "bib")
        let macros = PreviewMacroSource.resolveDefinitions(in: result.previewMacroSources, root: mainFile.map(relativeName), active: activeName)
        cachedIndex = (text, result, macros)
        return result
    }

    func previewMacroDefinitions() -> [String: PreviewMacroDefinition] {
        _ = completionIndex()
        return cachedIndex?.previewMacros ?? [:]
    }

    func previewMacros() -> [String: String] {
        previewMacroDefinitions().mapValues(\.replacement)
    }

    private func indexProject() {
        indexingTask?.cancel()
        cachedIndex = nil
        guard let folder = mainFile?.deletingLastPathComponent() else { return }
        let sources = files.filter { buffers[$0] == nil }
        indexingTask = Task { [weak self] in
            let value = await Task.detached(priority: .utility) {
                TeXIndex.project(in: folder, sources: sources)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.externalIndex = value
            self.cachedIndex = nil
            self.editor?.math?.refreshPreview()
        }
    }

    func select(_ range: NSRange) {
        guard range != selection else { return }
        selection = range
        if let active { buffers[active]?.selection = range } else { untitled.selection = range }
    }

    @discardableResult
    func openBuffer(_ file: URL) -> Bool {
        let file = file.standardizedFileURL
        guard file != active else { return true }
        do {
            if buffers[file] == nil {
                let input = try String(contentsOf: file, encoding: .utf8)
                buffers[file] = Buffer(text: input, saved: input)
            }
            guard let buffer = buffers[file] else { return false }
            if !files.contains(file) { files.append(file) }
            outlineTask?.cancel()
            active = file
            text = buffer.text
            selection = buffer.selection
            manuscript = Manuscript(text)
            syntaxIssues = []
            indexProject()
            revealRange = selection
            revealIndicator = nil
            editorRevision += 1
            return true
        } catch {
            present(error)
            return false
        }
    }

    func relativeName(_ url: URL) -> String {
        guard let folder = mainFile?.deletingLastPathComponent().path,
              url.path.hasPrefix(folder + "/") else { return url.lastPathComponent }
        return String(url.path.dropFirst(folder.count + 1))
    }

    func jump(to offset: Int, indicator: NSRange? = nil) {
        let range = NSRange(location: min(offset, (text as NSString).length), length: 0)
        select(range)
        revealRange = range
        revealIndicator = indicator
        editorRevision += 1
    }

    func jump(toLine line: Int, indicating: Bool = false) {
        guard line > 0 else { return }
        let range = sourceLine(line)
        jump(to: range.location, indicator: indicating && range.length > 0 ? range : nil)
    }

    private func sourceLine(_ line: Int) -> NSRange {
        let source = text as NSString
        var offset = 0
        for _ in 1..<line {
            guard offset < source.length else { break }
            offset = NSMaxRange(source.lineRange(for: NSRange(location: offset, length: 0)))
        }
        var contentsEnd = offset
        if offset < source.length {
            source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
        }
        return NSRange(location: offset, length: contentsEnd - offset)
    }

    @discardableResult
    func save() -> Bool {
        do {
            if projectEntry == nil {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [Self.texType]
                panel.nameFieldStringValue = isExample ? "example.tex" : "manuscript.tex"
                guard panel.runModal() == .OK, let url = panel.url else { return false }
                try text.write(to: url, atomically: true, encoding: .utf8)
                untitled.saved = untitled.text
                savedUntitled = url
                collapsedOutlineByFile[url] = collapsedOutlineByFile.removeValue(forKey: nil)
                active = url
                buffers[url] = untitled
                files = Self.projectFiles(in: url.deletingLastPathComponent(), including: [url])
                indexProject()
                refreshDirty()
                didSaveNewDocument?(url)
                return true
            }
            let changed = buffers.filter { $0.value.isDirty }.sorted { $0.key.path < $1.key.path }
            for (url, buffer) in changed {
                let disk = try? String(contentsOf: url, encoding: .utf8)
                if disk != buffer.saved {
                    let alert = NSAlert()
                    alert.messageText = "文件已在外部更改"
                    alert.informativeText = "“\(url.lastPathComponent)”的磁盘版本与你打开时的版本不同。"
                    alert.addButton(withTitle: "取消")
                    alert.addButton(withTitle: "覆盖磁盘版本")
                    guard alert.runModal() == .alertSecondButtonReturn else { return false }
                }
            }
            for (url, buffer) in changed {
                try buffer.text.write(to: url, atomically: true, encoding: .utf8)
                buffers[url]?.saved = buffer.text
            }
            refreshDirty()
            return true
        } catch {
            refreshDirty()
            present(error)
            return false
        }
    }

    func confirmClose() -> Bool {
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "保存对“\(title)”的修改？"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不保存")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func compile() {
        guard buildState != .running else { return }
        if projectEntry != nil, isDirty, !save() { return }
        let file = projectEntry
        let source = file.flatMap { buffers[$0]?.text } ?? text
        let recipe = recipe
        let previous = product
        let started = Date()
        showingPreview = true
        buildState = .running
        buildDuration = nil
        statusMessage = nil
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Typesetter.compile(source: source, file: file, recipe: recipe)
            }.value
            guard let self else {
                if let output = result.product { try? FileManager.default.removeItem(at: output.directory) }
                return
            }
            self.log = result.log
            if let output = result.product {
                self.product = output
                if self.pdfData != output.data { self.pdfData = output.data }
                self.buildState = .success
                self.buildDuration = Date().timeIntervalSince(started)
                if let previous { try? FileManager.default.removeItem(at: previous.directory) }
            } else {
                self.buildState = .failed
                self.showingLog = true
            }
        }
    }

    func export() {
        guard let pdfData else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (mainFile?.deletingPathExtension().lastPathComponent ?? "manuscript") + ".pdf"
        if panel.runModal() == .OK, let url = panel.url {
            do { try pdfData.write(to: url, options: .atomic) } catch { present(error) }
        }
    }

    func navigate(to heading: ManuscriptHeading) {
        reverseSyncTask?.cancel()
        jump(to: heading.offset)
        window?.makeFirstResponder(editor)

        let source = text as NSString
        let content = heading.contentRange
        let validContent = content.location != NSNotFound && NSMaxRange(content) <= source.length
        let first = validContent ? source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
                                                           options: [], range: content).location : NSNotFound
        let anchor = first == NSNotFound ? selection.location : first
        let title = validContent && heading.level != .abstract ? content : nil
        syncToPDF(at: anchor, title: title)
    }

    func syncToPDF() {
        syncToPDF(at: selection.location)
    }

    private func syncToPDF(at location: Int, title: NSRange? = nil) {
        forwardSyncTask?.cancel()
        guard let document = syncDocument else {
            statusMessage = "排版后可定位到 PDF"
            return
        }
        showingPreview = true
        let file = active == savedUntitled && product?.directory == document.source.deletingLastPathComponent()
            ? document.source : active ?? document.source
        let buffer = text
        let source = buffer as NSString
        let activeFile = active
        let caret = min(location, source.length)
        let line = source.lineRange(for: NSRange(location: caret, length: 0))
        let offset = caret - line.location
        let lineNumber = source.substring(to: line.location).reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        let math = editor?.math?.syncContext(for: buffer)
        let display = math?.regions.contains { region in
            guard region.isDisplay, let closing = region.closing else { return false }
            return NSLocationInRange(caret, NSUnionRange(region.opening, closing))
        } ?? false
        let query = display ? nil : PDFSyncText(source: buffer, caret: caret, math: math,
                                               macros: math == nil ? [:] : previewMacros(), title: title)
        let column = source.substring(with: NSRange(location: line.location, length: offset)).utf8.count + 1
        forwardSyncTask = Task { [weak self] in
            let matches = await Task.detached {
                Typesetter.forwardMatches(document, file: file, line: lineNumber, column: column)
            }.value
            guard !Task.isCancelled, let self, self.syncDocument == document, self.active == activeFile,
                  self.text == buffer else { return }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            if self.preview?.locate(matches, text: query, displayMath: display) == true {
                self.statusMessage = nil
            } else {
                self.statusMessage = "无法确认此处在 PDF 中的位置"
            }
        }
    }

    func syncToSource(_ location: Typesetter.PDFLocation, text query: PDFSyncText.ReverseQuery? = nil) {
        reverseSyncTask?.cancel()
        guard let document = syncDocument else {
            statusMessage = "当前 PDF 缺少同步信息，请重新排版"
            return
        }
        reverseSyncTask = Task { [weak self] in
            let result = await Task.detached { Typesetter.reverse(document, location: location) }.value
            guard !Task.isCancelled, let self, self.syncDocument == document else { return }
            guard let source = result else {
                self.statusMessage = "此处没有对应的源稿位置"
                return
            }
            if let projectEntry = self.projectEntry {
                let temporaryRoot = source.file == document.source &&
                    self.product?.directory == document.source.deletingLastPathComponent()
                guard self.openBuffer(temporaryRoot ? projectEntry : source.file) else { return }
            }
            self.window?.makeFirstResponder(self.editor)
            let line = self.sourceLine(source.line)
            if let query, let math = self.editor?.math?.syncContext(for: self.text),
               let match = query.match(near: line, math: math, macros: self.previewMacros()) {
                self.jump(to: match.caret, indicator: match.range)
            } else {
                var caret = line.location
                if let column = source.column {
                    let content = (self.text as NSString).substring(with: line)
                    if let byte = content.utf8.index(content.utf8.startIndex, offsetBy: column - 1,
                                                    limitedBy: content.utf8.endIndex),
                       let index = String.Index(byte, within: content) {
                        caret += content[..<index].utf16.count
                    }
                }
                self.jump(to: caret, indicator: line.length > 0 ? line : nil)
            }
            self.statusMessage = nil
        }
    }

    func formatSource() {
        guard let editor, !text.isEmpty else { return }
        let source = text
        let file = active
        let cursor = cursor
        statusMessage = "正在格式化…"
        Task { [weak self, weak editor] in
            let result = await Task.detached(priority: .userInitiated) { Typesetter.format(source) }.value
            guard let self, self.active == file, self.text == source, let editor else { return }
            switch result {
            case .success(let output):
                if output != source {
                    editor.replace(NSRange(location: 0, length: (source as NSString).length), with: output)
                    self.jump(toLine: cursor.line)
                }
                self.statusMessage = "源稿已格式化"
            case .failure(let error):
                self.statusMessage = "格式化失败"
                let alert = NSAlert()
                alert.messageText = "格式化失败"
                alert.informativeText = error.message.isEmpty ? "latexindent 未返回可用的源稿。" : error.message
                if let window = self.window { alert.beginSheetModal(for: window, completionHandler: nil) }
            }
        }
    }

    func clearBuildArtifacts() {
        guard buildState != .running, let product else { return }
        do {
            try Typesetter.clearArtifacts(for: product)
            statusMessage = "已清理排版中间文件"
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EWOULDBLOCK) {
            statusMessage = "此文稿正在另一个窗口排版"
        } catch {
            present(error)
        }
    }

    var firstError: (file: URL, line: Int)? {
        guard let productRoot = mainFile,
              let expression = try? NSRegularExpression(pattern: #"(?m)^(.+?\.tex):(\d+):"#),
              let match = expression.firstMatch(in: log, range: NSRange(log.startIndex..., in: log)),
              let file = Range(match.range(at: 1), in: log),
              let line = Range(match.range(at: 2), in: log).flatMap({ Int(log[$0]) }) else { return nil }
        return (URL(fileURLWithPath: String(log[file]), relativeTo: productRoot.deletingLastPathComponent()).standardizedFileURL, line)
    }

    var untitledErrorLine: Int? {
        guard projectEntry == nil,
              let range = log.range(of: #"(?m)^(?:\./)?manuscript\.tex:\d+:"#, options: .regularExpression)
        else { return nil }
        return log[range].split(separator: ":").last.flatMap { Int($0) }
    }

    func jumpToError() {
        if let firstError, openBuffer(firstError.file) {
            jump(toLine: firstError.line)
        } else if let line = untitledErrorLine {
            jump(toLine: line)
        }
        showingLog = false
    }

    func cleanup() {
        forwardSyncTask?.cancel()
        reverseSyncTask?.cancel()
        if let product { try? FileManager.default.removeItem(at: product.directory) }
        product = nil
    }

    private func refreshDirty() {
        isDirty = projectEntry == nil ? untitled.isDirty : buffers.values.contains(where: \.isDirty)
        window?.isDocumentEdited = isDirty
        window?.title = title
        window?.representedURL = mainFile
    }

    private func present(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private static func resolveRoot(_ file: URL, source: String) -> URL {
        guard let path = TeXDirective.value("root", in: source) else { return file }
        return URL(fileURLWithPath: path, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
    }

    private static func projectFiles(in folder: URL, including required: [URL]) -> [URL] {
        let manager = FileManager.default
        let extensions = Set(["tex", "bib", "sty", "cls", "bst"])
        var result = Set(required)
        // A loose file in Desktop or Documents should not turn the whole folder tree into a project.
        let ignored = Set(["build", "out", "output", "node_modules", "vendor"])
        if let listing = manager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let (index, file as URL) in listing.enumerated() {
                if index >= 2500 { break }
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                if values?.isDirectory == true, listing.level >= 3 || ignored.contains(file.lastPathComponent) {
                    listing.skipDescendants()
                }
                if values?.isRegularFile == true, extensions.contains(file.pathExtension.lowercased()) {
                    result.insert(file.standardizedFileURL)
                    if result.count >= 250 { break }
                }
            }
        }
        return result.sorted { first, second in
            if first == required.first { return second != required.first }
            if second == required.first { return false }
            return first.path.localizedStandardCompare(second.path) == .orderedAscending
        }
    }
}
