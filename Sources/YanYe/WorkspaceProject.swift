import Foundation

struct WorkspaceProject: Sendable {
    struct Bookmark: Codable {
        let number: Int
        let path: String
        let anchor: EditorSession.LineAnchor
    }

    struct State: Codable {
        let version: Int
        var entry: String
        var activeFile: String?
        var views: [String: EditorSession.ViewState] = [:]
        var bookmarks: [Bookmark] = []
        var expandedFolders: [String] = []
    }

    let directory: URL
    var metadata: URL { directory.appendingPathComponent(".yanye", isDirectory: true) }
    var buildDirectory: URL { metadata.appendingPathComponent("build", isDirectory: true) }
    private var stateFile: URL { metadata.appendingPathComponent("workspace.json") }

    init(_ directory: URL) {
        self.directory = URL(fileURLWithPath: directory.resolvingSymlinksInPath().path, isDirectory: true).standardizedFileURL
    }

    static func containing(_ file: URL) -> Self? {
        ScholarWrite.enclosingProject(for: file).map(Self.init)
    }

    func path(for url: URL) -> String? {
        let prefix = directory.path == "/" ? "/" : directory.path + "/"
        let path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(prefix), path.count > prefix.count else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        return relative == ".yanye" || relative.hasPrefix(".yanye/") ? nil : relative
    }

    func url(for path: String) -> URL? {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let url = directory.appendingPathComponent(path).standardizedFileURL
        return self.path(for: url) == path ? url : nil
    }

    func load() throws -> State? {
        guard FileManager.default.fileExists(atPath: stateFile.path) else { return nil }
        try validateMetadata()
        let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile))
        guard state.version == 1 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "此砚页项目由较新的版本创建。"])
        }
        return state
    }

    func save(_ state: State) throws {
        try validateMetadata()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        if (try? Data(contentsOf: stateFile)) != data { try data.write(to: stateFile, options: .atomic) }
    }

    func validateMetadata() throws {
        guard metadata.resolvingSymlinksInPath().path == metadata.path,
              buildDirectory.resolvingSymlinksInPath().path == buildDirectory.path else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "项目状态目录 .yanye 指向项目外部。"])
        }
    }

    func entryCandidates(saved: State?) -> [URL] {
        if let path = saved?.entry, let entry = url(for: path), FileManager.default.isReadableFile(atPath: entry.path) {
            return [entry]
        }
        let texFiles = ProjectFileTree(in: directory, including: []).files.filter {
            $0.pathExtension.lowercased() == "tex" && path(for: $0) != nil
        }
        let roots = texFiles.filter {
            guard let source = try? String(contentsOf: $0, encoding: .utf8) else { return false }
            return TeXStructure.hasDocumentClass(in: source)
        }
        let main = directory.appendingPathComponent("main.tex")
        if roots.contains(main) { return [main] }
        return roots.isEmpty ? texFiles : roots
    }
}
