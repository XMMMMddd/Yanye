import Darwin
import Foundation

// MARK: - Socket Bridge Client

enum BridgeError: LocalizedError {
    case appNotRunning(String)
    case connectionFailed(String)
    case remoteError(String)
    case invalidArguments(String)

    var errorDescription: String? {
        switch self {
        case .appNotRunning(let path):
            "砚页（YanYe）当前未运行（未找到通信接口 \(path)）。请先打开砚页。"
        case .connectionFailed(let detail):
            "连接砚页失败：\(detail)"
        case .remoteError(let detail):
            detail
        case .invalidArguments(let detail):
            detail
        }
    }
}

enum BridgeClient {
    static var defaultSocketPath: String {
        if let override = ProcessInfo.processInfo.environment["YANYE_SOCKET"], !override.isEmpty {
            return override
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let candidate = support.appendingPathComponent("YanYe/bridge.sock").path
        if candidate.utf8CString.count <= 103 {
            return candidate
        }
        return "/tmp/yanye-\(getuid()).sock"
    }

    static func call(method: String, params: [String: Any] = [:], socketPath: String = defaultSocketPath) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw BridgeError.appNotRunning(socketPath)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw BridgeError.connectionFailed(String(cString: strerror(errno)))
        }
        defer { Darwin.close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= maxLen else {
            throw BridgeError.connectionFailed("Socket path too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in bytes.enumerated() {
                raw[index] = UInt8(bitPattern: byte)
            }
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            throw BridgeError.appNotRunning(socketPath)
        }

        let reqObj: [String: Any] = [
            "id": UUID().uuidString,
            "method": method,
            "params": params
        ]
        var reqData = try JSONSerialization.data(withJSONObject: reqObj, options: [])
        reqData.append(0x0A)

        try reqData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < reqData.count {
                let wrote = Darwin.write(fd, base.advanced(by: sent), reqData.count - sent)
                if wrote <= 0 {
                    throw BridgeError.connectionFailed("Failed writing to bridge socket")
                }
                sent += wrote
            }
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            response.append(contentsOf: chunk[0..<n])
            if response.contains(0x0A) { break }
        }
        let line = response.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true).first.map { Data($0) } ?? response
        guard let json = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw BridgeError.connectionFailed("Invalid JSON response from YanYe")
        }
        if (json["ok"] as? Bool) != true {
            let msg = json["error"] as? String ?? "Unknown YanYe bridge error"
            throw BridgeError.remoteError(msg)
        }
        return json["result"] as? [String: Any] ?? [:]
    }
}

// MARK: - Standalone Bundle Resource Helpers

enum StandaloneResources {
    static func appBundleURL() -> URL? {
        let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        // .../YanYe.app/Contents/MacOS/yanye -> .../YanYe.app
        let candidate = execURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if candidate.pathExtension == "app" {
            return candidate
        }
        return nil
    }

    static func bundledResourcesURL() -> URL? {
        guard let app = appBundleURL() else { return nil }
        let res = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        return FileManager.default.fileExists(atPath: res.path) ? res : nil
    }

    static func resolveAcademicSkillDirectory(projectDirectory: URL?) -> URL? {
        let fm = FileManager.default
        if let projectDirectory {
            for rel in [".agents/skills/academic-writing", ".claude/skills/academic-writing"] {
                let dir = projectDirectory.appendingPathComponent(rel, isDirectory: true)
                if fm.fileExists(atPath: dir.appendingPathComponent("SKILL.md").path) {
                    return dir
                }
            }
        }
        if let res = bundledResourcesURL() {
            let bundled = res.appendingPathComponent("AcademicWritingSkill", isDirectory: true)
            if fm.fileExists(atPath: bundled.appendingPathComponent("SKILL.md").path) {
                return bundled
            }
        }
        return nil
    }

