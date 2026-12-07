import AppKit
import Combine
import Darwin
import Foundation

@MainActor
protocol AIBridgeWindow: AnyObject {
    var model: Workspace { get }
    var bridgeNSWindow: NSWindow? { get }
}

@MainActor
protocol AIBridgeHost: AnyObject {
    var bridgeWindows: [AIBridgeWindow] { get }
    func openDocumentForBridge(_ url: URL) -> AIBridgeWindow?
}

@MainActor
final class AIBridgeServer {
    nonisolated static var defaultSocketURL: URL {
        if let override = ProcessInfo.processInfo.environment["YANYE_SOCKET"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let candidate = support.appendingPathComponent("YanYe", isDirectory: true).appendingPathComponent("bridge.sock")
        if candidate.path.utf8CString.count <= 103 {
            return candidate
        }
        return URL(fileURLWithPath: "/tmp/yanye-\(getuid()).sock")
    }

    private weak var host: AIBridgeHost?
    private let socketURL: URL
    private let queue = DispatchQueue(label: "app.yanye.aibridge", qos: .userInitiated)
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    init(host: AIBridgeHost, socketURL: URL = AIBridgeServer.defaultSocketURL) {
        self.host = host
        self.socketURL = socketURL
    }

    func start() {
        guard listenFD < 0 else { return }
        let dir = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketURL.path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in pathBytes.enumerated() {
                raw[index] = UInt8(bitPattern: byte)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return
        }
        chmod(socketURL.path, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            unlink(socketURL.path)
            return
        }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler { [fd, path = socketURL.path] in
            Darwin.close(fd)
            unlink(path)
        }
        acceptSource = source
        source.resume()
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
    }

    private nonisolated func acceptPendingConnections() {
        let fd = DispatchQueue.main.sync { self.listenFD }
        guard fd >= 0 else { return }
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(fd, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 { break }
            handleClient(clientFD)
        }
    }

    private nonisolated func handleClient(_ clientFD: Int32) {
        queue.async { [weak self] in
            defer { Darwin.close(clientFD) }
            // Ensure blocking read with generous timeout on client socket
            let flags = fcntl(clientFD, F_GETFL, 0)
            _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)

            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = Darwin.read(clientFD, &chunk, chunk.count)
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                if buffer.contains(0x0A) { break } // newline-delimited JSON
            }
            guard !buffer.isEmpty else { return }
            let requestLine = buffer.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: true).first.map { Data($0) } ?? buffer

            let semaphore = DispatchSemaphore(value: 0)
            var responseData = Data()
            Task { @MainActor [weak self] in
                guard let self else {
                    responseData = Self.encodeResponse(id: nil, ok: false, result: nil, error: "YanYe bridge unavailable")
                    semaphore.signal()
                    return
                }
                responseData = await self.processRequest(requestLine)
                semaphore.signal()
            }
            semaphore.wait()

