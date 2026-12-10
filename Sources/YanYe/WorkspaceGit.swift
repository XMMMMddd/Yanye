import AppKit
import Foundation

struct GitDiffPresentation: Identifiable, Equatable {
    enum Source: Equatable {
        case workingFile(GitChangedFile)
        case commit(GitCommit)
    }

    let id: String
    let title: String
    let badge: String
    let source: Source
    let oldTitle: String
    let newTitle: String
    let sideBySide: GitSideBySideDiff
    let note: String?
    let commitFiles: [GitCommitFile]
    let selectedCommitFileIndex: Int
}

extension Workspace {
    var gitWorkingDirectory: URL? {
        projectDirectory ?? mainFile?.deletingLastPathComponent()
    }

    func checkGitDiskChanges() {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        let gitDir = repoRoot.appendingPathComponent(".git", isDirectory: true)
        let indexStamp = PDFDiskRevision.FileStamp(gitDir.appendingPathComponent("index", isDirectory: false))
        let headStamp = PDFDiskRevision.FileStamp(gitDir.appendingPathComponent("HEAD", isDirectory: false))
        let changed = watchedGitStamp == nil
            || watchedGitStamp?.index != indexStamp
            || watchedGitStamp?.head != headStamp
        if changed {
            watchedGitStamp = (indexStamp, headStamp)
            refreshGitStatus()
        }
    }

    func refreshGitStatus() {
        guard let directory = gitWorkingDirectory else {
            gitRefreshTask?.cancel()
            gitSnapshot = nil
            gitBranches = []
            activeFileBaseline = nil
            activeFileLineDiff = .empty
            return
        }
        gitRefreshTask?.cancel()
        gitRefreshSerial &+= 1
        let serial = gitRefreshSerial
        isRefreshingGit = true

        gitRefreshTask = Task { [weak self] in
            let payload = await Task.detached(priority: .utility) { () -> (GitSnapshot, [GitBranch]) in
                let snapshot = GitClient.inspect(directory: directory)
                let branches = snapshot.repositoryRoot.map { GitClient.listBranches(in: $0) } ?? []
                return (snapshot, branches)
            }.value

            guard !Task.isCancelled, let self, self.gitRefreshSerial == serial else { return }
            let (snapshot, branches) = payload
            let headChanged = self.gitSnapshot?.headOID != snapshot.headOID
                || self.gitSnapshot?.repositoryRoot != snapshot.repositoryRoot
            self.gitSnapshot = snapshot
            self.gitBranches = branches
            self.isRefreshingGit = false

            if let repoRoot = snapshot.repositoryRoot {
                let gitDir = repoRoot.appendingPathComponent(".git", isDirectory: true)
                self.watchedGitStamp = (
                    PDFDiskRevision.FileStamp(gitDir.appendingPathComponent("index", isDirectory: false)),
                    PDFDiskRevision.FileStamp(gitDir.appendingPathComponent("HEAD", isDirectory: false))
                )
            } else {
                self.watchedGitStamp = nil
            }

            if headChanged || self.activeFileBaseline == nil {
                self.activeFileBaseline = nil
                self.refreshActiveLineDiff()
            }
        }
    }

    func refreshActiveLineDiff() {
        if !activeFileLineDiff.isEmpty, lineDiffFile != active || gitSnapshot?.hasCommits != true {
            activeFileLineDiff = .empty
        }
        guard lineDiffTask == nil, active?.pathExtension.lowercased() == "tex",
              gitSnapshot?.hasCommits == true else { return }
        lineDiffTask = Task { [weak self] in
            await self?.updateActiveLineDiff()
        }
    }