    static func installSkillStandalone(into projectDir: URL, target: String) throws -> [String] {
        guard let res = bundledResourcesURL() else {
            throw BridgeError.invalidArguments("未找到内置的 AcademicWritingSkill 资源目录（请从 砚页.app/Contents/MacOS/yanye 运行）。")
        }
        let academicSrc = res.appendingPathComponent("AcademicWritingSkill", isDirectory: true)
        let yanYeSrc = res.appendingPathComponent("YanYeSkill", isDirectory: true)
        guard FileManager.default.fileExists(atPath: academicSrc.path) else {
            throw BridgeError.invalidArguments("缺少 AcademicWritingSkill 资源。")
        }
        let targets: [String]
        switch target.lowercased() {
        case "claude": targets = [".claude/skills"]
        case "both": targets = [".agents/skills", ".claude/skills"]
        default: targets = [".agents/skills"]
        }
        let fm = FileManager.default
        var installed: [String] = []
        for rel in targets {
            let root = projectDir.appendingPathComponent(rel, isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let academicDst = root.appendingPathComponent("academic-writing", isDirectory: true)
            if fm.fileExists(atPath: academicDst.path) { try fm.removeItem(at: academicDst) }
            try fm.copyItem(at: academicSrc, to: academicDst)
            installed.append(academicDst.path)

            if fm.fileExists(atPath: yanYeSrc.path) {
                let yanYeDst = root.appendingPathComponent("yanye-editor", isDirectory: true)
                if fm.fileExists(atPath: yanYeDst.path) { try fm.removeItem(at: yanYeDst) }
                try fm.copyItem(at: yanYeSrc, to: yanYeDst)
                installed.append(yanYeDst.path)
            }
        }
        return installed
    }

    static func checks(forPreset preset: String?) -> [String] {
        switch (preset ?? "recommended").lowercased() {
        case "all":
            return [
                "paragraph-structure", "unfinished-content", "plain-language", "claim-strength",
                "connective-repetition", "sentence-length", "method-exposition", "noun-chains",
                "terminology-consistency", "abbreviation-first-use", "heading-abbreviations", "abbreviation-frequency",
                "mathematical-notation", "figure-table", "cross-reference", "citation-consistency",
                "number-reporting", "table-numbers", "journal-conventions"
            ]
        case "language":
            return [
                "paragraph-structure", "unfinished-content", "plain-language", "claim-strength",
                "connective-repetition", "sentence-length", "method-exposition", "noun-chains"
            ]
        case "references":
            return [
                "mathematical-notation", "figure-table", "cross-reference", "citation-consistency",
                "number-reporting", "table-numbers", "journal-conventions"
            ]
        default:
            return [
                "unfinished-content", "plain-language", "claim-strength", "abbreviation-first-use",
                "mathematical-notation", "figure-table", "cross-reference", "citation-consistency"
            ]
        }
    }

    static func runStandaloneAudit(file: URL, checks: [String], glossary: URL?) throws -> [String: Any] {
        let projectDir = file.deletingLastPathComponent()
        guard let skillDir = resolveAcademicSkillDirectory(projectDirectory: projectDir) else {
            throw BridgeError.invalidArguments("未找到 academic-writing skill 目录。")
        }
        guard let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else {
            throw BridgeError.invalidArguments("未找到 python3。")
        }

        var results: [[String: Any]] = []
        var totalCandidates = 0
        for name in checks {
            let script = skillDir.appendingPathComponent("scripts/check-\(name).py")
            guard FileManager.default.fileExists(atPath: script.path) else { continue }
            var args = [script.path, file.path, "--json"]
            if name == "terminology-consistency", let glossary {
                args.append(contentsOf: ["--glossary", glossary.path])
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: python)
            proc.arguments = args
            proc.currentDirectoryURL = projectDir
            var env = ProcessInfo.processInfo.environment
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env["PYTHONIOENCODING"] = "utf-8"
            proc.environment = env
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                var item: [String: Any] = ["check": name, "exitCode": proc.terminationStatus]
                if let audit = parsed["audit"] as? [String: Any] {
                    let count = audit["candidateCount"] as? Int ?? 0
                    totalCandidates += count
                    item["candidateCount"] = count
                    item["findings"] = audit["findings"] ?? []
                } else if let conv = parsed["conventions"] as? [String: Any] {
                    let count = conv["candidateCount"] as? Int ?? 0
                    totalCandidates += count
                    item["candidateCount"] = count
                    item["findings"] = conv["findings"] ?? []
                } else if let freq = parsed["frequency"] as? [String: Any] {
                    let count = freq["candidateCount"] as? Int ?? 0
                    totalCandidates += count
                    item["candidateCount"] = count
                    item["entries"] = freq["entries"] ?? []
                }
                item["output"] = parsed["output"] ?? ""
                results.append(item)
            }
        }
        return [
            "targetPath": file.path,
            "skillSourcePath": skillDir.path,
            "totalCandidates": totalCandidates,
            "results": results
        ]
    }
}

