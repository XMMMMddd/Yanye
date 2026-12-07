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

        // 1. Test installing academic-writing + yanye-editor skills into working directory
        let installed = try AcademicSkillManager.installSkill(into: temp, target: .both)
        precondition(installed.count >= 2, "Expected installed skill folders")
        precondition(fm.fileExists(atPath: temp.appendingPathComponent(".agents/skills/academic-writing/SKILL.md").path))
        precondition(fm.fileExists(atPath: temp.appendingPathComponent(".agents/skills/yanye-editor/SKILL.md").path))
        precondition(fm.fileExists(atPath: temp.appendingPathComponent(".claude/skills/academic-writing/SKILL.md").path))
        controller.model.refreshSkillInstallStatus()
        precondition(controller.model.skillInstallStatus.agentsInstalled)
        precondition(controller.model.skillInstallStatus.claudeInstalled)

        // Verify hidden skill folders do not pollute ProjectFileTree
        controller.model.refreshProjectFiles(notify: false)
        precondition(!controller.model.files.contains { $0.path.contains(".agents") },
                     "Hidden .agents folder must not appear in ProjectFileTree")

        // 2. Test in-app AcademicAuditRunner
        let report = await controller.model.runAcademicAudit(
            checks: [.plainLanguage, .unfinishedContent, .figureTable],
            scope: .projectRoot,
            showPanel: false
        )
        let unwrappedReport = try preconditionUnwrap(report, "Academic audit report")
        precondition(unwrappedReport.failedChecks.isEmpty, "Expected all checks to succeed")
        precondition(unwrappedReport.findings.contains { $0.check == .plainLanguage }, "Expected plain-language findings")
        precondition(unwrappedReport.findings.contains { $0.check == .unfinishedContent }, "Expected unfinished-content findings")
        precondition(unwrappedReport.findings.contains { $0.check == .figureTable }, "Expected figure-table findings")

        // 2b. Test prompt builder for external AI harnesses
        let checkPrompt = controller.model.academicPrompt(for: [.plainLanguage])
        precondition(checkPrompt.contains("check-plain-language.py"))
        precondition(checkPrompt.contains("references/sentences-paragraphs-repetition.md"))
        if let firstFinding = unwrappedReport.findings.first {
            let singlePrompt = controller.model.academicPrompt(for: firstFinding)
            precondition(singlePrompt.contains(firstFinding.kind))
            precondition(singlePrompt.contains("yanye edit"))
        }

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
        precondition(tools.contains { ($0["name"] as? String) == "yanye_run_academic_audit" })
        let callResp = try preconditionUnwrap(try JSONSerialization.jsonObject(with: Data(mcpLines[2].utf8)) as? [String: Any], "MCP tools/call")
        let isError = (callResp["result"] as? [String: Any])?["isError"] as? Bool ?? true
        precondition(!isError, "MCP yanye_get_context must succeed")

        controller.model.cleanup()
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