            var packet = responseData
            packet.append(0x0A)
            packet.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var sent = 0
                while sent < packet.count {
                    let wrote = Darwin.write(clientFD, base.advanced(by: sent), packet.count - sent)
                    if wrote <= 0 { break }
                    sent += wrote
                }
            }
        }
    }

    private nonisolated static func encodeResponse(id: Any?, ok: Bool, result: Any?, error: String?) -> Data {
        var payload: [String: Any] = ["ok": ok]
        if let id { payload["id"] = id }
        if let result { payload["result"] = result }
        if let error { payload["error"] = error }
        return (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{\"ok\":false,\"error\":\"JSON encoding failed\"}".utf8)
    }

    private func processRequest(_ data: Data) async -> Data {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String else {
            return Self.encodeResponse(id: nil, ok: false, result: nil, error: "Invalid JSON-RPC request")
        }
        let id = json["id"]
        let params = json["params"] as? [String: Any] ?? [:]

        do {
            let result = try await dispatch(method: method, params: params)
            return Self.encodeResponse(id: id, ok: true, result: result, error: nil)
        } catch {
            return Self.encodeResponse(id: id, ok: false, result: nil, error: error.localizedDescription)
        }
    }

    private func bridgeError(_ message: String) -> NSError {
        NSError(domain: "app.yanye.aibridge", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func resolveWindow(params: [String: Any]) throws -> AIBridgeWindow {
        guard let host else { throw bridgeError("应用已关闭") }
        let windows = host.bridgeWindows
        guard !windows.isEmpty else {
            throw bridgeError("当前没有打开的砚页文稿窗口")
        }
        if let filePath = params["file"] as? String {
            let target = URL(fileURLWithPath: filePath).standardizedFileURL
            if let exact = windows.first(where: {
                $0.model.active == target || $0.model.mainFile == target || $0.model.files.contains(target)
            }) {
                return exact
            }
        }
        if let title = params["window"] as? String,
           let matched = windows.first(where: { $0.model.title == title }) {
            return matched
        }
        let key = NSApp.keyWindow ?? NSApp.mainWindow
        return windows.first(where: { $0.bridgeNSWindow === key }) ?? windows[0]
    }

    private func dispatch(method: String, params: [String: Any]) async throws -> Any {
        switch method {
        case "ping":
            let info = Bundle.main.infoDictionary
            return [
                "app": "YanYe",
                "version": info?["CFBundleShortVersionString"] as? String ?? "0.7.0",
                "build": info?["CFBundleVersion"] as? String ?? "",
                "bundlePath": Bundle.main.bundlePath,
                "socketPath": socketURL.path,
                "windowCount": host?.bridgeWindows.count ?? 0
            ]

        case "list_windows":
            let windows = host?.bridgeWindows ?? []
            let key = NSApp.keyWindow ?? NSApp.mainWindow
            return [
                "windows": windows.map { controller -> [String: Any] in
                    let m = controller.model
                    return [
                        "title": m.title,
                        "isKey": controller.bridgeNSWindow === key,
                        "projectDirectory": m.projectDirectory?.path ?? "",
                        "mainFile": m.mainFile?.path ?? "",
                        "activeFile": m.active?.path ?? "",
                        "fileName": m.fileName,
                        "isDirty": m.isDirty,
                        "buildState": m.buildState.title,
                        "pageCount": m.pageCount
                    ]
                }
            ]

        case "get_context":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            let lineRadius = max(1, min(60, params["surroundingLines"] as? Int ?? 15))
            return buildContextPayload(for: m, lineRadius: lineRadius)

        case "read_buffer":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            let targetURL = (params["file"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
            guard let content = m.bufferText(for: targetURL) else {
                throw bridgeError("找不到指定文件缓冲区")
            }
            let lines = content.components(separatedBy: .newlines)
            let start = max(1, params["startLine"] as? Int ?? 1)
            let end = min(lines.count, params["endLine"] as? Int ?? lines.count)
            let sliced: String
            if start <= end, !lines.isEmpty {
                sliced = lines[(start - 1)...(end - 1)].joined(separator: "\n")
            } else {
                sliced = ""
            }
            return [
                "file": targetURL?.path ?? m.active?.path ?? m.fileName,
                "totalLines": lines.count,
                "startLine": start,
                "endLine": end,
                "isDirty": m.isDirty,
                "content": sliced
            ]

        case "edit_buffer":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            guard let replacement = params["text"] as? String else {
                throw bridgeError("缺少 text 参数")
            }
            let targetURL = (params["file"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
            let mode = params["mode"] as? String ?? "replace_lines"
            let target: Workspace.BufferEditTarget
            switch mode {
            case "replace_selection":
                target = .selection
            case "insert_at_cursor":
                target = .cursor
            case "replace_range":
                guard let offset = params["offset"] as? Int, let length = params["length"] as? Int else {
                    throw bridgeError("replace_range 模式需要 offset 和 length 参数")
                }
                target = .range(offset: offset, length: length)
            default:
                guard let startLine = params["startLine"] as? Int else {
                    throw bridgeError("replace_lines 模式需要 startLine 参数")
                }
                let endLine = params["endLine"] as? Int ?? startLine
                target = .lines(start: startLine, end: endLine)
            }
            let result = try m.applyBridgeEdit(file: targetURL, target: target, replacement: replacement)
            return [
                "file": result.file,
                "line": result.newSelectionLine,
                "column": result.newSelectionColumn,
                "isDirty": m.isDirty
            ]

        case "save_document":
            let controller = try resolveWindow(params: params)
            let saved = controller.model.save()
            return [
                "saved": saved,
                "activeFile": controller.model.active?.path ?? controller.model.fileName,
                "isDirty": controller.model.isDirty
            ]

        case "open_file":
            guard let path = params["path"] as? String else {
                throw bridgeError("缺少 path 参数")
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard let controller = host?.openDocumentForBridge(url) else {
                throw bridgeError("无法打开文件 \(url.path)")
            }
            if let line = params["line"] as? Int {
                let col = params["column"] as? Int ?? 1
                _ = controller.model.navigate(to: url, line: line, column: col)
            }
            if (params["focusWindow"] as? Bool) ?? true {
                controller.bridgeNSWindow?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            return [
                "windowTitle": controller.model.title,
                "activeFile": controller.model.active?.path ?? url.path,
                "line": controller.model.cursor.line,
                "column": controller.model.cursor.column
            ]

        case "navigate":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            let targetURL = (params["file"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
            let line = params["line"] as? Int ?? m.cursor.line
            let column = params["column"] as? Int ?? 1
            guard m.navigate(to: targetURL, line: line, column: column) else {
                throw bridgeError("无法跳转到目标文件")
            }
            if (params["focusWindow"] as? Bool) ?? false {
                controller.bridgeNSWindow?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            return [
                "activeFile": m.active?.path ?? m.fileName,
                "line": m.cursor.line,
                "column": m.cursor.column
            ]

        case "compile":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            if let recipeName = params["recipe"] as? String {
                if let matched = TeXRecipe.options.first(where: { $0.title.localizedCaseInsensitiveContains(recipeName) }) {
                    m.recipe = matched
                }
            }
            m.compile()
            let wait = (params["wait"] as? Bool) ?? true
            if wait {
                let timeout = min(180.0, max(1.0, params["timeoutSeconds"] as? Double ?? 90.0))
                let deadline = Date().addingTimeInterval(timeout)
                while m.buildState == .running && Date() < deadline {
                    try await Task.sleep(for: .milliseconds(80))
                }
            }
            var payload: [String: Any] = [
                "buildState": m.buildState == .success ? "success" : (m.buildState == .failed ? "failed" : (m.buildState == .running ? "running" : "ready")),
                "buildStateTitle": m.buildState.title,
                "recipe": m.recipe.title,
                "pageCount": m.pageCount,
                "logExcerpt": String(m.log.suffix(2500))
            ]
            if let duration = m.buildDuration { payload["buildDuration"] = duration }
            if let err = m.firstError {
                payload["firstError"] = ["file": err.file.path, "line": err.line]
            } else if let line = m.untitledErrorLine {
                payload["firstError"] = ["file": m.fileName, "line": line]
            }
            return payload

        case "sync_to_pdf":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            if let line = params["line"] as? Int {
                _ = m.navigate(to: nil, line: line, column: 1, indicating: false)
            }
            m.syncToPDF()
            return [
                "synced": m.syncDocument != nil,
                "page": m.page,
                "pageCount": m.pageCount
            ]

        case "run_audit":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            let showInApp = (params["showInApp"] as? Bool) ?? true
            let explicitTarget = (params["file"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
            let glossaryURL = (params["glossary"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
            var checks: [AcademicCheck]?
            if let names = params["checks"] as? [String], !names.isEmpty {
                checks = names.compactMap { AcademicCheck(rawValue: $0) }
            } else if let presetName = params["preset"] as? String {
                switch presetName.lowercased() {
                case "all": checks = Array(AcademicCheck.allCases)
                case "language": checks = Array(AcademicCheckPreset.language.checks)
                case "references": checks = Array(AcademicCheckPreset.references.checks)
                default: checks = Array(AcademicCheckPreset.recommended.checks)
                }
            }
            let scope: AcademicAuditScope = (params["scope"] as? String) == "active" ? .activeFile : .projectRoot
            guard let report = await m.runAcademicAudit(
                checks: checks,
                scope: scope,
                glossary: glossaryURL,
                explicitTarget: explicitTarget,
                showPanel: showInApp
            ) else {
                throw bridgeError("学术写作检查运行失败或无可用目标文件")
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(report)
            return (try? JSONSerialization.jsonObject(with: data)) ?? [:]

        case "install_skill":
            let controller = try resolveWindow(params: params)
            let m = controller.model
            let explicitDir = (params["projectDirectory"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
            guard let targetDir = explicitDir ?? m.projectDirectory else {
                throw bridgeError("当前文稿尚未保存到工作目录，请提供 projectDirectory 参数")
            }
            let targetRaw = (params["target"] as? String ?? "agents").lowercased()
            let target: SkillInstallTarget
            switch targetRaw {
            case "claude": target = .claude
            case "both": target = .both
            default: target = .agents
            }
            let installed = try AcademicSkillManager.installSkill(into: targetDir, target: target)
            m.refreshSkillInstallStatus()
            let paths: [String] = installed.map(\.path)
            return [
                "projectDirectory": targetDir.path,
                "installedPaths": paths
            ]

        default:
            throw bridgeError("未知方法：\(method)")
        }
    }

    private func buildContextPayload(for m: Workspace, lineRadius: Int) -> [String: Any] {
        let pos = m.cursor
        let nsSource = m.text as NSString
        let sel = m.selection
        let clampedLoc = max(0, min(sel.location, nsSource.length))
        let clampedLen = max(0, min(sel.length, nsSource.length - clampedLoc))
        let selectedText = clampedLen > 0 ? nsSource.substring(with: NSRange(location: clampedLoc, length: clampedLen)) : ""

        let allLines = m.text.components(separatedBy: .newlines)
        let minLine = max(1, pos.line - lineRadius)
        let maxLine = min(allLines.count, pos.line + lineRadius)
        var surrounding: [[String: Any]] = []
        if minLine <= maxLine, !allLines.isEmpty {
            for idx in minLine...maxLine {
                surrounding.append(["line": idx, "text": allLines[idx - 1]])
            }
        }

        let currentHeading: [String: Any]? = m.currentHeadingIndex.flatMap { idx in
            guard m.manuscript.headings.indices.contains(idx) else { return nil }
            let h = m.manuscript.headings[idx]
            return ["title": h.title, "level": String(describing: h.level), "offset": h.offset]
        }

        let outlineList: [[String: Any]] = m.manuscript.headings.prefix(60).map { h in
            ["title": h.title, "level": String(describing: h.level), "offset": h.offset]
        }

        var pdfStatsDict: [String: Any] = [
            "page": m.page,
            "pageCount": m.pageCount,
            "zoom": m.zoom
        ]
        if case let .counted(words, han) = m.pdfTextStatistics {
            pdfStatsDict["words"] = words
            pdfStatsDict["hanCharacters"] = han
        }

        let status = m.skillInstallStatus
        var payload: [String: Any] = [
            "windowTitle": m.title,
            "projectDirectory": m.projectDirectory?.path ?? "",
            "mainFile": m.mainFile?.path ?? "",
            "activeFile": m.active?.path ?? "",
            "relativeActiveFile": m.active.map { m.relativeName($0) } ?? m.fileName,
            "isDirty": m.isDirty,
            "cursor": ["line": pos.line, "column": pos.column, "offset": clampedLoc],
            "selection": ["location": clampedLoc, "length": clampedLen, "text": selectedText],
            "surroundingLines": surrounding,
            "outline": outlineList,
            "projectFiles": m.files.map { m.relativeName($0) },
            "buildState": m.buildState.title,
            "recipe": m.recipe.title,
            "pdfStats": pdfStatsDict,
            "academicSkill": [
                "agentsInstalled": status.agentsInstalled,
                "claudeInstalled": status.claudeInstalled,
                "yanYeSkillInstalled": status.yanYeSkillInstalled,
                "resolvedSkillPath": status.resolvedSkillPath ?? ""
            ]
        ]
        if let currentHeading { payload["currentHeading"] = currentHeading }
        if let err = m.firstError {
            payload["firstError"] = ["file": err.file.path, "line": err.line]
        }
        return payload
    }
}