    private func updateActiveLineDiff() async {
        defer { lineDiffTask = nil }
        // Finish one comparison at a time and pick up the latest edit if it changed while we worked.
        while !Task.isCancelled, let file = active, file.pathExtension.lowercased() == "tex",
              let snapshot = gitSnapshot, let root = snapshot.repositoryRoot, snapshot.hasCommits {
            let source = text
            let revision = textRevision
            let cached = activeFileBaseline.flatMap { $0.url == file && $0.headOID == snapshot.headOID ? $0 : nil }
            let result = await Task.detached(priority: .userInitiated) { () -> (baseline: String?, diff: GitLineDiff) in
                let baseline = cached == nil ? GitClient.baselineContent(for: file, in: root) : cached?.content
                return (baseline, baseline.map { GitLineDiff.compute(baseline: $0, current: source) } ?? .empty)
            }.value
            guard !Task.isCancelled else { return }
            guard active == file, gitSnapshot?.repositoryRoot == root, gitSnapshot?.headOID == snapshot.headOID else { continue }
            if cached == nil {
                activeFileBaseline = (file, snapshot.headOID, result.baseline)
            }
            guard textRevision == revision else { continue }
            lineDiffFile = file
            if activeFileLineDiff != result.diff { activeFileLineDiff = result.diff }
            return
        }
    }

