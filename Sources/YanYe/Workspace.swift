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
        var revision: UInt64 = 0
        var savedRevision: UInt64 = 0
        var savedUTF8Count: Int
        var selection = NSRange(location: 0, length: 0)
        var undoManager = UndoManager()

        init(text: String, saved: String, revision: UInt64 = 0) {
            self.text = text
            self.saved = saved
            self.revision = revision
            self.savedRevision = revision
            self.savedUTF8Count = saved.utf8.count
        }

        var isDirty: Bool {
            guard revision != savedRevision else { return false }
            return text.utf8.count != savedUTF8Count || text != saved
        }
    }

    static let texType = UTType(filenameExtension: "tex") ?? .plainText
    private static let sourceExtensions: Set<String> = ["tex", "bib", "sty", "cls", "bst"]
    private static let unsupportedFileMessage = "无法打开此文件类型"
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
    private(set) var root: URL?
    @Published private(set) var active: URL?
    @Published private(set) var projectFileTree: ProjectFileTree?
    @Published private(set) var expandedProjectFolders: Set<URL> = []
    var projectDirectory: URL? { projectFileTree?.directory }
    var files: [URL] { projectFileTree?.files ?? [] }
    private(set) var text: String
    private(set) var textRevision: UInt64 = 0
    @Published private(set) var manuscript: Manuscript
    @Published private(set) var selection = NSRange(location: 0, length: 0)
    @Published private(set) var editorRevision = 0
    @Published private(set) var revealRange: NSRange?
    private(set) var revealIndicator: NSRange?
    @Published private(set) var isDirty = false
    @Published private(set) var buildState: BuildState = .ready
    @Published private(set) var buildDuration: TimeInterval?
    @Published private(set) var product: BuildProduct?
    @Published private(set) var documentPreview: PDFPreviewSnapshot?
    @Published private(set) var pdfRevision: UInt64 = 0 {
        didSet { updatePDFTextStatistics() }
    }
    @Published private(set) var pdfTextStatistics: PDFTextStatistics?
    @Published var recipe: TeXRecipe {
        didSet { rootStates[activeRoot]?.recipe = recipe }
    }
    @Published var navigation = Navigation.outline {
        didSet {
            if navigation == .files, navigation != oldValue { refreshProjectFiles(notify: false) }
        }
    }
    @Published private var collapsedOutlineByFile: [URL?: Set<ManuscriptOutline.Key>] = [:]
    @Published var showingOutline = true
    @Published var showingPreview = true
    @Published var showingAcademicAudit = false
    @Published var showingLog = false
    @Published var runningAcademicAudit = false
    @Published var academicReport: AcademicAuditReport?
    @Published var academicScope: AcademicAuditScope = .projectRoot
    @Published var selectedAcademicChecks: Set<AcademicCheck> = AcademicCheckPreset.recommended.checks
    @Published var academicGlossaryURL: URL?
    @Published var skillInstallStatus: SkillInstallStatus = AcademicSkillManager.installStatus(in: nil)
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
    var openFileInNewWindow: ((URL) -> Void)?
    private struct RootBuildState {
        var buildState: BuildState = .ready
        var buildDuration: TimeInterval?
        var product: BuildProduct?
        var preview: PDFPreviewSnapshot?
        var log = ""
        var recipe: TeXRecipe
    }

    private var buffers: [URL: Buffer] = [:]
    private var untitled: Buffer
    private var outlineTask: Task<Void, Never>?
    private var indexingTask: Task<Void, Never>?
    private var indexRefreshTask: Task<Void, Never>?
    private var indexRefreshRevision: UInt64?
    private var reverseSyncTask: Task<Void, Never>?
    private var forwardSyncTask: Task<Void, Never>?
    private var pdfTextStatisticsTask: Task<Void, Never>?
    private var academicAuditTask: Task<AcademicAuditReport?, Never>?
    private var diskPreviewTask: Task<Void, Never>?
    private var diskRevisions: [URL: PDFDiskRevision] = [:]
    private(set) var reloadedMath: (revision: UInt64, map: TeXMathMap, definitions: [String: PreviewMacroDefinition])?
    private var activeRoot: URL?
    private var rootStates: [URL?: RootBuildState] = [:]
    private var compilingRoots: Set<URL?> = []
    private var indexedFolder: URL?
    private var externalIndex = TeXIndex()
    private var cachedIndex: (revision: UInt64, index: TeXIndex, previewMacros: [String: PreviewMacroDefinition])?
    private var cachedCursor: (revision: UInt64, location: Int, line: Int, column: Int)?

    init(file: URL? = nil, example: Bool = false, template: ManuscriptTemplate = .blank) throws {
        let source: String
        let initialRecipe: TeXRecipe
        isExample = example
        if let file {
            let file = file.standardizedFileURL
            guard Self.isEditableSource(file) else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: Self.unsupportedFileMessage])
            }
            source = try String(contentsOf: file, encoding: .utf8)
            root = file
            active = file
            let initialBuffer = Buffer(text: source, saved: source)
            buffers[file] = initialBuffer
            let directiveRoot = Self.resolveRoot(file, source: source)
            let initialTree = ProjectFileTree(in: directiveRoot.deletingLastPathComponent(), including: [directiveRoot, file])
            let resolvedMain = Self.resolveCompilationRoot(for: file, buffers: [file: initialBuffer],
                                                           files: initialTree.files, fallback: directiveRoot)
            projectFileTree = initialTree.files.contains(resolvedMain)
                ? initialTree
                : ProjectFileTree(in: resolvedMain.deletingLastPathComponent(), including: [resolvedMain, file])
            activeRoot = resolvedMain
            let rootSource = resolvedMain == file ? source : ((try? String(contentsOf: resolvedMain, encoding: .utf8)) ?? source)
            initialRecipe = .latexmk(Typesetter.rootEngine(for: rootSource, file: resolvedMain) ?? .xeLaTeX)
        } else {
            root = nil
            activeRoot = nil
            if example, let sample = Bundle.main.url(forResource: "Example", withExtension: "tex"),
               let bundled = try? String(contentsOf: sample, encoding: .utf8) {
                source = bundled
            } else {
                source = template.source ?? Self.newSource
            }
            initialRecipe = .latexmk(Typesetter.rootEngine(for: source, file: nil) ?? .pdfLaTeX)
        }
        untitled = Buffer(text: source, saved: source)
        text = source
        let large = source.utf8.count > 40_000
        manuscript = Manuscript(source, countWords: !large)
        recipe = initialRecipe
        rootStates[activeRoot] = RootBuildState(recipe: initialRecipe)
        if large {
            scheduleManuscriptRefresh(for: source, revision: textRevision, delay: .zero)
        }
        indexProject()
        watchDiskPreview()
        refreshSkillInstallStatus()
    }

    private func setPreview(_ preview: PDFPreviewSnapshot?) {
        guard documentPreview !== preview else { return }
        let changedPDF = documentPreview?.data != preview?.data
        documentPreview = preview
        if changedPDF {
            pdfRevision &+= 1
        }
    }

    private func watchDiskPreview() {
        diskPreviewTask?.cancel()
        guard let source = activeRoot else { return }
        diskPreviewTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.refreshDiskPreview(for: source)
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func refreshDiskPreview(for source: URL) async {
        guard buildState != .running else { return }
        let previous = diskRevisions[source]
        let displayed = documentPreview
        let selectedFile = active
        let savedSource = selectedFile.flatMap { buffers[$0]?.saved }
        let selectedRevision = textRevision
        let activeName = selectedFile.map(relativeName)
        let rootName = mainFile.map(relativeName)
        let externalMacros = externalIndex.previewMacroSources
        let otherSources = buffers.compactMap { file, buffer in
            file == selectedFile || !EditorMath.supportsPreview(for: file) ? nil : (relativeName(file), buffer.text)
        }
        let prepareMath = selectedFile.map(EditorMath.supportsPreview) ?? false
        typealias Reload = (text: String, math: TeXMathMap?, definitions: [String: PreviewMacroDefinition])
        let result = await Task.detached(priority: .utility) { () -> (PDFDiskRevision, PDFPreviewSnapshot?, Reload?)? in
            let revision = PDFDiskRevision(source: source)
            guard revision != previous else { return nil }
            // A sidecar can change before the PDF does. Keep the map already paired with those bytes.
            if displayed?.syncDocument != nil, let previous, revision.stamp == previous.stamp { return nil }
            do {
                let snapshot = try revision.snapshot(source: source, previous: previous)
                guard let selectedFile, let sync = snapshot?.syncDocument,
                      let stamp = PDFDiskRevision.FileStamp(selectedFile),
                      let text = sync.sourceText(at: selectedFile), text != savedSource else {
                    return (revision, snapshot, nil)
                }
                let math = prepareMath ? TeXMathMap(text) : nil
                let definitions: [String: PreviewMacroDefinition]
                if let math, let activeName {
                    var sources = externalMacros
                    for (name, text) in otherSources {
                        sources[name] = PreviewMacroSource(in: TeXStructure.code(in: text))
                    }
                    sources[activeName] = PreviewMacroSource(in: math.code as String)
                    definitions = PreviewMacroSource.resolveDefinitions(in: sources, root: rootName, active: activeName)
                } else {
                    definitions = [:]
                }
                guard stamp == PDFDiskRevision.FileStamp(selectedFile), revision == PDFDiskRevision(source: source) else { return nil }
                return (revision, snapshot, (text, math, definitions))
            } catch {
                return nil
            }
        }.value
        guard !Task.isCancelled, source == activeRoot, buildState != .running, documentPreview === displayed,
              let (revision, snapshot, reload) = result else { return }
        diskRevisions[source] = revision
        if let snapshot {
            setPreview(snapshot)
            rootStates[source]?.preview = snapshot
            if let selectedFile, selectedFile == active, selectedRevision == textRevision,
               buffers[selectedFile]?.isDirty == false, let reload {
                reloadedMath = reload.math.map { (textRevision &+ 1, $0, reload.definitions) }
                _ = activateBuffer(selectedFile, refreshedSource: reload.text)
            }
        }
    }

    private func updatePDFTextStatistics() {
        pdfTextStatisticsTask?.cancel()
        pdfTextStatistics = nil
        guard let pdfData else { return }
        let revision = pdfRevision
        pdfTextStatisticsTask = Task.detached(priority: .utility) { [weak self] in
            let statistics = PDFTextStatistics(data: pdfData)
            await self?.publishPDFTextStatistics(statistics, revision: revision)
        }
    }

    private func publishPDFTextStatistics(_ statistics: PDFTextStatistics, revision: UInt64) {
        guard !Task.isCancelled, revision == pdfRevision else { return }
        pdfTextStatistics = statistics
    }

    var mainFile: URL? { activeRoot ?? projectEntry }

    private var savedUntitled: URL?
    private var projectEntry: URL? { root ?? savedUntitled }

    var title: String {
        if let file = mainFile { return file.deletingPathExtension().lastPathComponent }
        return isExample ? "Notes on the Shape of a Manuscript" : "未命名文稿"
    }

    var fileName: String { active?.lastPathComponent ?? (isExample ? "example.tex" : "未命名.tex") }
    var undoManager: UndoManager { active.flatMap { buffers[$0]?.undoManager } ?? untitled.undoManager }
    var pdfData: Data? { documentPreview?.data }
    var canExport: Bool { pdfData != nil }
    var syncDocument: SyncTeXDocument? { documentPreview?.syncDocument }

    var cursor: (line: Int, column: Int) {
        let source = text as NSString
        let offset = min(selection.location, source.length)
        if let cachedCursor, cachedCursor.revision == textRevision, cachedCursor.location == offset {
            return (cachedCursor.line, cachedCursor.column)
        }
        var line = 1
        var lineStart = 0
        var previousWasCR = false
        let chunkSize = 4096
        var buffer = [unichar](repeating: 0, count: chunkSize)
        var position = 0
        while position < offset {
            let count = min(chunkSize, offset - position)
            source.getCharacters(&buffer, range: NSRange(location: position, length: count))
            for index in 0..<count {
                let char = buffer[index]
                if char == 13 {
                    line += 1
                    lineStart = position + index + 1
                    previousWasCR = true
                } else if char == 10 {
                    if !previousWasCR {
                        line += 1
                    }
                    lineStart = position + index + 1
                    previousWasCR = false
                } else {
                    previousWasCR = false
                }
            }
            position += count
        }
        let lineLength = max(0, offset - lineStart)
        let column = lineLength == 0 ? 1 : source.substring(with: NSRange(location: lineStart, length: lineLength)).count + 1
        cachedCursor = (textRevision, offset, line, column)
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

    func edit(_ source: String, knownChanged: Bool = false) {
        if !knownChanged, source == text { return }
        text = source
        textRevision &+= 1
        let revision = textRevision
        if let active {
            buffers[active]?.text = source
            buffers[active]?.revision = revision
        } else {
            untitled.text = source
            untitled.revision = revision
        }
        refreshDirty(updateWindowChrome: false)
        scheduleManuscriptRefresh(for: source, revision: revision, delay: .milliseconds(220))
        if totalIndexedBufferBytes() > 40_000 {
            scheduleIndexRefresh(for: source, revision: revision, delay: .milliseconds(250))
        }
    }

    private func scheduleManuscriptRefresh(for source: String, revision: UInt64, delay: Duration) {
        outlineTask?.cancel()
        outlineTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let parsed = await Task.detached(priority: .utility) {
                Manuscript(source)
            }.value
            guard !Task.isCancelled, let self, self.textRevision == revision else { return }
            self.manuscript = parsed
        }
    }

    private func totalIndexedBufferBytes() -> Int {
        text.utf8.count + buffers.reduce(0) { $0 + ($1.key == active ? 0 : $1.value.text.utf8.count) }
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
        if let cachedIndex, cachedIndex.revision == textRevision { return cachedIndex.index }
        if totalIndexedBufferBytes() > 40_000 {
            scheduleIndexRefresh(for: text, revision: textRevision, delay: cachedIndex == nil ? .zero : .milliseconds(250))
            return cachedIndex?.index ?? externalIndex
        }
        let activeName = active.map(relativeName) ?? fileName
        let built = Self.buildCompletionIndex(
            source: text,
            activeName: activeName,
            isBibliography: active?.pathExtension.lowercased() == "bib",
            rootName: mainFile.map(relativeName),
            externalIndex: externalIndex,
            otherBuffers: buffers.compactMap { file, buffer in
                file == active ? nil : (relativeName(file), buffer.text, file.pathExtension.lowercased() == "bib")
            }
        )
        cachedIndex = (textRevision, built.index, built.previewMacros)
        return built.index
    }

    private func scheduleIndexRefresh(for source: String, revision: UInt64, delay: Duration) {
        if indexRefreshTask != nil, indexRefreshRevision == revision, delay > .zero { return }
        indexRefreshTask?.cancel()
        indexRefreshRevision = revision
        let external = externalIndex
        let activeURL = active
        let activeName = activeURL.map(relativeName) ?? fileName
        let isBib = activeURL?.pathExtension.lowercased() == "bib"
        let rootName = mainFile.map(relativeName)
        let otherBuffers = buffers.compactMap { file, buffer in
            file == activeURL ? nil : (relativeName(file), buffer.text, file.pathExtension.lowercased() == "bib")
        }
        indexRefreshTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let built = await Task.detached(priority: .utility) {
                Self.buildCompletionIndex(
                    source: source,
                    activeName: activeName,
                    isBibliography: isBib,
                    rootName: rootName,
                    externalIndex: external,
                    otherBuffers: otherBuffers
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.indexRefreshTask = nil
            self.indexRefreshRevision = nil
            guard self.textRevision == revision else { return }
            let macrosChanged = self.cachedIndex?.previewMacros != built.previewMacros
            self.cachedIndex = (revision, built.index, built.previewMacros)
            if macrosChanged {
                self.editor?.math?.refreshPreview()
            }
        }
    }

    nonisolated private static func buildCompletionIndex(
        source: String,
        activeName: String,
        isBibliography: Bool,
        rootName: String?,
        externalIndex: TeXIndex,
        otherBuffers: [(name: String, text: String, bibliography: Bool)]
    ) -> (index: TeXIndex, previewMacros: [String: PreviewMacroDefinition]) {
        var result = externalIndex
        for buffer in otherBuffers {
            result.read(buffer.text, name: buffer.name, bibliography: buffer.bibliography)
        }
        result.read(source, name: activeName, bibliography: isBibliography)
        let macros = PreviewMacroSource.resolveDefinitions(in: result.previewMacroSources, root: rootName, active: activeName)
        return (result, macros)
    }

    func previewMacroDefinitions() -> [String: PreviewMacroDefinition] {
        _ = completionIndex()
        if let reloadedMath, reloadedMath.revision == textRevision, cachedIndex?.revision != textRevision {
            return reloadedMath.definitions
        }
        return cachedIndex?.previewMacros ?? [:]
    }

    func previewMacros() -> [String: String] {
        previewMacroDefinitions().mapValues(\.replacement)
    }

    private func indexProject() {
        indexingTask?.cancel()
        indexRefreshTask?.cancel()
        indexRefreshTask = nil
        indexRefreshRevision = nil
        cachedIndex = nil
        guard let folder = mainFile?.deletingLastPathComponent() else { return }
        indexedFolder = folder
        let sources = files.filter { Self.isEditableSource($0) && buffers[$0] == nil }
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
        guard canOpenProjectFile(file) else { return false }
        return activateBuffer(file.standardizedFileURL)
    }

    private func canOpenProjectFile(_ file: URL) -> Bool {
        guard Self.isEditableSource(file) else {
            statusMessage = Self.unsupportedFileMessage
            return false
        }
        if statusMessage == Self.unsupportedFileMessage { statusMessage = nil }
        return true
    }

    private func activateBuffer(_ file: URL, refreshedSource: String? = nil) -> Bool {
        let refresh = refreshedSource.flatMap { $0 != buffers[file]?.saved ? $0 : nil }
        guard file != active || refresh != nil else { return true }
        do {
            if let refresh {
                let previous = buffers[file]?.selection ?? NSRange(location: 0, length: 0)
                let length = (refresh as NSString).length
                let start = min(previous.location, length)
                buffers[file] = Buffer(text: refresh, saved: refresh)
                buffers[file]?.selection = NSRange(location: start, length: min(previous.length, length - start))
            } else if buffers[file] == nil {
                let input = try String(contentsOf: file, encoding: .utf8)
                buffers[file] = Buffer(text: input, saved: input)
            }
            guard let buffer = buffers[file] else { return false }
            outlineTask?.cancel()
            active = file
            if !files.contains(file) { refreshProjectFiles(notify: false) }
            text = buffer.text
            textRevision &+= 1
            selection = buffer.selection
            let large = text.utf8.count > 40_000
            manuscript = Manuscript(text, countWords: !large)
            if large {
                scheduleManuscriptRefresh(for: text, revision: textRevision, delay: .zero)
            }
            let previousRoot = activeRoot
            switchCompilationRoot(for: file)
            refreshDirty()
            syntaxIssues = []
            if refresh != nil || indexedFolder != mainFile?.deletingLastPathComponent() {
                indexProject()
            } else if previousRoot != activeRoot {
                indexRefreshTask?.cancel()
                indexRefreshTask = nil
                indexRefreshRevision = nil
                cachedIndex = nil
            }
            revealRange = selection
            revealIndicator = nil
            editorRevision += 1
            return true
        } catch {
            present(error)
            return false
        }
    }

    private func refreshActiveRootIfNeeded() {
        guard let active else { return }
        switchCompilationRoot(for: active)
    }

    private func switchCompilationRoot(for file: URL) {
        let nextRoot = Self.resolveCompilationRoot(for: file, buffers: buffers, files: files, fallback: activeRoot ?? root)
        guard nextRoot != activeRoot else { return }
        saveActiveRootState()
        activeRoot = nextRoot
        if rootStates[nextRoot] == nil {
            let rootSource = buffers[nextRoot]?.text ?? (try? String(contentsOf: nextRoot, encoding: .utf8)) ?? ""
            let defaultRecipe = TeXRecipe.latexmk(Typesetter.rootEngine(for: rootSource, file: nextRoot) ?? .xeLaTeX)
            rootStates[nextRoot] = RootBuildState(
                buildState: compilingRoots.contains(nextRoot) ? .running : .ready,
                recipe: defaultRecipe
            )
        }
        guard let saved = rootStates[nextRoot] else { return }
        buildState = saved.buildState
        buildDuration = saved.buildDuration
        product = saved.product
        if pdfData != saved.preview?.data {
            page = 0
            pageCount = 0
        }
        setPreview(saved.preview)
        log = saved.log
        recipe = saved.recipe
        watchDiskPreview()
        window?.title = title
        window?.representedURL = mainFile
    }

    private func saveActiveRootState() {
        rootStates[activeRoot] = RootBuildState(
            buildState: buildState,
            buildDuration: buildDuration,
            product: product,
            preview: documentPreview,
            log: log,
            recipe: recipe
        )
    }

    func relativeName(_ url: URL) -> String {
        guard let folder = projectDirectory?.path,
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

    @discardableResult
    func navigate(to file: URL?, line: Int, column: Int = 1, indicating: Bool = true) -> Bool {
        if let file {
            let normalized = file.standardizedFileURL
            if normalized != active {
                guard openBuffer(normalized) else { return false }
            }
        }
        let targetLine = max(1, line)
        let lineRange = sourceLine(targetLine)
        let source = text as NSString
        var caret = lineRange.location
        if column > 1 && lineRange.length > 0 {
            let lineText = source.substring(with: lineRange)
            let clamped = min(column - 1, lineText.count)
            let utf16Offset = lineText.prefix(clamped).utf16.count
            caret = min(lineRange.location + utf16Offset, NSMaxRange(lineRange))
        }
        jump(to: caret, indicator: indicating && lineRange.length > 0 ? lineRange : nil)
        window?.makeFirstResponder(editor)
        return true
    }

    func bufferText(for file: URL? = nil) -> String? {
        guard let file else { return text }
        let normalized = file.standardizedFileURL
        if normalized == active { return text }
        if let buffered = buffers[normalized]?.text { return buffered }
        return try? String(contentsOf: normalized, encoding: .utf8)
    }

    func lineRange(from startLine: Int, to endLine: Int, in sourceText: String) -> NSRange {
        let source = sourceText as NSString
        let safeStart = max(1, startLine)
        let safeEnd = max(safeStart, endLine)
        var startOffset = 0
        for _ in 1..<safeStart {
            guard startOffset < source.length else { break }
            startOffset = NSMaxRange(source.lineRange(for: NSRange(location: startOffset, length: 0)))
        }
        var endOffset = startOffset
        for _ in safeStart..<safeEnd {
            guard endOffset < source.length else { break }
            endOffset = NSMaxRange(source.lineRange(for: NSRange(location: endOffset, length: 0)))
        }
        if endOffset < source.length {
            endOffset = NSMaxRange(source.lineRange(for: NSRange(location: endOffset, length: 0)))
        } else if startOffset < source.length && endOffset == startOffset {
            endOffset = NSMaxRange(source.lineRange(for: NSRange(location: startOffset, length: 0)))
        }
        return NSRange(location: startOffset, length: max(0, endOffset - startOffset))
    }

    enum BufferEditTarget {
        case lines(start: Int, end: Int)
        case selection
        case cursor
        case range(offset: Int, length: Int)
    }

    func applyBridgeEdit(file: URL? = nil, target: BufferEditTarget, replacement: String) throws -> (file: String, newSelectionLine: Int, newSelectionColumn: Int) {
        if let file {
            let normalized = file.standardizedFileURL
            if normalized != active {
                guard openBuffer(normalized) else {
                    throw CocoaError(.fileReadNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "无法打开文件 \(normalized.path)"])
                }
            }
        }
        guard let editor else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "当前窗口的编辑器尚未就绪。"])
        }
        let currentSource = editor.string
        let totalLength = (currentSource as NSString).length
        let editRange: NSRange
        switch target {
        case .lines(let start, let end):
            editRange = lineRange(from: start, to: end, in: currentSource)
        case .selection:
            editRange = editor.selectedRange()
        case .cursor:
            editRange = NSRange(location: min(editor.selectedRange().location, totalLength), length: 0)
        case .range(let offset, let length):
            let clampedLoc = max(0, min(offset, totalLength))
            let clampedLen = max(0, min(length, totalLength - clampedLoc))
            editRange = NSRange(location: clampedLoc, length: clampedLen)
        }
        let newLength = (replacement as NSString).length
        editor.replace(editRange, with: replacement, caretOffset: newLength)
        let indicator = NSRange(location: editRange.location, length: min(newLength, (editor.string as NSString).length - editRange.location))
        if indicator.length > 0 {
            editor.showFindIndicator(for: indicator)
        }
        let pos = cursor
        return (active?.path ?? fileName, pos.line, pos.column)
    }

    func refreshSkillInstallStatus() {
        skillInstallStatus = AcademicSkillManager.installStatus(in: projectDirectory)
        if academicGlossaryURL == nil {
            academicGlossaryURL = AcademicSkillManager.discoveredGlossaries(in: projectDirectory).first
        }
    }

    @discardableResult
    func installAcademicSkill(target: SkillInstallTarget = .agents, into explicitDirectory: URL? = nil) -> Bool {
        let folder = explicitDirectory ?? projectDirectory
        let targetDir: URL
        if let folder {
            targetDir = folder
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.message = "选择要引入 academic-writing 与 yanye-editor Skill 的工作目录。"
            panel.prompt = "引入到此处"
            guard panel.runModal() == .OK, let picked = panel.url else { return false }
            targetDir = picked
        }
        do {
            _ = try AcademicSkillManager.installSkill(into: targetDir, target: target)
            skillInstallStatus = AcademicSkillManager.installStatus(in: projectDirectory ?? targetDir)
            statusMessage = "已引入学术写作 Skill 到 \(targetDir.lastPathComponent)/\(target.rawValue)"
            return true
        } catch {
            present(error)
            return false
        }
    }

    @discardableResult
    func runAcademicAudit(
        checks: [AcademicCheck]? = nil,
        scope: AcademicAuditScope? = nil,
        glossary: URL? = nil,
        explicitTarget: URL? = nil,
        showPanel: Bool = true
    ) async -> AcademicAuditReport? {
        if showPanel { showingAcademicAudit = true }
        academicAuditTask?.cancel()

        let activeChecks = checks ?? Array(selectedAcademicChecks)
        guard !activeChecks.isEmpty else {
            statusMessage = "请至少选择一项学术检查"
            return nil
        }
        let effectiveScope = scope ?? academicScope
        let effectiveGlossary = glossary ?? academicGlossaryURL

        // Resolve skill directory (prefer workspace copy if present, else bundled)
        guard let skillDir = AcademicSkillManager.resolveSkillDirectory(in: projectDirectory) else {
            statusMessage = "未找到内置的 academic-writing skill 资源"
            return nil
        }

        // Save clean project buffers if needed so multi-file TeX checks reflect latest edits
        var tempURL: URL?
        let targetFile: URL
        if let explicitTarget {
            targetFile = explicitTarget.standardizedFileURL
        } else if projectEntry != nil {
            if isDirty {
                let canAutoSave = !buffers.contains { url, buf in
                    buf.isDirty && (try? String(contentsOf: url, encoding: .utf8)) != buf.saved
                }
                if canAutoSave {
                    _ = save()
                }
            }
            let preferred = effectiveScope == .projectRoot ? (mainFile ?? active) : (active ?? mainFile)
            guard let resolved = preferred else { return nil }
            targetFile = resolved
        } else {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("YanYe-Audit-\(UUID().uuidString).tex")
            do {
                try text.write(to: tmp, atomically: true, encoding: .utf8)
                tempURL = tmp
                targetFile = tmp
            } catch {
                present(error)
                return nil
            }
        }

        runningAcademicAudit = true
        statusMessage = "正在运行学术写作检查…"

        let task = Task<AcademicAuditReport?, Never> {
            let rawReport = await AcademicAuditRunner.run(
                targetFile: targetFile,
                checks: activeChecks,
                glossaryURL: effectiveGlossary,
                skillDirectory: skillDir,
                projectDirectory: projectDirectory
            )
            // Remap temporary untitled path if needed
            let remappedResults = rawReport.results.map { res -> AcademicCheckResult in
                guard let tempURL else { return res }
                let mappedFindings = res.findings.map { f in
                    AcademicFinding(
                        id: f.id, check: f.check, kind: f.kind, severity: f.severity,
                        filePath: f.filePath == tempURL.path ? nil : f.filePath,
                        line: f.line, endLine: f.endLine, token: f.token,
                        excerpt: f.excerpt, message: f.message, suggestion: f.suggestion
                    )
                }
                return AcademicCheckResult(
                    check: res.check, exitCode: res.exitCode, candidateCount: res.candidateCount,
                    findings: mappedFindings, output: res.output, errorMessage: res.errorMessage
                )
            }
            let report = AcademicAuditReport(
                runDate: rawReport.runDate,
                targetPath: tempURL != nil ? fileName : rawReport.targetPath,
                skillSourcePath: rawReport.skillSourcePath,
                results: remappedResults
            )
            if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
            return report
        }
        academicAuditTask = task
        let report = await task.value
        runningAcademicAudit = false
        guard !Task.isCancelled, let report else { return nil }
        academicReport = report
        let count = report.findings.count
        statusMessage = count == 0 ? "学术检查完成：未发现候选项" : "学术检查完成：发现 \(count) 处待复核"
        return report
    }

    func academicPrompt(for checks: [AcademicCheck]) -> String {
        let targetFile = (academicScope == .projectRoot ? (mainFile ?? active) : (active ?? mainFile))
        let targetPath = targetFile?.path ?? fileName
        let skillPath = AcademicSkillManager.resolveSkillDirectory(in: projectDirectory)?.path
        return AcademicPromptBuilder.prompt(
            for: checks,
            targetPath: targetPath,
            projectDirectory: projectDirectory?.path,
            skillDirectory: skillPath,
            glossaryPath: academicGlossaryURL?.path,
            report: academicReport
        )
    }

    func academicPrompt(for finding: AcademicFinding) -> String {
        let targetFile = finding.filePath.map { URL(fileURLWithPath: $0) } ?? active ?? mainFile
        let targetPath = targetFile?.path ?? fileName
        let skillPath = AcademicSkillManager.resolveSkillDirectory(in: projectDirectory)?.path
        var surrounding: String?
        if let line = finding.line, let content = bufferText(for: targetFile) {
            let lines = content.components(separatedBy: .newlines)
            let start = max(1, line - 5)
            let end = min(lines.count, (finding.endLine ?? line) + 5)
            if start <= end, !lines.isEmpty {
                surrounding = (start...end).map { "\($0): \(lines[$0 - 1])" }.joined(separator: "\n")
            }
        }
        return AcademicPromptBuilder.prompt(
            for: finding,
            targetPath: targetPath,
            projectDirectory: projectDirectory?.path,
            skillDirectory: skillPath,
            surroundingExcerpt: surrounding
        )
    }

    func copyAcademicPrompt(for checks: [AcademicCheck], label: String? = nil) {
        let prompt = academicPrompt(for: checks)
        let title = label ?? (checks.count == 1 ? checks[0].title : "已选 \(checks.count) 项学术检查")
        copyToPasteboard(prompt, message: "已复制「\(title)」AI 提示词")
    }

    func copyAcademicPrompt(for finding: AcademicFinding) {
        let prompt = academicPrompt(for: finding)
        let lineTag = finding.line.map { "L\($0)" } ?? finding.check.title
        copyToPasteboard(prompt, message: "已复制 \(lineTag) AI 提示词")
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
                untitled.savedRevision = untitled.revision
                untitled.savedUTF8Count = untitled.saved.utf8.count
                savedUntitled = url
                collapsedOutlineByFile[url] = collapsedOutlineByFile.removeValue(forKey: nil)
                active = url
                buffers[url] = untitled
                let resolvedMain = Self.resolveCompilationRoot(for: url, buffers: buffers, files: [url], fallback: url)
                if let untitledState = rootStates.removeValue(forKey: nil) {
                    rootStates[resolvedMain] = untitledState
                }
                activeRoot = resolvedMain
                watchDiskPreview()
                projectFileTree = ProjectFileTree(in: resolvedMain.deletingLastPathComponent(), including: [resolvedMain, url])
                indexProject()
                refreshDirty()
                refreshSkillInstallStatus()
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
                buffers[url]?.savedRevision = buffer.revision
                buffers[url]?.savedUTF8Count = buffer.text.utf8.count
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
        refreshActiveRootIfNeeded()
        let targetRoot = mainFile
        guard !compilingRoots.contains(targetRoot) else { return }
        if projectEntry != nil, isDirty, !save() { return }
        let source: String
        if let targetRoot {
            source = buffers[targetRoot]?.text ?? (try? String(contentsOf: targetRoot, encoding: .utf8)) ?? text
        } else {
            source = text
        }
        let recipe = recipe
        let started = Date()
        showingPreview = true
        compilingRoots.insert(targetRoot)
        buildState = .running
        buildDuration = nil
        statusMessage = nil
        saveActiveRootState()
        Task { [weak self] in
            let (result, diskRevision) = await Task.detached(priority: .userInitiated) {
                let diskRevision = targetRoot.map(PDFDiskRevision.init(source:))
                let result = Typesetter.compile(source: source, file: targetRoot, recipe: recipe)
                return (result, diskRevision)
            }.value
            guard let self, self.compilingRoots.remove(targetRoot) != nil else { return }
            var state = self.rootStates[targetRoot] ?? RootBuildState(recipe: recipe)
            state.log = result.log
            if let output = result.product {
                state.product = output
                state.preview = output.preview
                state.buildState = .success
                state.buildDuration = Date().timeIntervalSince(started)
                if let targetRoot { self.diskRevisions[targetRoot] = diskRevision }
            } else {
                state.buildState = .failed
            }
            self.rootStates[targetRoot] = state

            if self.activeRoot == targetRoot {
                self.log = state.log
                if let output = result.product {
                    self.product = output
                    self.setPreview(output.preview)
                    self.buildState = .success
                    self.buildDuration = state.buildDuration
                } else {
                    self.buildState = .failed
                    self.showingLog = true
                }
            } else if let name = targetRoot?.lastPathComponent {
                self.statusMessage = result.product != nil ? "\(name) 排版完成" : "\(name) 排版失败"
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

    func compileFile(_ url: URL) {
        if openBuffer(url) {
            window?.makeFirstResponder(editor)
            compile()
        }
    }

    func openInNewWindow(_ url: URL) {
        guard canOpenProjectFile(url) else { return }
        openFileInNewWindow?(url.standardizedFileURL)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url.standardizedFileURL])
    }

    func revealProjectFolderInFinder() {
        guard let folder = projectDirectory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    func copyPath(_ url: URL) {
        copyToPasteboard(url.standardizedFileURL.path, message: "已复制路径")
    }

    func copyRelativePath(_ url: URL) {
        copyToPasteboard(relativeName(url.standardizedFileURL), message: "已复制相对路径")
    }

    private func copyToPasteboard(_ value: String, message: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        statusMessage = message
    }

    func refreshProjectFiles(notify: Bool = true) {
        guard let folder = projectDirectory else { return }
        let required = [projectEntry ?? mainFile, active, mainFile].compactMap { $0 }
        let openFiles = buffers.keys.filter { FileManager.default.fileExists(atPath: $0.path) }
        let refreshed = ProjectFileTree(in: folder, including: required + openFiles)
        let filesChanged = files != refreshed.files
        if projectFileTree != refreshed { projectFileTree = refreshed }
        if filesChanged || notify { indexProject() }
        if notify { statusMessage = "已刷新文件列表" }
    }

    func toggleProjectFolder(_ url: URL) {
        if expandedProjectFolders.contains(url) {
            expandedProjectFolders.remove(url)
        } else {
            expandedProjectFolders.insert(url)
        }
    }

    func promptCreateFile(in directory: URL? = nil) {
        guard let folder = (directory ?? projectDirectory)?.standardizedFileURL else { return }
        let alert = NSAlert()
        alert.messageText = "新建文件"
        alert.informativeText = "输入文件名（未填写扩展名时默认添加 .tex）。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "untitled.tex"
        alert.accessoryView = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard runSheetOrModal(alert) == .alertFirstButtonReturn else { return }
        do {
            let created = try createFile(named: field.stringValue, in: folder)
            if openBuffer(created) { window?.makeFirstResponder(editor) }
        } catch {
            present(error)
        }
    }

    @discardableResult
    func createFile(named rawName: String, in directory: URL) throws -> URL {
        let trimmed = try validatedFileName(rawName)
        let fileName = (trimmed as NSString).pathExtension.isEmpty ? trimmed + ".tex" : trimmed
        let target = directory.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "已存在同名文件“\(fileName)”。"])
        }
        try "".write(to: target, atomically: true, encoding: .utf8)
        refreshProjectFiles(notify: false)
        return target
    }

    func promptRenameFile(_ url: URL) {
        let url = url.standardizedFileURL
        guard !compilingRoots.contains(url) else {
            statusMessage = "正在排版此文件，请稍后再重命名"
            return
        }
        let alert = NSAlert()
        alert.messageText = "重命名“\(url.lastPathComponent)”"
        alert.informativeText = "输入新的文件名。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = url.lastPathComponent
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async {
            let stemLength = (url.deletingPathExtension().lastPathComponent as NSString).length
            if stemLength > 0 {
                field.currentEditor()?.selectedRange = NSRange(location: 0, length: stemLength)
            }
        }
        guard runSheetOrModal(alert) == .alertFirstButtonReturn else { return }
        do {
            _ = try renameFile(url, to: field.stringValue)
            window?.makeFirstResponder(editor)
        } catch {
            present(error)
        }
    }

    @discardableResult
    func renameFile(_ url: URL, to rawName: String) throws -> URL {
        let url = url.standardizedFileURL
        guard !compilingRoots.contains(url) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "正在排版此文件，请稍后再重命名。"])
        }
        let newName = try validatedFileName(rawName)
        let target = url.deletingLastPathComponent().appendingPathComponent(newName, isDirectory: false).standardizedFileURL
        guard target != url else { return url }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "已存在同名文件“\(newName)”。"])
        }
        try FileManager.default.moveItem(at: url, to: target)
        if let buffer = buffers.removeValue(forKey: url) {
            buffers[target] = buffer
        }
        if let collapsed = collapsedOutlineByFile.removeValue(forKey: url) {
            collapsedOutlineByFile[target] = collapsed
        }
        if let state = rootStates.removeValue(forKey: url) {
            rootStates[target] = state
        }
        if root == url { root = target }
        if savedUntitled == url { savedUntitled = target }
        if activeRoot == url { activeRoot = target }
        if active == url { active = target }
        refreshProjectFiles(notify: false)
        refreshActiveRootIfNeeded()
        watchDiskPreview()
        refreshDirty()
        indexProject()
        window?.title = title
        window?.representedURL = mainFile
        return target
    }

    func promptTrashFile(_ url: URL) {
        let url = url.standardizedFileURL
        guard !compilingRoots.contains(url) else {
            statusMessage = "正在排版此文件，请稍后再删除"
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "将“\(url.lastPathComponent)”移到废纸篓？"
        alert.informativeText = buffers[url]?.isDirty == true
            ? "此文件还有未保存的修改，移到废纸篓后将无法保留这些修改。"
            : "你可以在废纸篓中恢复此文件。"
        alert.addButton(withTitle: "移到废纸篓")
        alert.addButton(withTitle: "取消")
        guard runSheetOrModal(alert) == .alertFirstButtonReturn else { return }
        do {
            try performTrashFile(url)
        } catch {
            present(error)
        }
    }

    func performTrashFile(_ url: URL) throws {
        let url = url.standardizedFileURL
        guard !compilingRoots.contains(url) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "正在排版此文件，请稍后再删除。"])
        }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        buffers.removeValue(forKey: url)
        collapsedOutlineByFile.removeValue(forKey: url)
        let nextSource = files.first { $0 != url && Self.isEditableSource($0) }
        if savedUntitled == url { savedUntitled = nextSource }
        if root == url { root = nextSource }
        if active == url {
            if let nextSource {
                _ = openBuffer(nextSource)
            } else {
                active = nil
                activeRoot = nil
                text = ""
                textRevision &+= 1
                selection = NSRange(location: 0, length: 0)
                manuscript = Manuscript("")
                syntaxIssues = []
                product = nil
                setPreview(nil)
                editorRevision += 1
            }
        } else if activeRoot == url {
            activeRoot = nil
            refreshActiveRootIfNeeded()
        }
        rootStates.removeValue(forKey: url)
        diskRevisions.removeValue(forKey: url)
        refreshProjectFiles(notify: false)
        watchDiskPreview()
        refreshDirty()
        indexProject()
        window?.title = title
        window?.representedURL = mainFile
    }

    private func validatedFileName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains(":"), !trimmed.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "文件名无效，不能包含路径分隔符或为空。"])
        }
        return trimmed
    }

    private func runSheetOrModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
        alert.runModal()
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
        guard let snapshot = documentPreview, let document = snapshot.syncDocument else {
            statusMessage = "当前 PDF 缺少同步信息，请在砚页排版"
            return
        }
        showingPreview = true
        let file = active == savedUntitled && document.isTemporarySource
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
            let matches = await Task.detached { () -> [Typesetter.ForwardMatch]? in
                guard document.sourceText(at: file) == buffer else { return nil }
                return Typesetter.forwardMatches(document, file: file, line: lineNumber, column: column)
            }.value
            guard !Task.isCancelled, let self, self.documentPreview === snapshot, self.active == activeFile,
                  self.text == buffer else { return }
            guard let matches else {
                self.statusMessage = "源稿与当前 PDF 版本不同，请重新排版"
                return
            }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            if self.preview?.loadedPreviewRevision == self.pdfRevision,
               self.preview?.locate(matches, text: query, displayMath: display) == true {
                self.statusMessage = nil
            } else {
                self.statusMessage = "无法确认此处在 PDF 中的位置"
            }
        }
    }

    func syncToSource(_ location: Typesetter.PDFLocation, text query: PDFSyncText.ReverseQuery? = nil) {
        reverseSyncTask?.cancel()
        guard let snapshot = documentPreview, let document = snapshot.syncDocument else {
            statusMessage = "当前 PDF 缺少同步信息，请在砚页排版"
            return
        }
        reverseSyncTask = Task { [weak self] in
            let result = await Task.detached { () -> (Typesetter.SourceLocation, String?)? in
                guard let location = Typesetter.reverse(document, location: location) else { return nil }
                return (location, document.sourceText(at: location.file))
            }.value
            guard !Task.isCancelled, let self, self.documentPreview === snapshot else { return }
            guard let (source, compiledText) = result else {
                self.statusMessage = "此处没有对应的源稿位置"
                return
            }
            guard let compiledText else {
                self.statusMessage = "源稿与当前 PDF 版本不同，请重新排版"
                return
            }
            let temporaryRoot = document.isTemporarySource &&
                source.file.resolvingSymlinksInPath() == document.source.resolvingSymlinksInPath()
            if temporaryRoot {
                let buffer = self.savedUntitled.flatMap { self.buffers[$0]?.text } ?? self.untitled.text
                guard buffer == compiledText else {
                    self.statusMessage = "源稿与当前 PDF 版本不同，请重新排版"
                    return
                }
                if let file = self.savedUntitled, !self.openBuffer(file) { return }
            } else {
                let file = source.file
                if let buffer = self.buffers[file], buffer.isDirty, buffer.text != compiledText {
                    self.statusMessage = "源稿有未排版的修改，请重新排版"
                    return
                }
                guard self.activateBuffer(file, refreshedSource: compiledText) else { return }
            }
            let line = self.sourceLine(source.line)
            let landscapeEnd = PDFSyncText.ReverseQuery.closesLandscape((self.text as NSString).substring(with: line))
            let match = query.flatMap { query in
                let math = self.editor?.math?.syncContext(for: self.text) ?? (landscapeEnd ? TeXMathMap(self.text) : nil)
                return math.flatMap { query.match(near: line, math: $0, macros: self.previewMacros()) }
            }
            if match == nil && landscapeEnd {
                self.statusMessage = "此处没有对应的源稿位置"
                return
            }
            self.window?.makeFirstResponder(self.editor)
            if let match {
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
        pdfTextStatisticsTask?.cancel()
        academicAuditTask?.cancel()
        diskPreviewTask?.cancel()
        compilingRoots.removeAll()
        product = nil
        documentPreview = nil
        rootStates.removeAll()
    }

    private func refreshDirty(updateWindowChrome: Bool = true) {
        let dirty = projectEntry == nil ? untitled.isDirty : buffers.values.contains(where: \.isDirty)
        let dirtyChanged = isDirty != dirty
        if dirtyChanged {
            isDirty = dirty
            window?.isDocumentEdited = dirty
        }
        if updateWindowChrome || dirtyChanged {
            window?.title = title
            window?.representedURL = mainFile
        }
    }

    private func present(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private static func resolveRoot(_ file: URL, source: String) -> URL {
        guard let path = TeXDirective.value("root", in: source) else { return file }
        return URL(fileURLWithPath: path, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
    }

    static func resolveCompilationRoot(for file: URL, buffers: [URL: Buffer], files: [URL], fallback: URL?) -> URL {
        let file = file.standardizedFileURL
        let source = buffers[file]?.text ?? (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if let directive = TeXDirective.value("root", in: source) {
            return URL(fileURLWithPath: directive, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
        }
        let isTeX = file.pathExtension.lowercased() == "tex"
        if isTeX, TeXStructure.hasDocumentClass(in: source) {
            return file
        }
        if isTeX {
            var candidates: [URL] = []
            var seen = Set<URL>()
            func add(_ url: URL?) {
                guard let url = url?.standardizedFileURL,
                      url != file,
                      url.pathExtension.lowercased() == "tex",
                      seen.insert(url).inserted else { return }
                candidates.append(url)
            }
            add(fallback)
            for url in files { add(url) }
            for url in buffers.keys.sorted(by: { $0.path < $1.path }) { add(url) }

            for candidate in candidates {
                let text: String
                if let buffered = buffers[candidate]?.text {
                    text = buffered
                } else {
                    let size = (try? candidate.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
                    guard size <= 512_000, let disk = try? String(contentsOf: candidate, encoding: .utf8) else { continue }
                    text = disk
                }
                guard TeXStructure.hasDocumentClass(in: text),
                      includes(text, candidateDirectory: candidate.deletingLastPathComponent(), target: file) else { continue }
                return candidate
            }
        }
        if let fallback {
            let fallbackSource = buffers[fallback]?.text ?? (try? String(contentsOf: fallback, encoding: .utf8)) ?? ""
            if TeXStructure.hasDocumentClass(in: fallbackSource) || TeXDirective.value("root", in: fallbackSource) != nil {
                return Self.resolveRoot(fallback, source: fallbackSource)
            }
        }
        return file
    }

    private static func includes(_ source: String, candidateDirectory: URL, target: URL) -> Bool {
        for raw in TeXStructure.includedTeXTargets(in: source) {
            let candidates = (raw as NSString).pathExtension.isEmpty ? [raw + ".tex", raw] : [raw]
            for candidate in candidates {
                let resolved = URL(fileURLWithPath: candidate, relativeTo: candidateDirectory).standardizedFileURL
                if resolved == target { return true }
            }
        }
        return false
    }

    private static func isEditableSource(_ file: URL) -> Bool {
        sourceExtensions.contains(file.pathExtension.lowercased())
    }
}
