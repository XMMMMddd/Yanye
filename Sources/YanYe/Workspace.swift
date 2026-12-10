import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class Workspace: ObservableObject {
    lazy var aiWriting = AIWriting(workspace: self)

    enum Navigation: String, CaseIterable {
        case outline = "大纲"
        case files = "文件"
        case git = "Git"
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
    private(set) var project: WorkspaceProject?
    private var projectState: WorkspaceProject.State?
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
    private(set) var revealCentered = false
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
            if navigation == .files, navigation != oldValue {
                refreshProjectFiles(notify: false)
                refreshGitStatus()
            } else if navigation == .git, navigation != oldValue {
                refreshGitStatus()
            }
        }
    }
    @Published private var collapsedOutlineByFile: [URL?: Set<ManuscriptOutline.Key>] = [:]
    @Published var showingOutline = true
    @Published var showingPreview = true
    @Published var showingAcademicAudit = false
    @Published var showingLog = false
    @Published private(set) var academicReport: AcademicAuditReport?
    @Published private(set) var academicReportError: String?
    @Published var academicScope: AcademicAuditScope = .projectRoot
    @Published var selectedAcademicChecks: Set<String> = []
    @Published private(set) var academicReviewProfile: AcademicReviewProfile?
    @Published private(set) var academicReviewProfileError: String?
    @Published var academicGlossaryURL: URL?
    @Published var skillInstallStatus: SkillInstallStatus = AcademicSkillManager.installStatus(in: nil)
    @Published private(set) var updatingAcademicSkill = false
    @Published var statusMessage: String?
    @Published var chordHint: String?
    @Published private(set) var syntaxIssues: [TeXStructure.Diagnostic] = []
    @Published private(set) var log = ""
    @Published private(set) var buildDiagnostic: TeXBuildDiagnostic?
    struct PDFViewport: Equatable {
        var page = 0
        var pageCount = 0
        var zoom = 100
    }

    @Published private(set) var pdfViewport = PDFViewport()
    var page: Int { pdfViewport.page }
    var pageCount: Int { pdfViewport.pageCount }
    var zoom: Int { pdfViewport.zoom }

    func updatePDFViewport(_ viewport: PDFViewport) {
        guard pdfViewport != viewport else { return }
        pdfViewport = viewport
    }
    @Published var gitSnapshot: GitSnapshot?
    @Published var gitBranches: [GitBranch] = []
    @Published var isRefreshingGit = false
    @Published var isPerformingGitAction = false
    @Published var activeFileLineDiff: GitLineDiff = .empty
    @Published var gitDiffPresentation: GitDiffPresentation?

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
        var diagnostic: TeXBuildDiagnostic?
        var recipe: TeXRecipe
    }

    var gitRefreshTask: Task<Void, Never>?
    var lineDiffTask: Task<Void, Never>?
    var lineDiffFile: URL?
    var activeFileBaseline: (url: URL, headOID: String?, content: String?)?
    var watchedGitStamp: (index: PDFDiskRevision.FileStamp?, head: PDFDiskRevision.FileStamp?)?
    var gitRefreshSerial: UInt64 = 0
    private var buffers: [URL: WorkspaceBuffer] = [:]
    private var untitled: WorkspaceBuffer
    private struct LineBookmark {
        let number: Int
        var file: URL?
        var offset: Int
        var storedAnchor: EditorSession.LineAnchor?
    }
    private var lineBookmarks: [LineBookmark] = []
    private var bookmarksNeedSaving = false
    private var outlineTask: Task<Void, Never>?
    private var indexingTask: Task<Void, Never>?
    private var indexRefreshTask: Task<Void, Never>?
    private var indexRefreshRevision: UInt64?
    private var reverseSyncTask: Task<Void, Never>?
    private var forwardSyncTask: Task<Void, Never>?
    private var pdfTextStatisticsTask: Task<Void, Never>?
    private var diskChangesTask: Task<Void, Never>?
    private var diskRevisions: [URL: PDFDiskRevision] = [:]
    private var checkedLegacyReviewFiles: Set<URL> = []
    private var academicReportRevision: (file: URL, stamp: PDFDiskRevision.FileStamp)?
    private var academicReviewProfileRevision: (skill: URL?, files: [PDFDiskRevision.Sidecar])?
    private(set) var reloadedMath: (revision: UInt64, map: TeXMathMap, definitions: [String: PreviewMacroDefinition])?
    private var activeRoot: URL?
    private var rootStates: [URL?: RootBuildState] = [:]
    private var compilingRoots: Set<URL?> = []
    private var indexedFolder: URL?
    private var externalIndex = TeXIndex()
    private var cachedIndex: (revision: UInt64, index: TeXIndex, previewMacros: [String: PreviewMacroDefinition])?
    private var cachedCursor: (revision: UInt64, location: Int, line: Int, column: Int)?

    init(file: URL? = nil, example: Bool = false, template: ManuscriptTemplate = .blank,
         project: WorkspaceProject? = nil, legacyEntry: URL? = nil) throws {
        let source: String
        let initialRecipe: TeXRecipe
        isExample = example
        self.project = project
        self.projectState = try project?.load()
        let hadProjectState = projectState != nil
        if let file {
            let file = file.standardizedFileURL
            guard Self.isEditableSource(file) else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: Self.unsupportedFileMessage])
            }
            source = try String(contentsOf: file, encoding: .utf8)
            root = file
            active = file
            let initialBuffer = WorkspaceBuffer(text: source, saved: source)
            buffers[file] = initialBuffer
            let directiveRoot = Self.resolveRoot(file, source: source)
            let initialTree = ProjectFileTree(in: project?.directory ?? directiveRoot.deletingLastPathComponent(), including: [directiveRoot, file])
            let resolvedMain = Self.resolveCompilationRoot(for: file, buffers: [file: initialBuffer],
                                                           files: initialTree.files, fallback: directiveRoot)
            projectFileTree = project != nil || initialTree.files.contains(resolvedMain)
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
        untitled = WorkspaceBuffer(text: source, saved: source)
        text = source
        let large = source.utf8.count > 40_000
        manuscript = Manuscript(source, countWords: !large)
        recipe = initialRecipe
        if let file = active {
            if let project, projectState == nil, let entry = project.path(for: file) {
                projectState = .init(version: 1, entry: entry)
            }
            restoreEditorView(for: file, source: source)
            selection = buffers[file]?.selection ?? selection
            let canonicalFile = file.resolvingSymlinksInPath()
            let bookmarks: [EditorSession.Bookmark]
            if let project, let state = projectState, hadProjectState {
                bookmarks = state.bookmarks.compactMap { mark in
                    project.url(for: mark.path).map { EditorSession.Bookmark(number: mark.number, file: $0, anchor: mark.anchor) }
                }
                expandedProjectFolders = Set(state.expandedFolders.compactMap(project.url(for:)))
            } else {
                let entryBookmarks = EditorSession.bookmarks(for: file)
                if let legacyEntry, legacyEntry != file {
                    let selectedBookmarks = EditorSession.bookmarks(for: legacyEntry)
                    let selectedNumbers = Set(selectedBookmarks.map(\.number))
                    bookmarks = entryBookmarks.filter { !selectedNumbers.contains($0.number) } + selectedBookmarks
                } else {
                    bookmarks = entryBookmarks
                }
                bookmarksNeedSaving = project != nil
            }
            lineBookmarks = bookmarks.map {
                let bookmarkFile = $0.file.resolvingSymlinksInPath() == canonicalFile ? file : $0.file.standardizedFileURL
                return LineBookmark(number: $0.number, file: bookmarkFile, offset: $0.anchor.offset, storedAnchor: $0.anchor)
            }
            resolveStoredBookmarks(in: file, source: source)
        }
        rootStates[activeRoot] = RootBuildState(recipe: initialRecipe)
        if large {
            scheduleManuscriptRefresh(for: source, revision: textRevision, delay: .zero)
        }
        indexProject()
        watchDiskChanges()
        refreshSkillInstallStatus()
        refreshGitStatus()
    }

    private func setPreview(_ preview: PDFPreviewSnapshot?) {
        guard documentPreview !== preview else { return }
        let changedPDF = documentPreview?.data != preview?.data
        documentPreview = preview
        if changedPDF {
            pdfRevision &+= 1
        }
    }

    private func watchDiskChanges() {
        diskChangesTask?.cancel()
        if let mainFile, checkedLegacyReviewFiles.insert(mainFile).inserted {
            AcademicAuditReport.migrateLegacyFile(for: mainFile)
        }
        refreshAcademicReport()
        guard activeRoot != nil || active != nil else { return }
        diskChangesTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refreshAcademicReport()
                if self?.showingAcademicAudit == true { self?.refreshSkillInstallStatus() }
                self?.checkGitDiskChanges()
                await self?.refreshActiveDiskSource()
                if !Task.isCancelled, let source = self?.activeRoot {
                    await self?.refreshDiskPreview(for: source)
                }
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private struct DiskSource: Sendable {
        let stamp: PDFDiskRevision.FileStamp
        let text: String

        init(_ file: URL, stamp: PDFDiskRevision.FileStamp? = nil) throws {
            let info = [NSURLErrorKey: file]
            guard let stamp = stamp ?? PDFDiskRevision.FileStamp(file) else {
                throw CocoaError(.fileReadNoSuchFile, userInfo: info)
            }
            self.stamp = stamp
            text = try String(contentsOf: file, encoding: .utf8)
            guard stamp == PDFDiskRevision.FileStamp(file) else { throw CocoaError(.fileReadUnknown, userInfo: info) }
        }
    }

    private func refreshActiveDiskSource() async {
        guard let file = active, let buffer = buffers[file], !buffer.isDirty,
              editor?.hasMarkedText() != true else { return }
        let selectedRevision = textRevision
        let activeName = relativeName(file)
        let rootName = mainFile.map(relativeName)
        let externalMacros = externalIndex.previewMacroSources
        let otherSources = buffers.compactMap { url, buffer in
            url == file || !EditorMath.supportsPreview(for: url) ? nil : (relativeName(url), buffer.text)
        }
        let saved = buffer.saved
        let checkedStamp = buffer.checkedDiskStamp
        let result = await Task.detached(priority: .utility) { () -> (DiskSource, TeXMathMap?, [String: PreviewMacroDefinition])? in
            guard let stamp = PDFDiskRevision.FileStamp(file), stamp != checkedStamp,
                  let disk = try? DiskSource(file, stamp: stamp) else { return nil }
            guard disk.text != saved, EditorMath.supportsPreview(for: file) else { return (disk, nil, [:]) }
            let math = TeXMathMap(disk.text)
            var sources = externalMacros
            for (name, text) in otherSources {
                sources[name] = PreviewMacroSource(in: TeXStructure.code(in: text))
            }
            sources[activeName] = PreviewMacroSource(in: math.code as String)
            let definitions = PreviewMacroSource.resolveDefinitions(in: sources, root: rootName, active: activeName)
            return (disk, math, definitions)
        }.value
        guard !Task.isCancelled, active == file, selectedRevision == textRevision, buffers[file]?.isDirty == false,
              editor?.hasMarkedText() != true, let (disk, math, definitions) = result,
              disk.stamp == PDFDiskRevision.FileStamp(file) else { return }
        if let math { reloadedMath = (textRevision &+ 1, math, definitions) }
        if activateBuffer(file, refreshedSource: disk.text) {
            buffers[file]?.checkedDiskStamp = disk.stamp
        }
    }

    private func refreshDiskPreview(for source: URL) async {
        guard buildState != .running else { return }
        let previous = diskRevisions[source]
        let displayed = documentPreview
        let project = project
        let result = await Task.detached(priority: .utility) { () -> (PDFDiskRevision, PDFPreviewSnapshot?)? in
            let external = PDFDiskRevision(source: source)
            let projectPDFs = project.map { Typesetter.projectPDFs(source: source, project: $0) } ?? []
            let revision = ([external] + projectPDFs.map { PDFDiskRevision(source: source, preview: $0) })
                .filter { $0.stamp != nil }
                .max { ($0.stamp?.modified ?? .distantPast) < ($1.stamp?.modified ?? .distantPast) } ?? external
            guard revision != previous else { return nil }
            // A sidecar can change before the PDF does. Keep the map already paired with those bytes.
            if displayed?.syncDocument != nil, let previous, revision.stamp == previous.stamp { return nil }
            do {
                return (revision, try revision.snapshot(source: source, previous: previous))
            } catch {
                return nil
            }
        }.value
        guard !Task.isCancelled, source == activeRoot, buildState != .running, documentPreview === displayed,
              let (revision, snapshot) = result else { return }
        diskRevisions[source] = revision
        if let snapshot {
            setPreview(snapshot)
            rootStates[source]?.preview = snapshot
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
    var academicSkillProjectDirectory: URL? { project?.directory ?? mainFile?.deletingLastPathComponent() ?? projectDirectory }
    var academicReviewFile: URL? { mainFile.map(AcademicAuditReport.fileURL(for:)) }

    private var savedUntitled: URL?
    private var projectEntry: URL? { root ?? savedUntitled }

    var activeEditorPresentation: EditorSession.Presentation {
        active.flatMap { buffers[$0]?.presentation } ?? untitled.presentation
    }

    var projectLastActiveFile: URL? {
        guard let path = projectState?.activeFile else { return nil }
        return project?.url(for: path)
    }

    private func restoreEditorView(for file: URL, source: String) {
        let projectPath = project?.path(for: file)
        let projectView = projectPath.flatMap { projectState?.views[$0] }
        guard let state = projectView ?? EditorSession.view(for: file), state.fingerprint == EditorSession.fingerprint(source) else { return }
        let length = source.utf16.count
        guard state.selection.location >= 0, state.selection.location <= length,
              state.selection.length >= 0, state.selection.length <= length - state.selection.location else { return }
        buffers[file]?.selection = state.selection
        buffers[file]?.presentation = state.presentation
        collapsedOutlineByFile[file] = state.collapsedOutline
    }

    private func captureEditorPresentation() {
        guard let presentation = editor?.currentPresentation() else { return }
        if let active { buffers[active]?.presentation = presentation } else { untitled.presentation = presentation }
    }

    private func saveEditorView(for file: URL) {
        guard let buffer = buffers[file], !buffer.isDirty else { return }
        let view = EditorSession.ViewState(fingerprint: EditorSession.fingerprint(buffer.text), selection: buffer.selection,
                                           presentation: buffer.presentation, collapsedOutline: collapsedOutlineByFile[file] ?? [])
        if let project {
            if let path = project.path(for: file) { projectState?.views[path] = view }
        } else {
            EditorSession.saveView(view, for: file)
        }
    }

    private func saveLineBookmarks() {
        guard bookmarksNeedSaving, let entry = projectEntry else { return }
        let bookmarks = lineBookmarks.compactMap { bookmark -> EditorSession.Bookmark? in
            guard let file = bookmark.file else { return nil }
            if let anchor = bookmark.storedAnchor { return EditorSession.Bookmark(number: bookmark.number, file: file, anchor: anchor) }
            guard let buffer = buffers[file] else { return nil }
            var anchor = EditorSession.LineAnchor(at: bookmark.offset, in: buffer.text as NSString)
            if buffer.isDirty {
                let saved = buffer.saved as NSString
                guard let offset = anchor.resolve(in: saved) else { return nil }
                anchor = EditorSession.LineAnchor(at: offset, in: saved)
            }
            return EditorSession.Bookmark(number: bookmark.number, file: file, anchor: anchor)
        }
        if let project {
            projectState?.bookmarks = bookmarks.compactMap { mark in
                project.path(for: mark.file).map { WorkspaceProject.Bookmark(number: mark.number, path: $0, anchor: mark.anchor) }
            }
        } else {
            EditorSession.saveBookmarks(bookmarks, for: entry)
        }
        bookmarksNeedSaving = false
    }

    func saveProjectSession() throws {
        guard let project, var state = projectState else { return }
        captureEditorPresentation()
        if let active { saveEditorView(for: active) }
        saveLineBookmarks()
        state = projectState ?? state
        if let entry = projectEntry.flatMap(project.path(for:)) { state.entry = entry }
        state.activeFile = active.flatMap(project.path(for:))
        state.expandedFolders = expandedProjectFolders.compactMap(project.path(for:)).sorted()
        projectState = state
        try project.save(state)
    }

    private func resolveStoredBookmarks(in file: URL, source: String) {
        let source = source as NSString
        var claimed = Set<Int>()
        for index in lineBookmarks.indices.reversed() where lineBookmarks[index].file == file {
            let bookmark = lineBookmarks[index]
            let offset = bookmark.storedAnchor?.resolve(in: source) ?? (bookmark.storedAnchor == nil ? bookmark.offset : nil)
            guard let offset, claimed.insert(Self.lineStart(at: offset, in: source)).inserted else {
                lineBookmarks.remove(at: index)
                bookmarksNeedSaving = true
                continue
            }
            bookmarksNeedSaving = bookmarksNeedSaving || offset != bookmark.offset
            lineBookmarks[index].offset = offset
            lineBookmarks[index].storedAnchor = nil
        }
    }

    var title: String {
        if let project { return project.directory.lastPathComponent }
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
        if !knownChanged { relocateLineBookmarks(in: active, from: text, to: source) }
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
        refreshActiveLineDiff()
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
        if gitDiffPresentation != nil { gitDiffPresentation = nil }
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
        do {
            let disk: DiskSource? = if refreshedSource == nil, buffers[file]?.isDirty != true {
                try DiskSource(file)
            } else {
                nil
            }
            let refresh = (refreshedSource ?? disk?.text).flatMap { $0 != buffers[file]?.saved ? $0 : nil }
            if file != active || refresh != nil {
                captureEditorPresentation()
                if let active { saveEditorView(for: active) }
            }
            if let refresh {
                let previous = buffers[file]
                if let previous { relocateLineBookmarks(in: file, from: previous.text, to: refresh) }
                buffers[file] = WorkspaceBuffer(text: refresh, saved: refresh,
                                                selection: previous?.selection ?? NSRange(location: 0, length: 0))
                if previous == nil {
                    restoreEditorView(for: file, source: refresh)
                    resolveStoredBookmarks(in: file, source: refresh)
                }
            }
            if let disk { buffers[file]?.checkedDiskStamp = disk.stamp }
            guard file != active || refresh != nil else { return true }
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
            revealCentered = false
            editorRevision += 1
            refreshActiveLineDiff()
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
        setPreview(saved.preview)
        log = saved.log
        buildDiagnostic = saved.diagnostic
        recipe = saved.recipe
        watchDiskChanges()
        refreshSkillInstallStatus()
        window?.title = title
        window?.representedURL = mainFile
        refreshGitStatus()
    }

    private func saveActiveRootState() {
        rootStates[activeRoot] = RootBuildState(
            buildState: buildState,
            buildDuration: buildDuration,
            product: product,
            preview: documentPreview,
            log: log,
            diagnostic: buildDiagnostic,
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
        revealCentered = true
        editorRevision += 1
    }

    func jump(toLine line: Int, indicating: Bool = false) {
        guard line > 0 else { return }
        let range = sourceLine(line)
        jump(to: range.location, indicator: indicating && range.length > 0 ? range : nil)
    }

    var activeLineBookmarkOffsets: [Int: Int] {
        Dictionary(uniqueKeysWithValues: lineBookmarks.lazy.filter { $0.file == self.active }.map { ($0.number, $0.offset) })
    }

    func markLineBookmark(_ number: Int) {
        let source = text as NSString
        let offset = Self.lineStart(at: selection.location, in: source)
        lineBookmarks.removeAll {
            $0.number == number || ($0.file == active && Self.lineStart(at: $0.offset, in: source) == offset)
        }
        lineBookmarks.append(LineBookmark(number: number, file: active, offset: offset))
        bookmarksNeedSaving = true
        statusMessage = "已设置书签 \(number)"
    }

    @discardableResult
    func jumpToLineBookmark(_ number: Int) -> Bool {
        guard let target = lineBookmarks.first(where: { $0.number == number }) else { return false }
        if let file = target.file, file != active {
            guard openBuffer(file) else { return true }
        }
        guard let bookmark = lineBookmarks.first(where: { $0.number == number }) else { return true }
        if gitDiffPresentation != nil { gitDiffPresentation = nil }
        reverseSyncTask?.cancel()
        forwardSyncTask?.cancel()
        let offset = Self.lineStart(at: bookmark.offset, in: text as NSString)
        jump(to: offset)
        editor?.lineNumbers?.updateBookmarks(activeLineBookmarkOffsets, file: active)
        editor?.synchronizeBuffer()
        window?.makeFirstResponder(editor)
        editor?.highlightBookmarkJump(at: offset, number: number)
        statusMessage = "已跳转至书签 \(number)"
        if showingPreview { syncToPDF(at: offset, reportingStatus: false) }
        return true
    }

    private static func lineStart(at offset: Int, in source: NSString) -> Int {
        source.lineRange(for: NSRange(location: min(offset, source.length), length: 0)).location
    }

    func adjustLineBookmarks(replacing range: NSRange, length newLength: Int, in source: NSString) {
        adjustLineBookmarks(for: active, replacing: range, length: newLength, in: source)
    }

    private func adjustLineBookmarks(for file: URL?, replacing range: NSRange, length newLength: Int, in source: NSString) {
        guard lineBookmarks.contains(where: { $0.file == file }) else { return }
        bookmarksNeedSaving = true
        var claimedLines = Set<Int>()
        // If an edit joins bookmarked lines, visit the newest marks first.
        for index in lineBookmarks.indices.reversed() where lineBookmarks[index].file == file {
            var offset = lineBookmarks[index].offset
            if NSMaxRange(range) <= offset {
                offset += newLength - range.length
            } else if range.location <= offset {
                offset = range.location
            }
            if claimedLines.insert(Self.lineStart(at: offset, in: source)).inserted {
                lineBookmarks[index].offset = offset
            } else {
                lineBookmarks.remove(at: index)
            }
        }
    }

    private func relocateLineBookmarks(in file: URL?, from old: String, to new: String) {
        let hasBookmarks = lineBookmarks.contains { $0.file == file }
        let hasAIRequests = aiWriting.tracks(file)
        guard hasBookmarks || hasAIRequests, !old.utf16.elementsEqual(new.utf16) else { return }
        // Reloads lack an AppKit edit range. Preserve the shared text on both sides of the change.
        let before = old as NSString
        let after = new as NSString
        let sharedLength = min(before.length, after.length)
        var start = 0
        while start < sharedLength, before.character(at: start) == after.character(at: start) { start += 1 }
        var oldEnd = before.length
        var newEnd = after.length
        while min(oldEnd, newEnd) > start,
              before.character(at: oldEnd - 1) == after.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        let edit = NSRange(location: start, length: oldEnd - start)
        if hasBookmarks { adjustLineBookmarks(for: file, replacing: edit, length: newEnd - start, in: after) }
        if hasAIRequests { aiWriting.update(file: file, replacing: edit, length: newEnd - start) }
    }

    private func moveLineBookmarks(from file: URL?, to target: URL) {
        aiWriting.move(from: file, to: target)
        for index in lineBookmarks.indices where lineBookmarks[index].file == file {
            lineBookmarks[index].file = target
            bookmarksNeedSaving = true
        }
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
        editor.synchronizeBuffer()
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
        guard editor.replace(editRange, with: replacement, caretOffset: newLength) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "当前源稿无法应用这处修改。"])
        }
        let indicator = NSRange(location: editRange.location, length: min(newLength, (editor.string as NSString).length - editRange.location))
        if indicator.length > 0 {
            editor.showFindIndicator(for: indicator)
        }
        let pos = cursor
        return (active?.path ?? fileName, pos.line, pos.column)
    }

    func refreshSkillInstallStatus(in project: URL? = nil) {
        let status = AcademicSkillManager.installStatus(in: project ?? academicSkillProjectDirectory)
        if skillInstallStatus != status { skillInstallStatus = status }
        let skill = status.resolvedSkillPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let bundled = AcademicSkillManager.bundledAcademicSkillURL()
        let files = AcademicReviewProfile.watchedFiles(in: skill, bundled: bundled).compactMap { file in
            PDFDiskRevision.FileStamp(file).map { PDFDiskRevision.Sidecar(url: file, stamp: $0) }
        }
        if let revision = academicReviewProfileRevision, revision.skill == skill, revision.files == files { return }
        academicReviewProfileRevision = (skill, files)
        do {
            let profile = try AcademicReviewProfile.load(skill: skill, bundled: bundled)
            let previous = academicReviewProfile
            if previous?.skillDirectory == skill {
                let presetID = previous?.presets.first { $0.checks == selectedAcademicChecks }?.id
                let remaining = selectedAcademicChecks.intersection(profile.checks.map(\.id))
                selectedAcademicChecks = profile.presets.first { $0.id == presetID }?.checks
                    ?? (remaining.isEmpty && !selectedAcademicChecks.isEmpty ? profile.defaultChecks : remaining)
            } else {
                selectedAcademicChecks = profile.defaultChecks
            }
            academicReviewProfile = profile
            academicReviewProfileError = nil
        } catch {
            academicReviewProfile = nil
            academicReviewProfileError = error.localizedDescription
        }
    }

    func academicCheckTitle(_ id: String) -> String { academicReviewProfile?.checkTitle(id) ?? id }

    var academicGlossary: URL? {
        academicGlossaryURL ?? AcademicSkillManager.discoveredGlossaries(in: academicSkillProjectDirectory).first
    }

    @discardableResult
    func updateAcademicSkill(from remote: String = ScholarWrite.repository, storage: URL? = nil) async throws
        -> (revision: String, directory: URL, backup: URL?) {
        guard let project = academicSkillProjectDirectory else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "请先保存主文稿，再将 ScholarWrite 更新到项目。"])
        }
        guard !updatingAcademicSkill else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "ScholarWrite 正在更新。"])
        }
        updatingAcademicSkill = true
        defer { updatingAcademicSkill = false }
        let storage = try storage ?? self.project.map { try ScholarWrite.projectStorage(in: $0.directory) } ?? ScholarWrite.storageDirectory
        let update = try await Task.detached(priority: .userInitiated) {
            try ScholarWrite.update(in: project, from: remote, storage: storage)
        }.value
        refreshSkillInstallStatus()
        refreshProjectFiles(notify: false)
        statusMessage = "已更新「\(project.lastPathComponent)」中的 ScholarWrite \(update.revision.prefix(12))"
        return update
    }

    @discardableResult
    func installAcademicSkill(into explicitDirectory: URL? = nil) -> Bool {
        let folder = explicitDirectory ?? academicSkillProjectDirectory
        let targetDir: URL
        if let folder {
            targetDir = folder
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.message = "选择要引入 ScholarWrite 的项目目录。"
            panel.prompt = "引入到此处"
            guard panel.runModal() == .OK, let picked = panel.url else { return false }
            targetDir = picked
        }
        do {
            let folder = try AcademicSkillManager.installSkill(into: targetDir)
            refreshSkillInstallStatus(in: academicSkillProjectDirectory ?? targetDir)
            refreshProjectFiles(notify: false)
            statusMessage = "已引入 ScholarWrite 到 \(targetDir.lastPathComponent)/\(folder.lastPathComponent)"
            return true
        } catch {
            present(error)
            return false
        }
    }

    func academicPrompt(for checks: [String]) -> String {
        guard let mainFile, let academicReviewFile else { return "请先保存主文稿。" }
        guard let profile = academicReviewProfile else { return "" }
        let target = academicScope == .activeFile ? (active ?? mainFile) : mainFile
        return profile.reviewPrompt(
            for: Set(checks), target: target.path, project: academicSkillProjectDirectory?.path,
            report: academicReviewFile.path, glossary: academicGlossary?.path, scope: academicScope
        )
    }

    func refreshAcademicReport() {
        guard let file = academicReviewFile, let stamp = PDFDiskRevision.FileStamp(file) else {
            academicReportRevision = nil
            if academicReport != nil { academicReport = nil }
            if academicReportError != nil { academicReportError = nil }
            return
        }
        if academicReportRevision?.file == file, academicReportRevision?.stamp == stamp { return }
        if academicReportRevision?.file != file {
            academicReport = nil
            academicReportError = nil
        }
        let report = Result { try AcademicAuditReport.decode(Data(contentsOf: file)) }
        guard PDFDiskRevision.FileStamp(file) == stamp else { return }
        academicReportRevision = (file, stamp)
        switch report {
        case .success(let value):
            academicReport = value
            academicReportError = nil
        case .failure:
            academicReportError = "暂时无法读取审阅文件。请检查文件是否为有效的 JSON。"
        }
    }

    func removeAcademicFinding(_ finding: AcademicFinding) {
        guard let file = academicReviewFile, let stamp = PDFDiskRevision.FileStamp(file) else {
            refreshAcademicReport()
            return
        }
        do {
            let data = try Data(contentsOf: file)
            guard try AcademicAuditReport.decode(data).findings.contains(finding),
                  var report = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let findings = report["findings"] as? [[String: Any]] else {
                refreshAcademicReport()
                return
            }
            report["findings"] = findings.filter { $0["id"] as? String != finding.id }
            let updated = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            guard PDFDiskRevision.FileStamp(file) == stamp else {
                refreshAcademicReport()
                statusMessage = "审阅文件已有新内容，请确认后重试。"
                return
            }
            try updated.write(to: file, options: .atomic)
            refreshAcademicReport()
        } catch {
            statusMessage = "无法移除审阅条目：\(error.localizedDescription)"
        }
    }

    func academicFindingFile(_ finding: AcademicFinding) -> URL? {
        guard let path = finding.filePath ?? academicReport?.targetPath, !path.isEmpty else { return active ?? mainFile }
        return URL(fileURLWithPath: path, relativeTo: academicSkillProjectDirectory).standardizedFileURL
    }

    func academicPrompt(for finding: AcademicFinding) -> String {
        guard let profile = academicReviewProfile else { return "" }
        let targetFile = academicFindingFile(finding)
        let targetPath = targetFile?.path ?? fileName
        var surrounding: String?
        if let line = finding.line, line > 0, let content = bufferText(for: targetFile) {
            let lines = content.components(separatedBy: .newlines)
            let start = max(1, line - 5)
            let end = min(lines.count, min(lines.count, finding.endLine ?? line) + 5)
            if start <= end, !lines.isEmpty {
                surrounding = (start...end).map { "\($0): \(lines[$0 - 1])" }.joined(separator: "\n")
            }
        }
        return profile.fixPrompt(
            for: finding, target: targetPath, project: academicSkillProjectDirectory?.path,
            report: academicReviewFile?.path, glossary: academicGlossary?.path, surrounding: surrounding
        )
    }

    func copyAcademicPrompt(for checks: [String]) {
        guard academicReviewFile != nil, !isDirty else {
            statusMessage = "请先保存文稿，再交给 AI 读取项目文件。"
            return
        }
        let prompt = academicPrompt(for: checks)
        guard !prompt.isEmpty else { return }
        let title = checks.count == 1 ? academicCheckTitle(checks[0]) : "已选 \(checks.count) 项学术检查"
        copyToPasteboard(prompt, message: "已复制「\(title)」AI 提示词")
    }

    func copyAcademicPrompt(for finding: AcademicFinding) {
        guard !isDirty else {
            statusMessage = "请先保存文稿，再交给 AI 读取项目文件。"
            return
        }
        let prompt = academicPrompt(for: finding)
        guard !prompt.isEmpty else { return }
        let lineTag = finding.line.map { "L\($0)" } ?? academicCheckTitle(finding.check)
        copyToPasteboard(prompt, message: "已复制 \(lineTag) AI 提示词")
    }

    func academicFixAllPrompt(for findings: [AcademicFinding], isFiltered: Bool = false) -> String {
        guard let profile = academicReviewProfile else { return "" }
        let targetPath = mainFile?.path ?? active?.path ?? fileName
        let resolvedFindings = findings.map { finding in
            let resolvedPath = academicFindingFile(finding)?.path ?? finding.filePath
            return AcademicFinding(
                id: finding.id,
                check: finding.check,
                kind: finding.kind,
                severity: finding.severity,
                filePath: resolvedPath,
                line: finding.line,
                endLine: finding.endLine,
                token: finding.token,
                excerpt: finding.excerpt,
                message: finding.message,
                suggestion: finding.suggestion
            )
        }
        return profile.batchFixPrompt(
            for: resolvedFindings, target: targetPath, project: academicSkillProjectDirectory?.path,
            report: academicReviewFile?.path, glossary: academicGlossary?.path, isFiltered: isFiltered
        )
    }

    func copyAcademicFixAllPrompt(for findings: [AcademicFinding], isFiltered: Bool = false) {
        guard !findings.isEmpty else { return }
        guard !isDirty else {
            statusMessage = "请先保存文稿，再交给 AI 读取项目文件。"
            return
        }
        let prompt = academicFixAllPrompt(for: findings, isFiltered: isFiltered)
        guard !prompt.isEmpty else { return }
        let label = isFiltered ? "筛选出的 \(findings.count) 处" : "全部 \(findings.count) 处"
        copyToPasteboard(prompt, message: "已复制 AI 修复\(label)问题的提示词")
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
        captureEditorPresentation()
        do {
            if projectEntry == nil {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [Self.texType]
                panel.nameFieldStringValue = isExample ? "example.tex" : "manuscript.tex"
                guard panel.runModal() == .OK, let selected = panel.url else { return false }
                let url = selected.resolvingSymlinksInPath().standardizedFileURL
                try text.write(to: url, atomically: true, encoding: .utf8)
                untitled.markSaved()
                savedUntitled = url
                collapsedOutlineByFile[url] = collapsedOutlineByFile.removeValue(forKey: nil)
                moveLineBookmarks(from: nil, to: url)
                active = url
                buffers[url] = untitled
                let resolvedMain = Self.resolveCompilationRoot(for: url, buffers: buffers, files: [url], fallback: url)
                if let untitledState = rootStates.removeValue(forKey: nil) {
                    rootStates[resolvedMain] = untitledState
                }
                activeRoot = resolvedMain
                watchDiskChanges()
                projectFileTree = ProjectFileTree(in: resolvedMain.deletingLastPathComponent(), including: [resolvedMain, url])
                indexProject()
                refreshDirty()
                refreshSkillInstallStatus()
                refreshGitStatus()
                let folder = WorkspaceProject.containing(url) ?? WorkspaceProject(url.deletingLastPathComponent())
                if let entry = folder.path(for: url) {
                    do {
                        if try folder.load() == nil {
                            project = folder
                            projectState = .init(version: 1, entry: entry)
                            bookmarksNeedSaving = true
                            try saveProjectSession()
                            refreshDirty()
                        }
                    } catch {
                        statusMessage = "文稿已保存。项目状态保存失败：\(error.localizedDescription)"
                    }
                }
                saveEditorView(for: url)
                saveLineBookmarks()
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
                buffers[url]?.markSaved()
                saveEditorView(for: url)
            }
            if let active { saveEditorView(for: active) }
            saveLineBookmarks()
            do { try saveProjectSession() }
            catch { statusMessage = "文稿已保存。项目状态保存失败：\(error.localizedDescription)" }
            refreshDirty()
            refreshGitStatus()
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
        if let active, !activateBuffer(active) { return }
        refreshActiveRootIfNeeded()
        let targetRoot = mainFile
        guard !compilingRoots.contains(targetRoot) else { return }
        if projectEntry != nil, isDirty, !save() { return }
        let source: String
        if let targetRoot {
            do {
                source = try DiskSource(targetRoot).text
            } catch {
                present(error)
                return
            }
        } else {
            source = text
        }
        let recipe = recipe
        let project = project
        let started = Date()
        showingPreview = true
        compilingRoots.insert(targetRoot)
        buildState = .running
        buildDiagnostic = nil
        buildDuration = nil
        statusMessage = nil
        saveActiveRootState()
        Task { [weak self] in
            let (result, diskRevision) = await Task.detached(priority: .userInitiated) {
                let diskRevision = targetRoot.map { PDFDiskRevision(source: $0) }
                let result = Typesetter.compile(source: source, file: targetRoot, recipe: recipe, project: project)
                return (result, diskRevision)
            }.value
            guard let self, self.compilingRoots.remove(targetRoot) != nil else { return }
            var state = self.rootStates[targetRoot] ?? RootBuildState(recipe: recipe)
            state.log = result.log
            state.diagnostic = result.diagnostic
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
                self.buildDiagnostic = state.diagnostic
                if let output = result.product {
                    self.product = output
                    self.setPreview(output.preview)
                    self.buildState = .success
                    self.buildDuration = state.buildDuration
                } else {
                    self.buildState = .failed
                    if let diagnostic = result.diagnostic,
                       self.gitDiffPresentation == nil, diagnostic.file == self.active,
                       self.window?.firstResponder === self.editor {
                        self.jumpToError()
                    } else if result.diagnostic == nil {
                        self.showingLog = true
                    }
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
        refreshGitStatus()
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
        captureEditorPresentation()
        if url == active { saveEditorView(for: url) }
        let view = project == nil ? EditorSession.view(for: url) : nil
        let renamingEntry = url == projectEntry
        try FileManager.default.moveItem(at: url, to: target)
        if let project {
            if let old = project.path(for: url), let new = project.path(for: target) {
                let state = projectState?.views.removeValue(forKey: old)
                projectState?.views[new] = state
            }
        } else {
            EditorSession.saveView(view, for: target)
            EditorSession.saveView(nil, for: url)
        }
        if renamingEntry, project == nil {
            EditorSession.saveBookmarks([], for: url)
            bookmarksNeedSaving = true
        }
        if let buffer = buffers.removeValue(forKey: url) {
            buffers[target] = buffer
        }
        moveLineBookmarks(from: url, to: target)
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
        watchDiskChanges()
        refreshDirty()
        indexProject()
        window?.title = title
        window?.representedURL = mainFile
        refreshGitStatus()
        saveLineBookmarks()
        try? saveProjectSession()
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
        detachRemovedFile(url)
    }

    func removeDiscardedBuffer(_ url: URL) {
        detachRemovedFile(url.standardizedFileURL)
    }

    func resetActiveBuffer(to diskText: String) -> Bool {
        guard let active else { return false }
        relocateLineBookmarks(in: active, from: text, to: diskText)
        let buffer = WorkspaceBuffer(text: diskText, saved: diskText, selection: selection)
        buffers[active] = buffer
        text = diskText
        textRevision &+= 1
        selection = buffer.selection
        let large = diskText.utf8.count > 40_000
        manuscript = Manuscript(diskText, countWords: !large)
        if large {
            scheduleManuscriptRefresh(for: diskText, revision: textRevision, delay: .zero)
        }
        refreshDirty()
        syntaxIssues = []
        indexProject()
        revealRange = selection
        revealIndicator = nil
        revealCentered = false
        editorRevision += 1
        refreshActiveLineDiff()
        return true
    }

    func resetStoredBuffer(_ url: URL, to diskText: String) {
        let normalized = url.standardizedFileURL
        guard let previous = buffers[normalized] else { return }
        relocateLineBookmarks(in: normalized, from: previous.text, to: diskText)
        buffers[normalized] = WorkspaceBuffer(text: diskText, saved: diskText, selection: previous.selection)
        refreshDirty()
    }

    func reloadCachedBuffersFromDisk() {
        for url in Array(buffers.keys) {
            if !FileManager.default.fileExists(atPath: url.path) {
                detachRemovedFile(url)
                continue
            }
            if let disk = try? String(contentsOf: url, encoding: .utf8) {
                if url == active {
                    _ = resetActiveBuffer(to: disk)
                } else {
                    resetStoredBuffer(url, to: disk)
                }
            }
        }
    }

    private func detachRemovedFile(_ url: URL) {
        aiWriting.removeFile(url)
        buffers.removeValue(forKey: url)
        if let project {
            if let path = project.path(for: url) { projectState?.views.removeValue(forKey: path) }
        } else {
            EditorSession.saveView(nil, for: url)
            if url == projectEntry { EditorSession.saveBookmarks([], for: url) }
        }
        let count = lineBookmarks.count
        lineBookmarks.removeAll { $0.file == url }
        bookmarksNeedSaving = bookmarksNeedSaving || count != lineBookmarks.count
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
        watchDiskChanges()
        refreshDirty()
        indexProject()
        window?.title = title
        window?.representedURL = mainFile
        refreshGitStatus()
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
        if gitDiffPresentation != nil { gitDiffPresentation = nil }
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

    private func syncToPDF(at location: Int, title: NSRange? = nil, reportingStatus: Bool = true) {
        forwardSyncTask?.cancel()
        guard let snapshot = documentPreview, let document = snapshot.syncDocument else {
            if reportingStatus { statusMessage = "当前 PDF 缺少同步信息，请在砚页排版" }
            return
        }
        if reportingStatus { showingPreview = true }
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
                  self.text == buffer, reportingStatus || self.showingPreview else { return }
            guard let matches else {
                if reportingStatus { self.statusMessage = "源稿与当前 PDF 版本不同，请重新排版" }
                return
            }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            let located = self.preview?.loadedPreviewRevision == self.pdfRevision
                && self.preview?.locate(matches, text: query, displayMath: display) == true
            if reportingStatus {
                self.statusMessage = located ? nil : "无法确认此处在 PDF 中的位置"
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

    var canClearBuildArtifacts: Bool {
        buildState != .running && (product != nil || (project != nil && mainFile != nil && documentPreview != nil))
    }

    func clearBuildArtifacts() {
        guard canClearBuildArtifacts else { return }
        do {
            if let project, let mainFile, project.path(for: mainFile) != nil {
                try Typesetter.clearProjectArtifacts(source: mainFile, project: project)
            } else if let product {
                try Typesetter.clearArtifacts(for: product)
            }
            statusMessage = "已清理排版中间文件"
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EWOULDBLOCK) {
            statusMessage = "此文稿正在另一个窗口排版"
        } catch {
            present(error)
        }
    }

    var firstError: (file: URL, line: Int)? {
        guard let diagnostic = buildDiagnostic, let file = diagnostic.file else { return nil }
        return (file, diagnostic.line)
    }

    var untitledErrorLine: Int? { buildDiagnostic.flatMap { $0.file == nil ? $0.line : nil } }

    var activeBuildDiagnostic: TeXBuildDiagnostic? { buildDiagnostic.flatMap { $0.file == active ? $0 : nil } }

    func buildDiagnosticRange(_ diagnostic: TeXBuildDiagnostic) -> NSRange? {
        guard diagnostic.file == active, diagnostic.sourceFingerprint == EditorSession.fingerprint(text) else { return nil }
        return sourceLine(diagnostic.line)
    }

    func jumpToError() {
        guard let diagnostic = buildDiagnostic else { return }
        if let file = diagnostic.file, file != active, !openBuffer(file) { return }
        guard let range = buildDiagnosticRange(diagnostic) else {
            statusMessage = "源稿已变化，请重新排版以定位错误。"
            showingLog = false
            return
        }
        showingLog = false
        jump(to: range.location, indicator: range)
        if let editor { window?.makeFirstResponder(editor) }
    }

    func cleanup() {
        aiWriting.cleanup()
        captureEditorPresentation()
        if let active { saveEditorView(for: active) }
        saveLineBookmarks()
        try? saveProjectSession()
        forwardSyncTask?.cancel()
        reverseSyncTask?.cancel()
        pdfTextStatisticsTask?.cancel()
        diskChangesTask?.cancel()
        gitRefreshTask?.cancel()
        lineDiffTask?.cancel()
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

    static func inferredProjectDirectory(for file: URL) -> URL {
        let folder = file.deletingLastPathComponent()
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return folder }
        let rootFolder = resolveRoot(file, source: source).deletingLastPathComponent()
        var common = folder
        while common.path != "/", rootFolder.path != common.path,
              !rootFolder.path.hasPrefix(common.path + "/") {
            common.deleteLastPathComponent()
        }
        return common.path == "/" ? folder : common
    }

    static func resolveCompilationRoot(for file: URL, buffers: [URL: WorkspaceBuffer], files: [URL], fallback: URL?) -> URL {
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

    static func isEditableSource(_ file: URL) -> Bool {
        sourceExtensions.contains(file.pathExtension.lowercased()) || file.lastPathComponent == ".gitignore"
    }
}