    @discardableResult
    func initializeGitRepository(createGitignore: Bool = true) async -> Bool {
        guard let directory = gitWorkingDirectory else {
            statusMessage = "请先保存文稿后再初始化 Git 仓库"
            return false
        }
        guard !isPerformingGitAction else { return false }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try GitClient.initRepository(at: directory, createGitignore: createGitignore)
            }.value
            refreshProjectFiles(notify: false)
            refreshGitStatus()
            statusMessage = "已初始化 Git 仓库"
            return true
        } catch {
            presentGitError(error)
            return false
        }
    }

    func stageGitFile(_ file: GitChangedFile) async {
        await performGitMutation(successMessage: nil) { repoRoot in
            try GitClient.stage(paths: [file.path], in: repoRoot)
        }
    }

    func stageAllGitFiles() async {
        await performGitMutation(successMessage: "已暂存全部更改") { repoRoot in
            try GitClient.stageAll(in: repoRoot)
        }
    }

    func unstageGitFile(_ file: GitChangedFile) async {
        let hasCommits = gitSnapshot?.hasCommits ?? false
        await performGitMutation(successMessage: nil) { repoRoot in
            try GitClient.unstage(paths: [file.path], hasCommits: hasCommits, in: repoRoot)
        }
    }

    func unstageAllGitFiles() async {
        let hasCommits = gitSnapshot?.hasCommits ?? false
        await performGitMutation(successMessage: "已取消全部暂存") { repoRoot in
            try GitClient.unstageAll(hasCommits: hasCommits, in: repoRoot)
        }
    }

    func commitGitChanges(message: String, stageAllIfEmpty: Bool = true) async -> Bool {
        guard let snapshot = gitSnapshot, let repoRoot = snapshot.repositoryRoot else { return false }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            statusMessage = "请输入提交说明"
            return false
        }
        guard !isPerformingGitAction else { return false }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        let needsStageAll = snapshot.stagedFiles.isEmpty && stageAllIfEmpty && !snapshot.unstagedFiles.isEmpty
        do {
            if isDirty {
                _ = save()
            }
            try await Task.detached(priority: .userInitiated) {
                if needsStageAll {
                    try GitClient.stageAll(in: repoRoot)
                }
                try GitClient.commit(message: trimmed, in: repoRoot)
            }.value
            activeFileBaseline = nil
            if case .workingFile = gitDiffPresentation?.source {
                gitDiffPresentation = nil
            }
            refreshGitStatus()
            statusMessage = "已提交版本"
            return true
        } catch {
            presentGitError(error)
            return false
        }
    }

    func setGitIdentity(name: String, email: String, global: Bool) async -> Bool {
        guard !isPerformingGitAction else { return false }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }
        let repoRoot = gitSnapshot?.repositoryRoot

        do {
            try await Task.detached(priority: .userInitiated) {
                try GitClient.setIdentity(name: name, email: email, global: global, in: repoRoot)
            }.value
            refreshGitStatus()
            statusMessage = "已保存 Git 作者信息"
            return true
        } catch {
            presentGitError(error)
            return false
        }
    }

    func switchGitBranch(_ name: String, create: Bool = false) async -> Bool {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return false }
        if isDirty {
            let alert = NSAlert()
            alert.messageText = "当前有未保存的修改"
            alert.informativeText = "切换分支前请先保存当前文稿。"
            alert.addButton(withTitle: "保存并切换")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn, save() else { return false }
        }
        guard !isPerformingGitAction else { return false }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        do {
            try await Task.detached(priority: .userInitiated) {
                try GitClient.switchBranch(name, create: create, in: repoRoot)
            }.value
            reloadOpenBuffersAfterExternalChange()
            refreshProjectFiles(notify: false)
            activeFileBaseline = nil
            if case .workingFile = gitDiffPresentation?.source {
                gitDiffPresentation = nil
            }
            refreshGitStatus()
            statusMessage = create ? "已创建并切换到分支 \(name)" : "已切换到分支 \(name)"
            return true
        } catch {
            presentGitError(error)
            return false
        }
    }

    func promptCreateGitBranch() {
        let alert = NSAlert()
        alert.messageText = "新建 Git 分支"
        alert.informativeText = "基于当前提交创建并切换到新分支。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "例如：revision-r1"
        alert.accessoryView = field
        alert.addButton(withTitle: "创建并切换")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let branchName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branchName.isEmpty else { return }
        Task { _ = await switchGitBranch(branchName, create: true) }
    }

    func promptDiscardGitFile(_ file: GitChangedFile) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if file.status == .untracked {
            alert.messageText = "将未追踪文件“\(file.fileName)”移到废纸篓？"
            alert.informativeText = "可以在废纸篓中恢复此文件。"
            alert.addButton(withTitle: "移到废纸篓")
        } else {
            alert.messageText = "放弃对“\(file.fileName)”的修改？"
            alert.informativeText = "工作区中的修改将恢复到最近一次暂存或提交的状态，此操作不可撤销。"
            alert.addButton(withTitle: "放弃更改")
        }
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await discardGitFile(file) }
    }

    func discardGitFile(_ file: GitChangedFile) async {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        guard !isPerformingGitAction else { return }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        do {
            try await Task.detached(priority: .userInitiated) {
                try GitClient.discard(file: file, in: repoRoot)
            }.value
            await handleDiscardedFile(file.url)
            refreshProjectFiles(notify: false)
            activeFileBaseline = nil
            if case .workingFile = gitDiffPresentation?.source {
                gitDiffPresentation = nil
            }
            refreshGitStatus()
            if gitDiffPresentation?.source == .workingFile(file) {
                gitDiffPresentation = nil
            }
            statusMessage = file.status == .untracked ? "已将「\(file.fileName)」移到废纸篓" : "已恢复「\(file.fileName)」"
        } catch {
            presentGitError(error)
        }
    }

    func addToGitignore(_ file: GitChangedFile) async {
        await performGitMutation(successMessage: "已将「\(file.path)」添加到 .gitignore") { repoRoot in
            try GitClient.addToGitignore(pattern: file.path, in: repoRoot)
        }
        refreshProjectFiles(notify: false)
    }

    func openGitignore() {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        let url = repoRoot.appendingPathComponent(".gitignore", isDirectory: false)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? (GitClient.defaultLatexGitignore + "\n").write(to: url, atomically: true, encoding: .utf8)
            refreshProjectFiles(notify: false)
            refreshGitStatus()
        }
        if openBuffer(url) {
            window?.makeFirstResponder(editor)
        }
    }

    func pullGitChanges() async {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        guard !isPerformingGitAction else { return }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try GitClient.pull(in: repoRoot)
            }.value
            reloadOpenBuffersAfterExternalChange()
            refreshProjectFiles(notify: false)
            activeFileBaseline = nil
            if case .workingFile = gitDiffPresentation?.source {
                gitDiffPresentation = nil
            }
            refreshGitStatus()
            statusMessage = "已拉取远端更新"
        } catch {
            presentGitError(error)
        }
    }

    func pushGitChanges() async {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        guard !isPerformingGitAction else { return }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try GitClient.push(in: repoRoot)
            }.value
            refreshGitStatus()
            statusMessage = "已推送到远端"
        } catch {
            presentGitError(error)
        }
    }

    func showGitDiff(for file: GitChangedFile) {
        guard let snapshot = gitSnapshot, let repoRoot = snapshot.repositoryRoot else { return }
        let hasCommits = snapshot.hasCommits
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                GitClient.sideBySideForWorkingFile(file, hasCommits: hasCommits, in: repoRoot)
            }.value
            let badge = file.isStaged ? "已暂存 · \(file.status.label)" : file.status.label
            gitDiffPresentation = GitDiffPresentation(
                id: file.id,
                title: file.path,
                badge: badge,
                source: .workingFile(file),
                oldTitle: result.oldTitle,
                newTitle: result.newTitle,
                sideBySide: result.diff,
                note: result.note,
                commitFiles: [],
                selectedCommitFileIndex: 0
            )
        }
    }

    func showGitCommitDiff(for commit: GitCommit) {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        Task {
            let payload = await Task.detached(priority: .userInitiated) { () -> ([GitCommitFile], String, String, GitSideBySideDiff, String?) in
                let files = GitClient.commitChangedFiles(hash: commit.id, in: repoRoot)
                guard let first = files.first else {
                    return ([], "提交前", "提交 \(commit.shortHash)", .empty, "此提交没有可展示的文件差异。")
                }
                let result = GitClient.sideBySideForCommitFile(first, hash: commit.id, in: repoRoot)
                return (files, result.oldTitle, result.newTitle, result.diff, nil)
            }.value
            gitDiffPresentation = GitDiffPresentation(
                id: commit.id,
                title: commit.subject,
                badge: commit.shortHash,
                source: .commit(commit),
                oldTitle: payload.1,
                newTitle: payload.2,
                sideBySide: payload.3,
                note: payload.4,
                commitFiles: payload.0,
                selectedCommitFileIndex: 0
            )
        }
    }

    func selectCommitDiffFile(at index: Int) {
        guard let presentation = gitDiffPresentation,
              case .commit(let commit) = presentation.source,
              presentation.commitFiles.indices.contains(index),
              let repoRoot = gitSnapshot?.repositoryRoot else { return }
        let file = presentation.commitFiles[index]
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                GitClient.sideBySideForCommitFile(file, hash: commit.id, in: repoRoot)
            }.value
            guard gitDiffPresentation?.id == presentation.id else { return }
            gitDiffPresentation = GitDiffPresentation(
                id: presentation.id,
                title: presentation.title,
                badge: presentation.badge,
                source: presentation.source,
                oldTitle: result.oldTitle,
                newTitle: result.newTitle,
                sideBySide: result.diff,
                note: nil,
                commitFiles: presentation.commitFiles,
                selectedCommitFileIndex: index
            )
        }
    }

    func dismissGitDiff() {
        gitDiffPresentation = nil
        window?.makeFirstResponder(editor)
    }

    // MARK: - Private Helpers

    private func performGitMutation(successMessage: String?, _ work: @escaping @Sendable (URL) throws -> Void) async {
        guard let repoRoot = gitSnapshot?.repositoryRoot else { return }
        guard !isPerformingGitAction else { return }
        isPerformingGitAction = true
        defer { isPerformingGitAction = false }

        do {
            try await Task.detached(priority: .userInitiated) {
                try work(repoRoot)
            }.value
            refreshGitStatus()
            if let successMessage {
                statusMessage = successMessage
            }
        } catch {
            presentGitError(error)
        }
    }

    private func reloadOpenBuffersAfterExternalChange() {
        reloadCachedBuffersFromDisk()
    }

    private func handleDiscardedFile(_ url: URL) async {
        let normalized = url.standardizedFileURL
        if FileManager.default.fileExists(atPath: normalized.path) {
            if let disk = try? String(contentsOf: normalized, encoding: .utf8) {
                if normalized == active {
                    _ = resetActiveBuffer(to: disk)
                } else {
                    resetStoredBuffer(normalized, to: disk)
                }
            }
        } else {
            removeDiscardedBuffer(normalized)
        }
    }

    private func presentGitError(_ error: Error) {
        statusMessage = error.localizedDescription
        let alert = NSAlert(error: error)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
