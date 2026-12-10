import AppKit
import Foundation

@MainActor
private final class TestBridgeHost: AIBridgeHost {
    var bridgeWindows: [AIBridgeWindow] = []
    func openDocumentForBridge(_ url: URL) -> AIBridgeWindow? {
        guard let w = try? ManuscriptWindow(file: url, example: false) else { return nil }
        bridgeWindows.append(w)
        return w
    }
}

@main
struct AcademicSkillAndBridgeTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        try await run()
        print("Academic skill and AI bridge tests passed")
    }

    @MainActor private static func run() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("YanYe-AcademicAI-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        try await verifyScholarWriteUpdate(in: temp)

        let mainURL = temp.appendingPathComponent("main.tex")
        try #"""
        \documentclass{article}
        \begin{document}
        \section{Introduction}
        需要指出的是，总而言之，这种方法并不代表绝对正确。
        TODO: complete this derivation.
        See \ref{fig:missing} for details.
        \end{document}
        """#.write(to: mainURL, atomically: true, encoding: .utf8)

        let controller = try ManuscriptWindow(file: mainURL, example: false)
        // Ensure NSHostingController & SourceEditor mount cleanly
        controller.window?.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(120))

        let installed = try AcademicSkillManager.installSkill(into: temp)
        precondition(installed.path == temp.appendingPathComponent("skill").path)
        precondition(fm.fileExists(atPath: installed.appendingPathComponent("SKILL.md").path))
        precondition(AcademicReviewProfile.hasIntegration(in: installed))
        precondition(!fm.fileExists(atPath: temp.appendingPathComponent(".agents").path))
        precondition(!fm.fileExists(atPath: temp.appendingPathComponent(".claude").path))
        controller.model.refreshSkillInstallStatus()
        precondition(controller.model.skillInstallStatus.isInstalledInProject)

        controller.model.refreshProjectFiles(notify: false)
        precondition(controller.model.files.contains { $0.path == installed.appendingPathComponent("SKILL.md").path })

        try await verifyAcademicReviewFile(in: controller.model, mainFile: mainURL)

        // 3. Test navigation & undo-safe edit
        precondition(controller.model.navigate(to: mainURL, line: 5, column: 1))
        precondition(controller.model.cursor.line == 5, "Expected cursor at line 5")
        let edited = try controller.model.applyBridgeEdit(
            target: .lines(start: 5, end: 5),
            replacement: "Derivation completed in Appendix A.\n"
        )
        precondition(edited.file == mainURL.standardizedFileURL.path)
        precondition(controller.model.text.contains("Derivation completed in Appendix A."))
        controller.model.undoManager.undo()
        precondition(controller.model.text.contains("TODO: complete this derivation."), "Undo must restore original line")

        let sibling = temp.appendingPathComponent("chapter.tex")
        try "Chapter source\n".write(to: sibling, atomically: true, encoding: .utf8)
        _ = try controller.model.applyBridgeEdit(file: sibling, target: .lines(start: 1, end: 1), replacement: "Edited chapter\n")
        precondition(controller.model.text == "Edited chapter\n" && controller.model.editor?.string == controller.model.text)
        precondition(controller.model.bufferText(for: mainURL)?.contains("TODO: complete this derivation.") == true)
        try await Task.sleep(for: .milliseconds(30))
        controller.model.undoManager.undo()
        precondition(controller.model.text == "Chapter source\n", "Undo must be registered with the edited buffer")
        precondition(controller.model.openBuffer(mainURL))
        try await Task.sleep(for: .milliseconds(30))

        // 4. Test live Unix socket bridge + yanye CLI & MCP stdio (use short /tmp path due to 104-byte sun_path limit)
        let sockURL = URL(fileURLWithPath: "/tmp/yanye-test-\(ProcessInfo.processInfo.processIdentifier).sock")
        defer { try? fm.removeItem(at: sockURL) }
        let host = TestBridgeHost()
        host.bridgeWindows = [controller]
        let server = AIBridgeServer(host: host, socketURL: sockURL)
        server.start()
        defer { server.stop() }

        let cliURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/yanye")
        precondition(fm.isExecutableFile(atPath: cliURL.path), "Expected yanye CLI in app bundle")

        let standaloneAudit = try await runCLI(cliURL, args: ["audit", mainURL.path, "--scope", "active"],
                                               env: ["YANYE_SOCKET": temp.appendingPathComponent("offline.sock").path])
        precondition(standaloneAudit.contains("逐段读完目标文件"))
        precondition(standaloneAudit.contains("/main.tex.review.json"))
        precondition(standaloneAudit.contains("biostatistics-terminology-bank/terms.json"))
        let submissionAudit = try await runCLI(cliURL, args: ["audit", mainURL.path, "--preset", "submission"],
                                               env: ["YANYE_SOCKET": temp.appendingPathComponent("offline.sock").path])
        precondition(submissionAudit.contains("`journal-conventions`") && submissionAudit.contains("期刊官网现行的作者指南"))
        precondition(submissionAudit.contains("`caption-consistency`") && submissionAudit.contains("`terminology-consistency`"))

        // Run CLI `context --json`
        let cliOut = try await runCLI(cliURL, args: ["context", "--json"], env: ["YANYE_SOCKET": sockURL.path])
        let contextJSON = try preconditionUnwrap(
            try JSONSerialization.jsonObject(with: Data(cliOut.utf8)) as? [String: Any],
            "CLI context JSON"
        )
        precondition((contextJSON["activeFile"] as? String) == mainURL.standardizedFileURL.path)

        // Run CLI `edit` -> verify editor text updates
        _ = try await runCLI(
            cliURL,
            args: ["edit", "--start-line", "5", "--end-line", "5", "--text", "% Cleared TODO\n"],
            env: ["YANYE_SOCKET": sockURL.path]
        )
        precondition(controller.model.text.contains("% Cleared TODO"))

        // Run MCP `initialize` + `tools/list` + `tools/call` (`yanye_get_context`)
        let mcpInput = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
        {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"yanye_get_context","arguments":{}}}
        """
        let mcpOut = try await runCLI(cliURL, args: ["mcp"], stdin: mcpInput, env: ["YANYE_SOCKET": sockURL.path])
        let mcpLines = mcpOut.split(separator: "\n").map(String.init)
        precondition(mcpLines.count == 3, "Expected 3 MCP responses, got \(mcpLines.count): \(mcpOut)")
        let toolsResp = try preconditionUnwrap(try JSONSerialization.jsonObject(with: Data(mcpLines[1].utf8)) as? [String: Any], "MCP tools/list")
        let tools = (toolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        precondition(tools.contains { ($0["name"] as? String) == "yanye_get_context" })
        let callResp = try preconditionUnwrap(try JSONSerialization.jsonObject(with: Data(mcpLines[2].utf8)) as? [String: Any], "MCP tools/call")
        let isError = (callResp["result"] as? [String: Any])?["isError"] as? Bool ?? true
        precondition(!isError, "MCP yanye_get_context must succeed")

        // 5. Test bundled Allo font registration & live editor typography switching
        let defaults = UserDefaults.standard
        let savedFontName = defaults.object(forKey: "EditorFontName")
        let savedFontSize = defaults.object(forKey: "EditorFontSize")
        let savedJustified = defaults.object(forKey: "EditorJustifiedAlignment")
        let savedFoldsCitations = defaults.object(forKey: "EditorFoldsCitations")
        let savedRendersSymbols = defaults.object(forKey: "EditorRendersProseSymbols")
        defer {
            if let savedFontName { defaults.set(savedFontName, forKey: "EditorFontName") } else { defaults.removeObject(forKey: "EditorFontName") }
            if let savedFontSize { defaults.set(savedFontSize, forKey: "EditorFontSize") } else { defaults.removeObject(forKey: "EditorFontSize") }
            if let savedJustified { defaults.set(savedJustified, forKey: "EditorJustifiedAlignment") } else { defaults.removeObject(forKey: "EditorJustifiedAlignment") }
            if let savedFoldsCitations { defaults.set(savedFoldsCitations, forKey: "EditorFoldsCitations") } else { defaults.removeObject(forKey: "EditorFoldsCitations") }
            if let savedRendersSymbols { defaults.set(savedRendersSymbols, forKey: "EditorRendersProseSymbols") } else { defaults.removeObject(forKey: "EditorRendersProseSymbols") }
        }
        let recommended = SourceTypography.shared.recommendedFonts()
        precondition(recommended.contains { $0.id == "Allo" }, "Expected bundled Allo font in recommendedFonts")
        let alloFont = SourceTypography.font(named: "Allo", size: 17)
        precondition(alloFont.familyName == "Allo", "Expected Allo family, got \(alloFont.familyName ?? "nil")")
        SourceTypography.shared.setFontName("Allo")
        SourceTypography.shared.setSize(18)
        controller.window?.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let appliedFont = controller.model.editor?.typingAttributes[.font] as? NSFont
        precondition(appliedFont?.familyName == "Allo" && appliedFont?.pointSize == 18,
                     "Expected editor font Allo 18pt, got \(appliedFont?.familyName ?? "nil") \(appliedFont?.pointSize ?? 0)")
        SourceTypography.shared.reset()

        controller.model.cleanup()
    }

    @MainActor private static func verifyAcademicReviewFile(in model: Workspace, mainFile: URL) async throws {
        let sourceBeforeReview = model.text
        let file = try preconditionUnwrap(model.academicReviewFile, "project review file")
        let expected = mainFile.deletingLastPathComponent().appendingPathComponent("main.tex.review.json")
        precondition(file == expected)
        let prompt = model.academicPrompt(for: ["plain-language"])
        precondition(prompt.contains("按章节逐段读完") && prompt.contains(file.path))
        precondition(!prompt.contains("MCP") && !prompt.contains("yanye read"))
        precondition(!prompt.contains("`caption-consistency`"))
        let bank = file.deletingLastPathComponent().appendingPathComponent("biostatistics-terminology-bank/terms.json")
        try FileManager.default.createDirectory(at: bank.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"terms":[{"zh":"自由度","en":"degrees of freedom"}]}"#.utf8).write(to: bank)
        let recommended = model.academicPrompt(for: Array(model.selectedAcademicChecks))
        precondition(model.academicGlossary == bank && recommended.contains(bank.path))
        precondition(recommended.contains("`terminology-consistency`") && recommended.contains("每个概念采用一个规范表达"))
        precondition(recommended.contains("`caption-consistency`") && recommended.contains("正文和补充材料中的同类图"))

        let first: [String: Any] = [
            "id": "issue-1", "check": "plain-language", "kind": "wording", "severity": "review",
            "filePath": "main.tex", "line": 5, "excerpt": "需要指出的是", "message": "可以直接陈述判断"
        ]
        let second = first.merging(["id": "issue-2", "check": "terminology-consistency", "line": 6,
                                    "message": "另一处待处理"]) { _, update in update }
        var review: [String: Any] = [
            "targetPath": "main.tex", "reviewedFiles": ["main.tex"], "findings": [first, second],
            "coverageNotes": "丢失的补充材料待补查"
        ]
        func writeReview() throws {
            try JSONSerialization.data(withJSONObject: review).write(to: file, options: .atomic)
        }
        try writeReview()
        try await waitFor("Review should load from the file") { model.academicReport?.findings.count == 2 }
        precondition(model.academicReport?.coverageNotes == "丢失的补充材料待补查")
        let finding = try preconditionUnwrap(model.academicReport?.findings.first, "file review finding")
        precondition(model.academicFindingFile(finding)?.path == mainFile.path)
        let editPrompt = model.academicPrompt(for: finding)
        precondition(editPrompt.contains(file.path) && editPrompt.contains("issue-1")
            && editPrompt.contains("SKILL.md") && editPrompt.contains("先阅读上方 `Skill 入口` 与 `参考规范` 中对「套话与晦涩表达」的具体要求"))
        let allFindings = try preconditionUnwrap(model.academicReport?.findings, "findings for batch fix")
        let terminologyFinding = try preconditionUnwrap(allFindings.first { $0.check == "terminology-consistency" },
                                                         "terminology finding")
        precondition(model.academicPrompt(for: terminologyFinding).contains(bank.path))
        model.copyAcademicFixAllPrompt(for: allFindings, isFiltered: false)
        let batchClipboard = try preconditionUnwrap(NSPasteboard.general.string(forType: .string), "batch fix clipboard")
        precondition(batchClipboard.contains("全部 2 处") && batchClipboard.contains("issue-1") && batchClipboard.contains("issue-2") && batchClipboard.contains(file.path) && batchClipboard.contains("直接删除复核文件"))
        precondition(batchClipboard.contains("先看 Skill 规范再改稿") && batchClipboard.contains("SKILL.md"))
        precondition(batchClipboard.contains(bank.path) && batchClipboard.contains("每个概念采用一个规范表达"))
        model.removeAcademicFinding(finding)
        let rewritten = try preconditionUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], "review after removal")
        precondition((rewritten["findings"] as? [[String: Any]])?.first?["id"] as? String == "issue-2")
        precondition(rewritten["coverageNotes"] as? String == review["coverageNotes"] as? String)

        review["findings"] = [[String: Any]]()
        try writeReview()
        try await waitFor("External removal should update the panel") { model.academicReport?.findings.isEmpty == true }
        try Data("{".utf8).write(to: file, options: .atomic)
        try await waitFor("A partial write should retain the last complete report") { model.academicReportError != nil }
        precondition(model.academicReport?.findings.isEmpty == true)
        try FileManager.default.removeItem(at: file)
        try await waitFor("Deleting the review file should clear the panel") { model.academicReport == nil }
        precondition(model.academicReportError == nil)
        precondition(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().appendingPathComponent(".yanye").path))
        precondition(model.text == sourceBeforeReview)
        print("PASS Project review file loads, updates, and clears the panel without CLI or MCP")
    }

    @MainActor private static func verifyScholarWriteUpdate(in temp: URL) async throws {
        let fm = FileManager.default
        let bundled = try preconditionUnwrap(AcademicSkillManager.bundledAcademicSkillURL(), "bundled ScholarWrite")
        precondition(!fm.fileExists(atPath: bundled.appendingPathComponent("scripts").path),
                     "The bundled skill contains writing guidance without local checkers")
        let upstream = temp.appendingPathComponent("scholarwrite-upstream", isDirectory: true)
        let project = temp.appendingPathComponent("writing project", isDirectory: true)
        let storage = temp.appendingPathComponent("ScholarWrite storage", isDirectory: true)
        let chapters = project.appendingPathComponent("chapters", isDirectory: true)
        try fm.createDirectory(at: chapters, withIntermediateDirectories: true)
        let main = project.appendingPathComponent("main.tex")
        let chapter = chapters.appendingPathComponent("chapter.tex")
        try #"\documentclass{article}"#.write(to: main, atomically: true, encoding: .utf8)
        try "% !TEX root = ../main.tex\n".write(to: chapter, atomically: true, encoding: .utf8)
        let legacyReport = project.appendingPathComponent(".yanye/main.tex.review.json")
        try fm.createDirectory(at: legacyReport.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"targetPath":"main.tex","reviewedFiles":["main.tex"],"findings":[]}"#.utf8).write(to: legacyReport)
        let workspace = try Workspace(file: chapter)
        defer { workspace.cleanup() }
        precondition(workspace.academicReviewFile == project.appendingPathComponent("main.tex.review.json"))
        precondition(workspace.academicReport?.reviewedFiles == ["main.tex"])
        precondition(!fm.fileExists(atPath: legacyReport.deletingLastPathComponent().path))

        try fm.copyItem(at: bundled, to: upstream)
        let integration = upstream.appendingPathComponent(AcademicReviewProfile.integrationPath)
        try fm.removeItem(at: integration)
        let git = URL(fileURLWithPath: "/usr/bin/git")
        func commit(_ message: String) async throws {
            _ = try await runCLI(git, args: ["-C", upstream.path, "add", "-A"], env: [:])
            _ = try await runCLI(git, args: ["-C", upstream.path, "-c", "user.name=ScholarWrite Tests",
                "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qm", message], env: [:])
        }
        _ = try await runCLI(git, args: ["init", "-q", upstream.path], env: [:])
        try await commit("Initial skill")
        let first = try await workspace.updateAcademicSkill(from: upstream.absoluteString, storage: storage)
        let expected = project.appendingPathComponent("skill", isDirectory: true)
        precondition(first.directory.path == expected.path && first.backup == nil)
        precondition(workspace.skillInstallStatus.resolvedSkillPath == expected.path)
        precondition(workspace.academicPrompt(for: ["plain-language"]).contains(expected.path + "/SKILL.md"))
        precondition(workspace.academicReviewProfile?.checks.contains { $0.id == "plain-language" } == true)
        precondition(!fm.fileExists(atPath: chapters.appendingPathComponent("skill").path))
        precondition(!fm.fileExists(atPath: project.appendingPathComponent(".agents").path))
        precondition(!fm.fileExists(atPath: project.appendingPathComponent(".claude").path))
        let contents = try fm.contentsOfDirectory(atPath: expected.path)
        precondition(contents.allSatisfy { !$0.hasPrefix(".") })

        let original = "Locally edited guidance\n"
        try original.write(to: expected.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let revisionText = "Second ScholarWrite revision\n"
        try revisionText.write(to: upstream.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: integration, withIntermediateDirectories: true)
        let catalogURL = integration.appendingPathComponent("review.json")
        let catalog: [String: Any] = [
            "version": 1, "defaultPreset": "logic",
            "categories": [["id": "reasoning", "title": "推断与证据"]],
            "presets": [["id": "logic", "title": "推断范围", "checks": ["inference-scope"]]],
            "checks": [["id": "inference-scope", "title": "推断范围核对", "category": "reasoning",
                        "summary": "核对推断对象", "references": ["references/full-text-review.md"]]]
        ]
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogURL)
        try "审阅：{{target}} {{#checks}}{{check}} {{title}}{{/checks}}\n".write(
            to: integration.appendingPathComponent("review.md"), atomically: true, encoding: .utf8)
        try "复核：{{check}} {{id}} {{message}}".write(
            to: integration.appendingPathComponent("fix.md"), atomically: true, encoding: .utf8)
        try "批量处理：{{#findings}}{{id}} {{/findings}}".write(
            to: integration.appendingPathComponent("batch-fix.md"), atomically: true, encoding: .utf8)
        try await commit("Update skill")
        let second = try await workspace.updateAcademicSkill(from: upstream.absoluteString, storage: storage)
        let backup = try preconditionUnwrap(second.backup, "previous project skill")
        let updatedText = try String(contentsOf: expected.appendingPathComponent("SKILL.md"), encoding: .utf8)
        let backupText = try String(contentsOf: backup.appendingPathComponent("SKILL.md"), encoding: .utf8)
        precondition(first.revision != second.revision && updatedText == revisionText && backupText == original)

        precondition(workspace.academicReviewProfile?.presets.map(\.title) == ["推断范围"])
        precondition(workspace.selectedAcademicChecks == ["inference-scope"])
        let expectedPrompt = "审阅：\(main.path) inference-scope 推断范围核对"
        precondition(workspace.academicPrompt(for: ["inference-scope"]) == expectedPrompt)
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/yanye")
        let standalone = try await runCLI(cli, args: ["audit", main.path, "--preset", "logic"], env: [:])
        precondition(standalone.trimmingCharacters(in: .newlines) == expectedPrompt)
        let oldReport = try AcademicAuditReport.decode(Data(#"{"targetPath":"main.tex","reviewedFiles":["main.tex"],"findings":[{"id":"old","check":"plain-language","kind":"review","severity":"review","excerpt":"","message":"核对文字"},{"id":"new","check":"inference-scope","kind":"review","severity":"review","excerpt":"","message":"核对推断"}]}"#.utf8))
        precondition(workspace.academicCheckTitle("plain-language") == "plain-language")
        precondition(workspace.academicCheckTitle("inference-scope") == "推断范围核对")
        precondition(workspace.academicPrompt(for: oldReport.findings[0]) == "复核：plain-language old 核对文字")
        precondition(workspace.academicFixAllPrompt(for: oldReport.findings) == "批量处理：old new")

        workspace.showingAcademicAudit = true
        let projectTemplate = expected.appendingPathComponent(AcademicReviewProfile.integrationPath)
            .appendingPathComponent("review.md")
        try "本地模板：{{#checks}}{{title}}{{/checks}}".write(to: projectTemplate, atomically: true, encoding: .utf8)
        try await waitFor("Open panel reloads edited templates") {
            workspace.academicPrompt(for: ["inference-scope"]) == "本地模板：推断范围核对"
        }
        precondition(workspace.selectedAcademicChecks == ["inference-scope"])

        try "{{#findings}}".write(to: integration.appendingPathComponent("batch-fix.md"), atomically: true, encoding: .utf8)
        try await commit("Invalid review template")
        let invalidTemplateUpdate = try? await workspace.updateAcademicSkill(from: upstream.absoluteString, storage: storage)
        precondition(invalidTemplateUpdate == nil)
        precondition(workspace.academicPrompt(for: ["inference-scope"]) == "本地模板：推断范围核对")

        precondition(backup.path.hasPrefix(storage.appendingPathComponent("Backups").path + "/"))
        let installed = try AcademicSkillManager.installSkill(into: project)
        precondition(installed == expected, "Offline install should keep the updated visible copy")

        try fm.removeItem(at: upstream.appendingPathComponent("SKILL.md"))
        try await commit("Incomplete skill")
        let invalidUpdate = try? await workspace.updateAcademicSkill(from: upstream.absoluteString, storage: storage)
        let activeText = try String(contentsOf: expected.appendingPathComponent("SKILL.md"), encoding: .utf8)
        precondition(invalidUpdate == nil && activeText == revisionText)
        print("PASS ScholarWrite updates in the main manuscript's project, preserves local edits in a backup, and retains the active skill after a failed update")
    }

    @MainActor private static func waitFor(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<60 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "AcademicFileReviewTests", code: 1, userInfo: [NSLocalizedDescriptionKey: label])
    }

    private static func runCLI(_ executable: URL, args: [String], stdin: String? = nil, env extra: [String: String]) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executable
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            for (k, v) in extra { env[k] = v }
            process.environment = env
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            if let stdin {
                let inPipe = Pipe()
                process.standardInput = inPipe
                inPipe.fileHandleForWriting.write(Data(stdin.utf8))
                inPipe.fileHandleForWriting.closeFile()
            }
            try process.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let err = String(data: errData, encoding: .utf8) ?? ""
                throw NSError(domain: "AcademicSkillAndBridgeTests", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "CLI failed (\(process.terminationStatus)): \(err)"])
            }
            return String(data: outData, encoding: .utf8) ?? ""
        }.value
    }

    private static func preconditionUnwrap<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else {
            throw NSError(domain: "AcademicSkillAndBridgeTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(name)"])
        }
        return value
    }
}