// MARK: - CLI Argument Parsing

struct ArgParser {
    var positional: [String] = []
    var flags: Set<String> = []
    var options: [String: String] = [:]

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                let key = String(arg.dropFirst(2))
                if let eq = key.firstIndex(of: "=") {
                    options[String(key[..<eq])] = String(key[key.index(after: eq)...])
                } else if i + 1 < args.count, !args[i + 1].hasPrefix("--"),
                          !["json", "stdin", "wait", "no-wait", "selection", "cursor", "focus", "show-in-app", "help"].contains(key) {
                    options[key] = args[i + 1]
                    i += 1
                } else {
                    flags.insert(key)
                }
            } else {
                positional.append(arg)
            }
            i += 1
        }
    }

    func int(_ key: String) -> Int? { options[key].flatMap(Int.init) }
}

func printJSON(_ object: Any) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

// MARK: - MCP Stdio Server (JSON-RPC 2.0)

enum MCPServer {
    static let protocolVersion = "2024-11-05"

    static let toolDefinitions: [[String: Any]] = [
        [
            "name": "yanye_list_windows",
            "description": "List all open YanYe (砚页) LaTeX editor windows, active files, dirty state, and build state.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]]
        ],
        [
            "name": "yanye_get_context",
            "description": "Get live context from the active YanYe editor window: cursor line/column, selected text, current heading, surrounding source lines, project files, PDF stats, and academic-writing skill install status.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Optional file path to target a specific window"],
                    "surroundingLines": ["type": "integer", "description": "Lines of context above/below cursor (default 15)"]
                ]
            ]
        ],
        [
            "name": "yanye_read_buffer",
            "description": "Read the live in-memory buffer of an open LaTeX/BibTeX file in YanYe (including unsaved edits).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Optional file path (defaults to active buffer)"],
                    "startLine": ["type": "integer", "description": "1-based start line"],
                    "endLine": ["type": "integer", "description": "1-based end line"]
                ]
            ]
        ],
        [
            "name": "yanye_edit_buffer",
            "description": "Edit an open buffer inside YanYe with full undo (⌘Z) support. Supports replacing line ranges, replacing the current selection, or inserting at the cursor.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Optional file path (defaults to active buffer)"],
                    "mode": ["type": "string", "enum": ["replace_lines", "replace_selection", "insert_at_cursor", "replace_range"], "description": "Edit mode (default replace_lines)"],
                    "startLine": ["type": "integer", "description": "1-based start line for replace_lines"],
                    "endLine": ["type": "integer", "description": "1-based end line for replace_lines"],
                    "offset": ["type": "integer", "description": "UTF-16 offset for replace_range"],
                    "length": ["type": "integer", "description": "UTF-16 length for replace_range"],
                    "text": ["type": "string", "description": "Replacement or inserted text"]
                ],
                "required": ["text"]
            ]
        ],
        [
            "name": "yanye_save_document",
            "description": "Save dirty buffers in the active YanYe window to disk.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Optional file path to target window"]
                ]
            ]
        ],
        [
            "name": "yanye_open_or_navigate",
            "description": "Open a file or navigate the cursor in YanYe to a specific file, line, and column with visual highlight.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Path to file to open or switch to"],
                    "line": ["type": "integer", "description": "1-based line number"],
                    "column": ["type": "integer", "description": "1-based column number"],
                    "focusWindow": ["type": "boolean", "description": "Bring YanYe window to foreground"]
                ]
            ]
        ],
        [
            "name": "yanye_compile_pdf",
            "description": "Trigger LaTeX compilation in YanYe and return structured build status, duration, first error location, and log excerpt.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Optional file path to select window"],
                    "recipe": ["type": "string", "description": "Optional recipe name (e.g. XeLaTeX, pdfLaTeX, LuaLaTeX)"],
                    "wait": ["type": "boolean", "description": "Wait for compilation to finish (default true)"]
                ]
            ]
        ],
        [
            "name": "yanye_sync_to_pdf",
            "description": "Run SyncTeX forward synchronization from the source cursor (or given line) to the PDF preview pane.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "line": ["type": "integer", "description": "Optional 1-based line number to sync from"]
                ]
            ]
        ],
        [
            "name": "yanye_run_academic_audit",
            "description": "Run the bundled or workspace academic-writing checks on the manuscript and optionally show results in YanYe's Academic Audit panel.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Optional explicit .tex file path"],
                    "preset": ["type": "string", "enum": ["recommended", "language", "references", "all"], "description": "Check preset (default recommended)"],
                    "checks": ["type": "array", "items": ["type": "string"], "description": "Specific check names (e.g. plain-language, citation-consistency)"],
                    "scope": ["type": "string", "enum": ["project", "active"], "description": "Audit project root or active file"],
                    "glossary": ["type": "string", "description": "Optional terminology glossary JSON path"],
                    "showInApp": ["type": "boolean", "description": "Show findings in YanYe's Academic Audit drawer (default true)"]
                ]
            ]
        ],
        [
            "name": "yanye_install_academic_skill",
            "description": "Install the academic-writing and yanye-editor skills into a working directory (.agents/skills and/or .claude/skills).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "projectDirectory": ["type": "string", "description": "Target workspace directory (defaults to open YanYe project directory)"],
                    "target": ["type": "string", "enum": ["agents", "claude", "both"], "description": "Install target (default agents)"]
                ]
            ]
        ]
    ]

    static func run() {
        setbuf(stdout, nil)
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let method = req["method"] as? String ?? ""
            let id = req["id"]
            let params = req["params"] as? [String: Any] ?? [:]

            // Notifications have no id and expect no response
            if id == nil { continue }

            let response = handle(method: method, id: id!, params: params)
            if let out = try? JSONSerialization.data(withJSONObject: response, options: []),
               let text = String(data: out, encoding: .utf8) {
                print(text)
            }
        }
    }

    private static func okResponse(id: Any, result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func handle(method: String, id: Any, params: [String: Any]) -> [String: Any] {
        switch method {
        case "initialize":
            return okResponse(id: id, result: [
                "protocolVersion": protocolVersion,
                "capabilities": ["tools": [:] as [String: Any]],
                "serverInfo": ["name": "yanye", "version": "0.7.0"]
            ])
        case "ping":
            return okResponse(id: id, result: [:] as [String: Any])
        case "tools/list":
            return okResponse(id: id, result: ["tools": toolDefinitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            return callTool(name: name, args: args, id: id)
        default:
            return errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static func callTool(name: String, args: [String: Any], id: Any) -> [String: Any] {
        do {
            let result: [String: Any]
            switch name {
            case "yanye_list_windows":
                result = try BridgeClient.call(method: "list_windows", params: args)
            case "yanye_get_context":
                result = try BridgeClient.call(method: "get_context", params: args)
            case "yanye_read_buffer":
                result = try BridgeClient.call(method: "read_buffer", params: args)
            case "yanye_edit_buffer":
                result = try BridgeClient.call(method: "edit_buffer", params: args)
            case "yanye_save_document":
                result = try BridgeClient.call(method: "save_document", params: args)
            case "yanye_open_or_navigate":
                if let file = args["file"] as? String, !FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath) {
                    _ = file // fall through to bridge error cleanly
                }
                if args["line"] != nil {
                    result = try BridgeClient.call(method: "navigate", params: args)
                } else if let file = args["file"] as? String {
                    var openParams = args
                    openParams["path"] = file
                    result = try BridgeClient.call(method: "open_file", params: openParams)
                } else {
                    result = try BridgeClient.call(method: "navigate", params: args)
                }
            case "yanye_compile_pdf":
                result = try BridgeClient.call(method: "compile", params: args)
            case "yanye_sync_to_pdf":
                result = try BridgeClient.call(method: "sync_to_pdf", params: args)
            case "yanye_run_academic_audit":
                if FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath) {
                    result = try BridgeClient.call(method: "run_audit", params: args)
                } else if let file = args["file"] as? String {
                    let checks = (args["checks"] as? [String]) ?? StandaloneResources.checks(forPreset: args["preset"] as? String)
                    let glossary = (args["glossary"] as? String).map { URL(fileURLWithPath: $0) }
                    result = try StandaloneResources.runStandaloneAudit(file: URL(fileURLWithPath: file), checks: checks, glossary: glossary)
                } else {
                    throw BridgeError.appNotRunning(BridgeClient.defaultSocketPath)
                }
            case "yanye_install_academic_skill":
                if FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath) {
                    result = try BridgeClient.call(method: "install_skill", params: args)
                } else if let dir = args["projectDirectory"] as? String {
                    let installed = try StandaloneResources.installSkillStandalone(into: URL(fileURLWithPath: dir), target: args["target"] as? String ?? "agents")
                    result = ["projectDirectory": dir, "installedPaths": installed]
                } else {
                    throw BridgeError.appNotRunning(BridgeClient.defaultSocketPath)
                }
            default:
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(name)")
            }

            let textData = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            let text = String(data: textData, encoding: .utf8) ?? "{}"
            return okResponse(id: id, result: [
                "content": [["type": "text", "text": text]],
                "isError": false
            ])
        } catch {
            return okResponse(id: id, result: [
                "content": [["type": "text", "text": error.localizedDescription]],
                "isError": true
            ])
        }
    }
}

// MARK: - CLI Entry Point

func printUsage() {
    print("""
    yanye — 砚页 (YanYe) 命令行与 AI 交互工具

    用法:
      yanye status [--json]
      yanye context [--lines N] [--file PATH] [--json]
      yanye read [--file PATH] [--start-line L1] [--end-line L2] [--json]
      yanye edit [--file PATH] [--start-line L1 --end-line L2 | --selection | --cursor] (--text STR | --stdin) [--json]
      yanye open <path> [--line N] [--column M]
      yanye navigate [--file PATH] --line N [--column M] [--focus]
      yanye save [--json]
      yanye compile [--no-wait] [--recipe NAME] [--json]
      yanye sync-pdf [--line N]
      yanye audit [<file>] [--preset recommended|language|references|all] [--checks c1,c2] [--glossary PATH] [--show-in-app] [--json]
      yanye install-skill [<project-dir>] [--target agents|claude|both]
      yanye mcp-config
      yanye mcp
    """)
}

func runCLI() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let cmd = args.first else {
        printUsage()
        return
    }
    let parsed = ArgParser(Array(args.dropFirst()))
    if parsed.flags.contains("help") || cmd == "-h" || cmd == "--help" {
        printUsage()
        return
    }

    switch cmd {
    case "mcp":
        MCPServer.run()

    case "mcp-config":
        let path = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
        print("""
        {
          "mcpServers": {
            "yanye": {
              "command": "\(path)",
              "args": ["mcp"]
            }
          }
        }
        """)

    case "ping":
        let res = try BridgeClient.call(method: "ping")
        printJSON(res)

    case "status":
        let res = try BridgeClient.call(method: "list_windows")
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            let windows = res["windows"] as? [[String: Any]] ?? []
            if windows.isEmpty {
                print("没有打开的砚页文稿窗口。")
            } else {
                for w in windows {
                    let marker = (w["isKey"] as? Bool) == true ? "*" : " "
                    let title = w["title"] as? String ?? ""
                    let active = w["activeFile"] as? String ?? ""
                    let state = w["buildState"] as? String ?? ""
                    print("\(marker) \(title)  [\(state)]  \(active)")
                }
            }
        }

    case "context":
        var params: [String: Any] = [:]
        if let lines = parsed.int("lines") { params["surroundingLines"] = lines }
        if let file = parsed.options["file"] { params["file"] = URL(fileURLWithPath: file).standardizedFileURL.path }
        let res = try BridgeClient.call(method: "get_context", params: params)
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            let file = res["activeFile"] as? String ?? res["windowTitle"] as? String ?? ""
            let cursor = res["cursor"] as? [String: Any] ?? [:]
            let line = cursor["line"] as? Int ?? 1
            let col = cursor["column"] as? Int ?? 1
            print("文件: \(file)")
            print("光标: L\(line):C\(col)  排版: \(res["buildState"] as? String ?? "")")
            if let heading = res["currentHeading"] as? [String: Any], let title = heading["title"] as? String {
                print("当前章节: \(title)")
            }
            if let sel = res["selection"] as? [String: Any], let txt = sel["text"] as? String, !txt.isEmpty {
                print("选中文本:\n\(txt)")
            }
            if let lines = res["surroundingLines"] as? [[String: Any]] {
                print("--- 光标周边 ---")
                for item in lines {
                    let ln = item["line"] as? Int ?? 0
                    let mark = ln == line ? ">" : " "
                    print("\(mark)\(String(format: "%4d", ln)) | \(item["text"] as? String ?? "")")
                }
            }
        }

    case "read":
        var params: [String: Any] = [:]
        if let file = parsed.options["file"] { params["file"] = URL(fileURLWithPath: file).standardizedFileURL.path }
        if let s = parsed.int("start-line") { params["startLine"] = s }
        if let e = parsed.int("end-line") { params["endLine"] = e }
        let res = try BridgeClient.call(method: "read_buffer", params: params)
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            print(res["content"] as? String ?? "")
        }

    case "edit":
        let text: String
        if parsed.flags.contains("stdin") {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            text = String(data: data, encoding: .utf8) ?? ""
        } else if let explicit = parsed.options["text"] {
            text = explicit
        } else {
            throw BridgeError.invalidArguments("edit 需要 --text 或 --stdin 参数")
        }
        var params: [String: Any] = ["text": text]
        if let file = parsed.options["file"] { params["file"] = URL(fileURLWithPath: file).standardizedFileURL.path }
        if parsed.flags.contains("selection") {
            params["mode"] = "replace_selection"
        } else if parsed.flags.contains("cursor") {
            params["mode"] = "insert_at_cursor"
        } else if let s = parsed.int("start-line") {
            params["mode"] = "replace_lines"
            params["startLine"] = s
            params["endLine"] = parsed.int("end-line") ?? s
        } else {
            throw BridgeError.invalidArguments("请指定编辑方式：--start-line/--end-line、--selection 或 --cursor")
        }
        let res = try BridgeClient.call(method: "edit_buffer", params: params)
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            print("已更新 \(res["file"] as? String ?? "")（光标 L\(res["line"] as? Int ?? 1):C\(res["column"] as? Int ?? 1)）")
        }

    case "open":
        guard let rawPath = parsed.positional.first else {
            throw BridgeError.invalidArguments("open 需要文件路径参数")
        }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        if !FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath),
           let appURL = StandaloneResources.appBundleURL() {
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launcher.arguments = ["-a", appURL.path]
            try? launcher.run()
            for _ in 0..<30 {
                if FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath) { break }
                usleep(100_000)
            }
        }
        var params: [String: Any] = ["path": url.path]
        if let line = parsed.int("line") { params["line"] = line }
        if let col = parsed.int("column") { params["column"] = col }
        let res = try BridgeClient.call(method: "open_file", params: params)
        if parsed.flags.contains("json") { printJSON(res) }
        else { print("已打开 \(res["activeFile"] as? String ?? url.path)") }

    case "navigate":
        guard let line = parsed.int("line") else {
            throw BridgeError.invalidArguments("navigate 需要 --line 参数")
        }
        var params: [String: Any] = ["line": line, "focusWindow": parsed.flags.contains("focus")]
        if let col = parsed.int("column") { params["column"] = col }
        if let file = parsed.options["file"] { params["file"] = URL(fileURLWithPath: file).standardizedFileURL.path }
        let res = try BridgeClient.call(method: "navigate", params: params)
        if parsed.flags.contains("json") { printJSON(res) }
        else { print("已跳转到 L\(res["line"] as? Int ?? line):C\(res["column"] as? Int ?? 1)") }

    case "save":
        let res = try BridgeClient.call(method: "save_document")
        if parsed.flags.contains("json") { printJSON(res) }
        else { print((res["saved"] as? Bool) == true ? "已保存" : "保存未完成") }

    case "compile":
        var params: [String: Any] = ["wait": !parsed.flags.contains("no-wait")]
        if let recipe = parsed.options["recipe"] { params["recipe"] = recipe }
        let res = try BridgeClient.call(method: "compile", params: params)
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            let state = res["buildStateTitle"] as? String ?? ""
            print("排版结果: \(state)")
            if let err = res["firstError"] as? [String: Any] {
                print("首个报错: \(err["file"] as? String ?? ""):\(err["line"] as? Int ?? 0)")
            }
        }

    case "sync-pdf":
        var params: [String: Any] = [:]
        if let line = parsed.int("line") { params["line"] = line }
        let res = try BridgeClient.call(method: "sync_to_pdf", params: params)
        if parsed.flags.contains("json") { printJSON(res) }
        else { print((res["synced"] as? Bool) == true ? "已定位到 PDF 第 \(res["page"] as? Int ?? 1) 页" : "当前 PDF 缺少 SyncTeX 信息") }

    case "audit":
        var params: [String: Any] = ["showInApp": parsed.flags.contains("show-in-app")]
        if let file = parsed.positional.first {
            params["file"] = URL(fileURLWithPath: file).standardizedFileURL.path
        }
        if let preset = parsed.options["preset"] { params["preset"] = preset }
        if let rawChecks = parsed.options["checks"] {
            params["checks"] = rawChecks.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        if let glossary = parsed.options["glossary"] {
            params["glossary"] = URL(fileURLWithPath: glossary).standardizedFileURL.path
        }

        let res: [String: Any]
        if FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath) {
            res = try BridgeClient.call(method: "run_audit", params: params)
        } else if let file = params["file"] as? String {
            let checks = (params["checks"] as? [String]) ?? StandaloneResources.checks(forPreset: params["preset"] as? String)
            let glossary = (params["glossary"] as? String).map { URL(fileURLWithPath: $0) }
            res = try StandaloneResources.runStandaloneAudit(file: URL(fileURLWithPath: file), checks: checks, glossary: glossary)
        } else {
            throw BridgeError.appNotRunning(BridgeClient.defaultSocketPath)
        }
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            print("检查目标: \(res["targetPath"] as? String ?? "")")
            let results = res["results"] as? [[String: Any]] ?? []
            for item in results {
                let check = item["check"] as? String ?? ""
                let findings = item["findings"] as? [[String: Any]] ?? []
                print("[\(check)] 候选项: \(findings.count)")
                for f in findings.prefix(10) {
                    let ln = f["line"] as? Int ?? 0
                    let msg = f["message"] as? String ?? f["kind"] as? String ?? ""
                    print("  L\(ln): \(msg)")
                }
            }
        }

    case "install-skill":
        let target = parsed.options["target"] ?? "agents"
        let explicitDir = parsed.positional.first.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let res: [String: Any]
        if FileManager.default.fileExists(atPath: BridgeClient.defaultSocketPath) {
            var params: [String: Any] = ["target": target]
            if let explicitDir { params["projectDirectory"] = explicitDir }
            res = try BridgeClient.call(method: "install_skill", params: params)
        } else {
            let dir = explicitDir ?? FileManager.default.currentDirectoryPath
            let installed = try StandaloneResources.installSkillStandalone(into: URL(fileURLWithPath: dir), target: target)
            res = ["projectDirectory": dir, "installedPaths": installed]
        }
        if parsed.flags.contains("json") {
            printJSON(res)
        } else {
            print("已引入学术写作与砚页 AI Skill 到 \(res["projectDirectory"] as? String ?? "")")
            for p in (res["installedPaths"] as? [String] ?? []) {
                print("  - \(p)")
            }
        }

    default:
        printUsage()
        throw BridgeError.invalidArguments("未知命令：\(cmd)")
    }
}

do {
    try runCLI()
} catch {
    fputs("错误: \(error.localizedDescription)\n", stderr)
    exit(1)
}
