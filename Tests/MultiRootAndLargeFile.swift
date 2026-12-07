import AppKit
import PDFKit

@main
struct MultiRootAndLargeFileTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        try await run()
        print("Multi-root and large-file tests passed")
    }

    @MainActor private static func run() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("YanYe-MultiRoot-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let mainURL = temp.appendingPathComponent("main.tex")
        let supplementURL = temp.appendingPathComponent("supplement_snps.tex")
        let tablesURL = temp.appendingPathComponent("supplement_snps_tables.tex")
        let bibURL = temp.appendingPathComponent("references.bib")

        try #"""
        \documentclass{article}
        \begin{document}
        Main manuscript content.
        \end{document}
        """#.write(to: mainURL, atomically: true, encoding: .utf8)

        try #"""
        \documentclass{article}
        \begin{document}
        Supplement intro.
        \input{supplement_snps_tables.tex}
        \end{document}
        """#.write(to: supplementURL, atomically: true, encoding: .utf8)

        var tableLines: [String] = ["% Harmonized SNP tables"]
        for s in 0..<28 {
            tableLines.append("\\section{Exposure \(s)}")
            for t in 0..<27 {
                tableLines.append("\\subsection{Pair \(s)-\(t) \\(\\rightarrow\\)}")
                tableLines.append("\\begin{tabular}{@{}lrrrrrrc@{}}")
                for r in 0..<10 {
                    tableLines.append("  rs100\(r) & 7 & 156356481 & 0 & -0.075009 & 0.016374 & 20.985 & No \\\\")
                }
                tableLines.append("\\end{tabular}")
            }
        }
        try tableLines.joined(separator: "\n").write(to: tablesURL, atomically: true, encoding: .utf8)
        try "@article{key2026, title={Test}, author={Doe}, year={2026}}\n".write(to: bibURL, atomically: true, encoding: .utf8)

        // 1. Open main.tex, then switch via sidebar to supplement_snps.tex and supplement_snps_tables.tex.
        let controller = try ManuscriptWindow(file: mainURL, example: false)
        let model = controller.model
        precondition(model.mainFile == mainURL.standardizedFileURL, "Expected main.tex as initial compilation root")

        model.recipe = .latexmk(.pdfLaTeX)
        model.compile()
        try await wait("main.tex compilation") { model.buildState == .success || model.buildState == .failed }
        precondition(model.buildState == .success, "main.tex should compile: \(model.log)")
        let mainPDF = try preconditionUnwrap(model.pdfData, "main.pdf data")
        let mainDoc = try preconditionUnwrap(PDFDocument(data: mainPDF), "main PDFDocument")
        precondition(mainDoc.page(at: 0)?.string?.contains("Main manuscript content") == true)

        precondition(model.openBuffer(supplementURL))
        precondition(model.mainFile == supplementURL.standardizedFileURL,
                     "Switching to standalone supplement_snps.tex must switch mainFile, got \(String(describing: model.mainFile))")
        precondition(model.pdfData == nil, "Uncompiled supplement_snps.tex should clear main.pdf preview")

        model.recipe = .latexmk(.pdfLaTeX)
        model.compile()
        try await wait("supplement_snps.tex compilation") { model.buildState == .success || model.buildState == .failed }
        precondition(model.buildState == .success, "supplement_snps.tex should compile: \(model.log)")
        let suppPDF = try preconditionUnwrap(model.pdfData, "supplement_snps.pdf data")
        precondition(suppPDF != mainPDF, "Compiled PDF must update when compiling supplement_snps.tex")
        let suppDoc = try preconditionUnwrap(PDFDocument(data: suppPDF), "supplement PDFDocument")
        precondition(suppDoc.page(at: 0)?.string?.contains("Supplement intro") == true)

        // Switching to supplement_snps_tables.tex must stay on supplement_snps.tex (its includer), NOT revert to main.tex.
        let t0 = CFAbsoluteTimeGetCurrent()
        precondition(model.openBuffer(tablesURL))
        let openElapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        precondition(openElapsedMs < 500, "Opening large table file took too long: \(openElapsedMs) ms")
        precondition(model.mainFile == supplementURL.standardizedFileURL,
                     "Included table file must resolve to supplement_snps.tex, got \(String(describing: model.mainFile))")
        precondition(model.pdfData == suppPDF, "Preview must stay on supplement_snps.pdf while editing its included file")

        // Verify cursor & completionIndex on large file and switching back to small file remain fast.
        let t1 = CFAbsoluteTimeGetCurrent()
        _ = model.cursor
        _ = model.completionIndex()
        let queryElapsedMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
        precondition(queryElapsedMs < 200, "Large-file cursor/completionIndex took too long: \(queryElapsedMs) ms")

        precondition(model.openBuffer(supplementURL))
        let t2 = CFAbsoluteTimeGetCurrent()
        _ = model.completionIndex()
        let smallWithLargeSiblingMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000
        precondition(smallWithLargeSiblingMs < 200, "completionIndex with large sibling buffer took too long: \(smallWithLargeSiblingMs) ms")

        // Switching to references.bib preserves current root (supplement_snps.tex).
        precondition(model.openBuffer(bibURL))
        precondition(model.mainFile == supplementURL.standardizedFileURL)

        // Switching back to main.tex restores main.pdf preview.
        precondition(model.openBuffer(mainURL))
        precondition(model.mainFile == mainURL.standardizedFileURL)
        precondition(model.pdfData == mainPDF)

        // 2. Direct open of supplement_snps_tables.tex resolves to supplement_snps.tex.
        let directTables = try Workspace(file: tablesURL)
        precondition(directTables.mainFile == supplementURL.standardizedFileURL,
                     "Opening supplement_snps_tables.tex directly must resolve to supplement_snps.tex")
        directTables.cleanup()

        // 3. Sidebar file actions: create, rename, copy paths, refresh, trash.
        let created = try model.createFile(named: "notes", in: temp)
        precondition(created.lastPathComponent == "notes.tex" && model.files.contains(created))
        precondition(model.openBuffer(created))
        let renamed = try model.renameFile(created, to: "appendix.tex")
        precondition(renamed.lastPathComponent == "appendix.tex")
        precondition(model.active == renamed && model.files.contains(renamed) && !model.files.contains(created))
        model.copyPath(renamed)
        precondition(NSPasteboard.general.string(forType: .string) == renamed.path)
        model.copyRelativePath(renamed)
        precondition(NSPasteboard.general.string(forType: .string) == "appendix.tex")
        try model.performTrashFile(renamed)
        precondition(!model.files.contains(renamed) && model.active != renamed)

        // The file list includes external additions, hidden files, and non-source files at any depth.
        let extraSource = temp.appendingPathComponent("supplement_figures.tex")
        try "".write(to: extraSource, atomically: true, encoding: .utf8)
        let nested = temp.appendingPathComponent("build/figures/export/round-1", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let emptyFolder = temp.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: emptyFolder, withIntermediateDirectories: false)
        let hidden = temp.appendingPathComponent(".gitignore")
        let log = temp.appendingPathComponent("main.log")
        let graphic = nested.appendingPathComponent("workflow.pdf")
        let otherFiles = (0..<260).map { nested.appendingPathComponent("asset-\($0).png") }
        for file in [hidden, log, graphic] + otherFiles {
            try Data().write(to: file)
        }
        model.navigation = .files
        precondition(Set([extraSource, hidden, log, graphic] + otherFiles).isSubset(of: Set(model.files)))
        precondition(model.relativeName(graphic) == "build/figures/export/round-1/workflow.pdf")
        func visibleRows() -> [ProjectFileTree.Row] {
            model.projectFileTree?.visibleRows(expanded: model.expandedProjectFolders) ?? []
        }
        let top = visibleRows()
        precondition(top.allSatisfy { $0.depth == 0 })
        precondition(top.contains { $0.entry.url == emptyFolder && $0.entry.isDirectory })
        precondition(top.contains { $0.entry.url == extraSource && !$0.entry.isDirectory })
        precondition(!top.contains { $0.entry.url == graphic })
        let build = top.first { $0.entry.url.lastPathComponent == "build" }!.entry.url
        model.toggleProjectFolder(build)
        precondition(visibleRows().contains { $0.entry.url.lastPathComponent == "figures" && $0.depth == 1 })
        precondition(!visibleRows().contains { $0.entry.url.lastPathComponent == "export" })
        for name in ["figures", "export", "round-1"] {
            let folder = visibleRows().first { $0.entry.isDirectory && $0.entry.url.lastPathComponent == name }!.entry.url
            model.toggleProjectFolder(folder)
        }
        precondition(visibleRows().contains { $0.entry.url == graphic && $0.depth == 4 })
        model.refreshProjectFiles(notify: false)
        precondition(visibleRows().contains { $0.entry.url == graphic })
        model.toggleProjectFolder(build)
        precondition(!visibleRows().contains { $0.entry.url == graphic })
        precondition(model.openBuffer(extraSource))
        let before = model.textRevision
        precondition(!model.openBuffer(log) && model.statusMessage?.contains("无法打开") == true)
        precondition(model.active == extraSource && model.textRevision == before)
        var openedInNewWindow: URL?
        model.openFileInNewWindow = { openedInNewWindow = $0 }
        model.openInNewWindow(graphic)
        precondition(openedInNewWindow == nil && model.statusMessage?.contains("无法打开") == true)
        model.openInNewWindow(extraSource)
        precondition(openedInNewWindow == extraSource && model.statusMessage == nil)
        try fm.removeItem(at: log)
        model.refreshProjectFiles(notify: false)
        precondition(!model.files.contains(log))

        model.cleanup()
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
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure("Timed out: \(label)")
    }
}
