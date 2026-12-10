import AppKit
import Foundation

@main
struct GitModuleTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        try await run()
        print("Git module tests passed")
    }

    @MainActor private static func run() async throws {
        try verifyLineDiff()
        try await verifyGitClientAndWorkspace()
    }

    private static func verifyLineDiff() throws {
        // 1. Identical & CRLF normalization
        precondition(GitLineDiff.compute(baseline: "a\nb\n", current: "a\r\nb\r\n").isEmpty, "CRLF should normalize cleanly")

        // 2. Added & modified lines
        let added = GitLineDiff.compute(baseline: "line1\nline2\n", current: "line1\nline2\nline3\n")
        precondition(added.marksByLine[3]?.kind == .added, "Expected line 3 added, got \(added.marksByLine)")
        precondition(added.marksByLine[1] == nil && added.marksByLine[2] == nil)

        let modified = GitLineDiff.compute(baseline: "a\nb\nc\n", current: "a\nx\nc\n")
        precondition(modified.marksByLine[2]?.kind == .modified, "Expected line 2 modified")

        // 3. Deleted lines
        let deletedMiddle = GitLineDiff.compute(baseline: "a\nb\nc\n", current: "a\nc\n")
        precondition(deletedMiddle.marksByLine[2]?.deletedAbove == true, "Expected deletedAbove marker at line 2")

        let deletedEnd = GitLineDiff.compute(baseline: "a\nb\nc\n", current: "a\nb\n")
        precondition(deletedEnd.marksByLine[2]?.deletedBelow == true, "Expected deletedBelow marker at line 2")

        // 4. Performance on large file
        let largeLines = (1...12_000).map { "Line \($0) content in manuscript" }
        let baseline = largeLines.joined(separator: "\n") + "\n"
        var editedLines = largeLines
        editedLines[6000] = "Line 6001 modified content"
        editedLines.insert("Inserted line", at: 6005)
        let current = editedLines.joined(separator: "\n") + "\n"
        let t0 = CFAbsoluteTimeGetCurrent()
        let largeDiff = GitLineDiff.compute(baseline: baseline, current: current)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        precondition(elapsedMs < 200, "Large file line diff took too long: \(elapsedMs) ms")
        precondition(largeDiff.marksByLine[6001]?.kind == .modified)
        precondition(largeDiff.marksByLine[6006]?.kind == .added)
    }

    @MainActor private static func verifyGitClientAndWorkspace() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("YanYe-Git-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let mainURL = temp.appendingPathComponent("main.tex")
        let chapterURL = temp.appendingPathComponent("chapters/中文章节.tex")
        try fm.createDirectory(at: chapterURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let originalMain = #"""
        \documentclass{article}
        \begin{document}
        \section{Intro}
        First paragraph.
        \input{chapters/中文章节}
        \end{document}
        """# + "\n"
        try originalMain.write(to: mainURL, atomically: true, encoding: .utf8)
        try "\\section{背景}\n这是初始内容。\n".write(to: chapterURL, atomically: true, encoding: .utf8)

        let controller = try ManuscriptWindow(file: mainURL, example: false)
        let model = controller.model
        defer { model.cleanup() }

        // 1. Uninitialized state
        try await wait("initial git inspection") { model.gitSnapshot != nil }
        let initialSnapshot = try preconditionUnwrap(model.gitSnapshot, "initial snapshot")
        precondition(initialSnapshot.isGitInstalled, "git must be installed in test environment")
        precondition(!initialSnapshot.isRepository, "temp folder should not be a git repo yet")

        // 2. Initialize repository with .gitignore
        let initialized = await model.initializeGitRepository(createGitignore: true)
        precondition(initialized, "initializeGitRepository should succeed")
        try await wait("post-init git snapshot") { model.gitSnapshot?.isRepository == true }
        let gitignoreURL = temp.appendingPathComponent(".gitignore")
        precondition(fm.fileExists(atPath: gitignoreURL.path), ".gitignore should be created")
        precondition(!model.files.contains { $0.path.contains("/.git/") }, "ProjectFileTree must skip .git directory")
        precondition(model.files.contains(gitignoreURL.standardizedFileURL), ".gitignore should appear in project files")
        precondition(model.openBuffer(gitignoreURL), ".gitignore should be openable in editor")
        precondition(model.openBuffer(mainURL))

        // Verify non-.tex files do not show up in git tracking (even bib/pdf/png/aux)
        let auxURL = temp.appendingPathComponent("main.aux")
        let pdfURL = temp.appendingPathComponent("main.pdf")
        let bibURL = temp.appendingPathComponent("refs.bib")
        let pngURL = temp.appendingPathComponent("chapters/fig.png")
        try "aux".write(to: auxURL, atomically: true, encoding: .utf8)
        try "pdf".write(to: pdfURL, atomically: true, encoding: .utf8)
        try "@article{k,title={t}}\n".write(to: bibURL, atomically: true, encoding: .utf8)
        try Data([0x89, 0x50]).write(to: pngURL)
        model.refreshGitStatus()
        try await wait("refresh after non-tex files") { !model.isRefreshingGit }
        precondition(model.gitSnapshot?.unstagedFiles.allSatisfy { $0.path.hasSuffix(".tex") } == true, "Only .tex files must be tracked")
        precondition(model.gitSnapshot?.unstagedFiles.count == 2, "Expected only main.tex and chapters/中文章节.tex")

        // 3. Stage & unstage before initial commit, set local identity, and commit
        try GitClient.setIdentity(name: "YanYe Tester", email: "tester@yanye.local", global: false, in: temp)
        await model.stageAllGitFiles()
        try await wait("staged files before initial commit") {
            model.gitSnapshot?.stagedFiles.count == 2 && model.gitSnapshot?.unstagedFiles.isEmpty == true
        }
        let chapterStaged = try preconditionUnwrap(
            model.gitSnapshot?.stagedFiles.first { $0.path == "chapters/中文章节.tex" },
            "Chinese path staged file"
        )
        await model.unstageGitFile(chapterStaged)
        try await wait("unstaged Chinese file") {
            model.gitSnapshot?.unstagedFiles.contains { $0.path == "chapters/中文章节.tex" } == true
        }

        let committed = await model.commitGitChanges(message: "Initial manuscript", stageAllIfEmpty: false)
        precondition(committed, "Initial commit should succeed")
        try await wait("initial commit reflected") {
            model.gitSnapshot?.hasCommits == true && model.gitSnapshot?.recentCommits.count == 1
        }

        // Commit remaining Chinese chapter file
        let secondCommit = await model.commitGitChanges(message: "Add Chinese chapter", stageAllIfEmpty: true)
        precondition(secondCommit)
        try await wait("clean working tree") {
            model.gitSnapshot?.recentCommits.count == 2 && model.gitSnapshot?.totalChangeCount == 0
        }

        // 4. Live edit tracking in active buffer (before save!)
        let editedMain = originalMain + "\\section{Results}\nNew finding.\n"
        model.edit(editedMain)
        try await wait("live line diff") {
            model.activeFileLineDiff.marksByLine[7]?.kind == .added &&
            model.activeFileLineDiff.marksByLine[8]?.kind == .added
        }

        // Save and check status in snapshot & file tree lookup
        precondition(model.save())
        try await wait("modified status after save") {
            model.gitSnapshot?.status(for: mainURL) == .modified
        }
        let modifiedFile = try preconditionUnwrap(
            model.gitSnapshot?.unstagedFiles.first { $0.path == "main.tex" },
            "unstaged main.tex"
        )
        let rawDiff = GitClient.diff(for: modifiedFile, in: temp)
        precondition(rawDiff.contains("+\\section{Results}"), "Diff output should include added section")

        // 5. Branch creation and switching
        let createdBranch = await model.switchGitBranch("revision-r1", create: true)
        precondition(createdBranch)
        try await wait("new branch active") { model.gitSnapshot?.branch == "revision-r1" }
        precondition(model.gitBranches.contains { $0.name == "revision-r1" && $0.isCurrent })

        let commitOnBranch = await model.commitGitChanges(message: "Add Results on revision", stageAllIfEmpty: true)
        precondition(commitOnBranch)
        try await wait("branch commit") { model.gitSnapshot?.recentCommits.first?.subject == "Add Results on revision" }

        let switchedBack = await model.switchGitBranch("main")
        precondition(switchedBack)
        try await wait("back on main branch") {
            model.gitSnapshot?.branch == "main" && model.text == originalMain
        }

        // 6. Discard working-tree modification & trash untracked file
        model.edit(originalMain + "% temporary note\n")
        precondition(model.save())
        try await wait("modified before discard") {
            model.gitSnapshot?.unstagedFiles.contains { $0.path == "main.tex" } == true
        }
        let toDiscard = try preconditionUnwrap(
            model.gitSnapshot?.unstagedFiles.first { $0.path == "main.tex" },
            "main.tex to discard"
        )
        await model.discardGitFile(toDiscard)
        try await wait("discarded main.tex") {
            model.text == originalMain && model.gitSnapshot?.unstagedFiles.isEmpty == true && model.activeFileLineDiff.isEmpty
        }

        let scratchURL = temp.appendingPathComponent("scratch.tex")
        try "scratch".write(to: scratchURL, atomically: true, encoding: .utf8)
        model.refreshGitStatus()
        try await wait("untracked scratch.tex") {
            model.gitSnapshot?.unstagedFiles.contains { $0.path == "scratch.tex" && $0.status == .untracked } == true
        }
        let untracked = try preconditionUnwrap(
            model.gitSnapshot?.unstagedFiles.first { $0.path == "scratch.tex" },
            "untracked scratch.tex"
        )
        await model.discardGitFile(untracked)
        try await wait("trashed untracked file") {
            !fm.fileExists(atPath: scratchURL.path) && model.gitSnapshot?.unstagedFiles.isEmpty == true
        }

        // 7. Porcelain -z rename parsing sanity check
        let renamePayload = Data("R  new_name.tex\0old_name.tex\0".utf8)
        let parsedRename = GitClient.parsePorcelainZ(renamePayload, repoRoot: temp)
        precondition(parsedRename.staged.count == 1)
        precondition(parsedRename.staged[0].path == "new_name.tex")
        precondition(parsedRename.staged[0].originalPath == "old_name.tex")
        precondition(parsedRename.staged[0].status == .renamed)

        // 8. Side-by-side diff model & Workspace presentation
        let sbs = GitSideBySideDiff.build(
            oldText: "alpha\nbeta one\ngamma\ndelta\n",
            newText: "alpha\nbeta two\ngamma\ndelta\nepsilon\n"
        )
        precondition(sbs.hunkStartRowIDs.count == 2, "Expected 2 hunks, got \(sbs.hunkStartRowIDs.count)")
        precondition(sbs.rows[1].leftKind == .removed && sbs.rows[1].rightKind == .added)
        precondition(sbs.rows[1].leftHighlightRange != nil && sbs.rows[1].rightHighlightRange != nil)
        precondition(sbs.rows[4].leftKind == .empty && sbs.rows[4].rightKind == .added)

        // Compact mode collapses long unchanged stretches
        let longOld = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var longNewLines = (1...30).map { "line \($0)" }
        longNewLines[0] = "line 1 edited"
        longNewLines[29] = "line 30 edited"
        let longSBS = GitSideBySideDiff.build(oldText: longOld, newText: longNewLines.joined(separator: "\n") + "\n")
        let compact = longSBS.compactItems(contextLines: 2)
        precondition(compact.contains { if case .collapsed = $0 { return true }; return false }, "Compact view should collapse unchanged middle lines")

        // Working file & commit side-by-side presentation in Workspace
        model.edit(originalMain + "% side-by-side check\n")
        precondition(model.save())
        try await wait("modified for sbs") { model.gitSnapshot?.unstagedFiles.contains { $0.path == "main.tex" } == true }
        let sbsFile = try preconditionUnwrap(model.gitSnapshot?.unstagedFiles.first { $0.path == "main.tex" }, "sbs main.tex")
        model.showGitDiff(for: sbsFile)
        try await wait("gitDiffPresentation opened") { model.gitDiffPresentation?.id == sbsFile.id }
        precondition(model.gitDiffPresentation?.sideBySide.addedCount == 1)
        model.dismissGitDiff()
        precondition(model.gitDiffPresentation == nil)

        if let latestCommit = model.gitSnapshot?.recentCommits.first {
            model.showGitCommitDiff(for: latestCommit)
            try await wait("commit side-by-side opened") { model.gitDiffPresentation?.id == latestCommit.id }
            precondition(model.gitDiffPresentation?.commitFiles.isEmpty == false)
            model.dismissGitDiff()
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func preconditionUnwrap<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw Failure("Missing \(label)") }
        return value
    }

    @MainActor private static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("Timed out: \(label)")
    }
}
