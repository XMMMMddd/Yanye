import Foundation
import CryptoKit
import Darwin

enum TeXEngine: String, CaseIterable, Identifiable {
    case pdfLaTeX, xeLaTeX, luaLaTeX

    var id: Self { self }
    var name: String {
        switch self {
        case .pdfLaTeX: "pdfLaTeX"
        case .xeLaTeX: "XeLaTeX"
        case .luaLaTeX: "LuaLaTeX"
        }
    }
    var argument: String {
        switch self {
        case .pdfLaTeX: "-pdf"
        case .xeLaTeX: "-xelatex"
        case .luaLaTeX: "-lualatex"
        }
    }

    static func directive(in source: String) -> TeXEngine? {
        guard let name = TeXDirective.value("program", in: source) ??
                TeXDirective.value("TS-program", in: source) else { return nil }
        return allCases.first { $0.rawValue.lowercased() == name.lowercased() }
    }
}

enum TeXRecipe: Equatable {
    case latexmk(TeXEngine)
    case xeLaTeX
    case xeLaTeXBiber

    static let options: [Self] = TeXEngine.allCases.map(Self.latexmk) + [.xeLaTeX, .xeLaTeXBiber]

    var title: String {
        switch self {
        case .latexmk(let engine): "latexmk (\(engine.name))"
        case .xeLaTeX: "XeLaTeX"
        case .xeLaTeXBiber: "XeLaTeX → Biber → XeLaTeX → XeLaTeX"
        }
    }

    var engine: TeXEngine {
        switch self {
        case .latexmk(let engine): engine
        case .xeLaTeX, .xeLaTeXBiber: .xeLaTeX
        }
    }
}

enum TeXDirective {
    static func value(_ name: String, in source: String) -> String? {
        let lines = source.prefix(8192).split(whereSeparator: \.isNewline).prefix(30)
        let pattern = #"(?i)^\s*%\s*!\s*TEX\s+"# + name + #"\s*=\s*(.+?)\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in lines {
            let input = String(line)
            guard let match = expression.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)),
                  let value = Range(match.range(at: 1), in: input) else { continue }
            return String(input[value]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return nil
    }
}

struct BuildProduct {
    let directory: URL
    let pdf: URL
    let source: URL
    let preview: PDFPreviewSnapshot
    fileprivate let cache: TeXBuildCache?
}

fileprivate struct TeXBuildCache {
    let directory: URL
    private let lockFile: URL

    init(source: URL, recipe: TeXRecipe, project: WorkspaceProject?) throws {
        let manager = FileManager.default
        let builds: URL
        let identity: String
        if let project, let path = project.path(for: source) {
            try project.validateMetadata()
            builds = project.buildDirectory
            identity = Self.identity(for: path, recipe: recipe)
        } else {
            let caches = try manager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            builds = caches.appendingPathComponent("app.yanye.mac/Typesetting-v1", isDirectory: true)
            identity = recipe.engine.rawValue + "\n" + source.path
        }
        let key = Self.key(for: identity)
        try manager.createDirectory(at: builds, withIntermediateDirectories: true)
        directory = builds.appendingPathComponent(key, isDirectory: true)
        lockFile = builds.appendingPathComponent(key + ".lock")
    }

    static func projectPDF(source: URL, recipe: TeXRecipe, project: WorkspaceProject) -> URL? {
        guard let path = project.path(for: source), (try? project.validateMetadata()) != nil else { return nil }
        let directory = project.buildDirectory.appendingPathComponent(key(for: identity(for: path, recipe: recipe)), isDirectory: true)
        return directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent).appendingPathExtension("pdf")
    }

    private static func identity(for path: String, recipe: TeXRecipe) -> String { recipe.title + "\n" + path }

    private static func key(for identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func withLock<T>(wait: Bool = true, _ work: () throws -> T) throws -> T {
        let descriptor = Darwin.open(lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(descriptor) }
        let operation = wait ? LOCK_EX : LOCK_EX | LOCK_NB
        while flock(descriptor, operation) != 0 {
            let code = errno
            if code != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        return try work()
    }

    func invalidateDatabase(for source: URL) {
        let database = directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".fdb_latexmk")
        try? FileManager.default.removeItem(at: database)
    }
}

struct SyncTeXDocument: Equatable, Sendable {
    let pdf: URL
    let source: URL
    var sourceCutoff: Date? = nil
    var isTemporarySource = false

    var sidecars: [URL] {
        let stem = pdf.deletingPathExtension()
        return ["synctex.gz", "synctex"].map { stem.appendingPathExtension($0) }
    }

    var hasSyncData: Bool {
        sidecars.contains { (PDFDiskRevision.FileStamp($0)?.size ?? 0) > 0 }
    }

    func sourceText(at file: URL) -> String? {
        guard let stamp = PDFDiskRevision.FileStamp(file),
              sourceCutoff.map({ stamp.modified <= $0 }) ?? true,
              let text = try? String(contentsOf: file, encoding: .utf8),
              PDFDiskRevision.FileStamp(file) == stamp else { return nil }
        return text
    }
}

struct BuildResult {
    let product: BuildProduct?
    let log: String
    var diagnostic: TeXBuildDiagnostic? = nil
}

struct TeXBuildDiagnostic: Equatable {
    let file: URL?
    let line: Int
    let message: String
    let sourceFingerprint: Data

    private static let location = try! NSRegularExpression(pattern: #"^(.+\.(?:tex|sty|cls|ltx|bib|bbl)):(\d+):\s*(.+)$"#, options: .caseInsensitive)

    static func first(in log: String, root: URL, temporarySource: String?) -> Self? {
        for row in log.components(separatedBy: .newlines) {
            let row = row.trimmingCharacters(in: .whitespaces)
            let input = row as NSString
            guard let match = location.firstMatch(in: row, range: NSRange(location: 0, length: input.length)),
                  let line = Int(input.substring(with: match.range(at: 2))), line > 0 else { continue }
            let url = URL(fileURLWithPath: input.substring(with: match.range(at: 1)), relativeTo: root.deletingLastPathComponent())
                .standardizedFileURL.resolvingSymlinksInPath()
            let temporary = temporarySource != nil && url == root.resolvingSymlinksInPath()
            guard let source = temporary ? temporarySource : try? String(contentsOf: url, encoding: .utf8) else { continue }
            let message = input.substring(with: match.range(at: 3))
            return Self(file: temporary ? nil : url, line: line, message: message, sourceFingerprint: EditorSession.fingerprint(source))
        }
        return nil
    }
}

enum Typesetter {
    private static let fileManager = FileManager.default
    // Match the LaTeX profile's priority so latexmk and manual recipes find the same Biber.
    private static let searchDirectories = ["/opt/homebrew/bin", "/Library/TeX/texbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func executable(_ name: String) -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return (searchDirectories + path)
            .map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name) }
            .first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    static func compile(source: String, file: URL?, recipe: TeXRecipe, project: WorkspaceProject? = nil) -> BuildResult {
        let directory = fileManager.temporaryDirectory.appendingPathComponent("YanYe-\(UUID().uuidString)", isDirectory: true)
        var keepOutput = false
        defer {
            if !keepOutput { try? fileManager.removeItem(at: directory) }
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            let root: URL
            if let file, let directive = TeXDirective.value("root", in: source) {
                root = URL(fileURLWithPath: directive, relativeTo: file.deletingLastPathComponent())
                    .standardizedFileURL
            } else if let file {
                root = file.standardizedFileURL
            } else {
                root = directory.appendingPathComponent("manuscript.tex")
                try source.write(to: root, atomically: true, encoding: .utf8)
            }
            var result: BuildResult
            let cache: TeXBuildCache?
            if file != nil, let project, project.path(for: root) != nil {
                cache = try TeXBuildCache(source: root, recipe: recipe, project: project)
            } else if file != nil, case .latexmk = recipe {
                cache = try? TeXBuildCache(source: root, recipe: recipe, project: nil)
            } else {
                cache = nil
            }
            if let cache {
                result = try cache.withLock {
                    try fileManager.createDirectory(at: cache.directory, withIntermediateDirectories: true)
                    let built = build(root: root, recipe: recipe, in: cache.directory, publishingTo: directory, cache: cache)
                    // A failed run must be retryable even if an external tool was fixed without editing the source.
                    if built.product == nil { cache.invalidateDatabase(for: root) }
                    return built
                }
            } else {
                result = build(root: root, recipe: recipe, in: directory, publishingTo: directory, cache: nil)
            }
            keepOutput = result.product != nil
            if !keepOutput {
                result.diagnostic = TeXBuildDiagnostic.first(in: result.log, root: root, temporarySource: file == nil ? source : nil)
            }
            return result
        } catch {
            return BuildResult(product: nil, log: error.localizedDescription)
        }
    }

    static func projectPDFs(source: URL, project: WorkspaceProject) -> [URL] {
        TeXRecipe.options.compactMap { TeXBuildCache.projectPDF(source: source, recipe: $0, project: project) }
    }

    private static func build(root: URL, recipe: TeXRecipe, in directory: URL, publishingTo output: URL,
                              cache: TeXBuildCache?) -> BuildResult {
        var transcript = ""
        do {
            let name = root.deletingPathExtension().lastPathComponent
            let stem = directory.appendingPathComponent(name)
            let builtPDF = stem.appendingPathExtension("pdf")
            let builtSync = SyncTeXDocument(pdf: builtPDF, source: root)
            let common = ["-synctex=1", "-interaction=nonstopmode", "-file-line-error", "-halt-on-error"]
            let input = "./\(root.lastPathComponent)"
            let xelatex = ("xelatex", common + ["-no-shell-escape", "-output-directory=\(directory.path)", input])
            let steps: [(String, [String])]
            switch recipe {
            case .latexmk(let engine):
                let forceSync = fileManager.isReadableFile(atPath: builtPDF.path) && !builtSync.hasSyncData
                steps = [("latexmk", ["-norc", engine.argument] + common
                          + (forceSync ? ["-g"] : [])
                          + ["-latexoption=-no-shell-escape", "-outdir=\(directory.path)", input])]
            case .xeLaTeX:
                steps = [xelatex]
            case .xeLaTeXBiber:
                let biber = ("biber", ["--output-directory", directory.path, stem.appendingPathExtension("bcf").path])
                steps = [xelatex, biber, xelatex, xelatex]
            }
            for (index, step) in steps.enumerated() {
                let (name, arguments) = step
                guard let tool = executable(name) else {
                    return BuildResult(product: nil, log: "找不到 \(name)。请检查 MacTeX 或 BasicTeX 的安装与工具路径。\n\n" + transcript)
                }
                transcript += "[\(index + 1)/\(steps.count)] \(tool.path)\n"
                let result = try run(tool, in: root.deletingLastPathComponent(), arguments: arguments, logDirectory: directory)
                transcript += result.output + "\n"
                guard result.status == 0 else {
                    return BuildResult(product: nil, log: "\(name) 排版失败（退出码 \(result.status)）\n\n" + transcript)
                }
            }
            guard fileManager.isReadableFile(atPath: builtPDF.path) else {
                return BuildResult(product: nil, log: "排版未生成 PDF。\n\n" + transcript)
            }
            let pdf = output.appendingPathComponent(builtPDF.lastPathComponent)
            let sidecars = builtSync.sidecars.compactMap { file in
                PDFDiskRevision.FileStamp(file).flatMap { $0.size > 0 ? (file, $0.modified) : nil }
            }
            let map = sidecars.max { $0.1 < $1.1 }
            if cache != nil {
                // Keep a stable PDF and SyncTeX snapshot while the next incremental build updates its files.
                try fileManager.copyItem(at: builtPDF, to: pdf)
                if let (file, _) = map {
                    try fileManager.copyItem(at: file, to: output.appendingPathComponent(file.lastPathComponent))
                }
            }
            guard let data = try? Data(contentsOf: pdf), !data.isEmpty else {
                return BuildResult(product: nil, log: "排版未生成 PDF。\n\n" + transcript)
            }
            let sync = map.map {
                SyncTeXDocument(pdf: pdf, source: root, sourceCutoff: $0.1,
                                isTemporarySource: root.deletingLastPathComponent() == output)
            }
            let preview = PDFPreviewSnapshot(data: data, syncDocument: sync, ownedDirectory: output)
            return BuildResult(product: BuildProduct(directory: output, pdf: pdf, source: root, preview: preview, cache: cache),
                               log: transcript)
        } catch {
            return BuildResult(product: nil, log: error.localizedDescription + "\n\n" + transcript)
        }
    }

    static func clearArtifacts(for product: BuildProduct) throws {
        if let cache = product.cache {
            try clearCache(cache)
            return
        }
        let outputs = try fileManager.contentsOfDirectory(at: product.directory, includingPropertiesForKeys: nil)
        let keep = Set(([product.pdf, product.source] + (product.preview.syncDocument?.sidecars ?? [])).map {
            $0.resolvingSymlinksInPath().path
        })
        for file in outputs where !keep.contains(file.resolvingSymlinksInPath().path) {
            try fileManager.removeItem(at: file)
        }
    }

    static func clearProjectArtifacts(source: URL, project: WorkspaceProject) throws {
        guard project.path(for: source) != nil else { return }
        for recipe in TeXRecipe.options {
            let cache = try TeXBuildCache(source: source, recipe: recipe, project: project)
            guard fileManager.fileExists(atPath: cache.directory.path) else { continue }
            try cache.withLock(wait: false) {
                let pdf = cache.directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
                    .appendingPathExtension("pdf")
                let sync = SyncTeXDocument(pdf: pdf, source: source)
                let keep = Set(([pdf] + sync.sidecars).map(\.lastPathComponent))
                for file in try fileManager.contentsOfDirectory(at: cache.directory, includingPropertiesForKeys: nil)
                    where !keep.contains(file.lastPathComponent) {
                    try fileManager.removeItem(at: file)
                }
            }
        }
    }

    private static func clearCache(_ cache: TeXBuildCache) throws {
        guard fileManager.fileExists(atPath: cache.directory.path) else { return }
        try cache.withLock(wait: false) {
            if fileManager.fileExists(atPath: cache.directory.path) {
                try fileManager.removeItem(at: cache.directory)
            }
        }
    }

    static func rootEngine(for source: String, file: URL?) -> TeXEngine? {
        if let engine = TeXEngine.directive(in: source) { return engine }
        guard let file, let path = TeXDirective.value("root", in: source),
              let root = try? String(contentsOf: URL(fileURLWithPath: path, relativeTo: file.deletingLastPathComponent()), encoding: .utf8)
        else { return nil }
        return TeXEngine.directive(in: root)
    }

    static func format(_ source: String) -> Result<String, FormatError> {
        guard let formatter = executable("latexindent") else {
            return .failure(FormatError(message: "找不到 latexindent。请确认 MacTeX 安装了 latexindent。"))
        }
        let directory = fileManager.temporaryDirectory.appendingPathComponent("YanYe-Format-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: directory) }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            let input = directory.appendingPathComponent("source.tex")
            let output = directory.appendingPathComponent("formatted.tex")
            try source.write(to: input, atomically: true, encoding: .utf8)
            let result = try run(formatter, in: directory, arguments: ["-d", "-s", "-o=\(output.path)", input.path], logDirectory: directory)
            if result.status == 0,
               let formatted = try? String(contentsOf: output, encoding: .utf8), !formatted.isEmpty || source.isEmpty {
                return .success(formatted)
            }
            return .failure(FormatError(message: result.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch {
            return .failure(FormatError(message: error.localizedDescription))
        }
    }

    struct FormatError: Error {
        let message: String
    }

    struct PDFLocation {
        let page: Int
        let x: Double
        let y: Double
    }

    struct ForwardMatch {
        let location: PDFLocation
        let bounds: CGRect?
    }

    struct SourceLocation {
        let file: URL
        let line: Int
        let column: Int?
    }

    static func forward(_ document: SyncTeXDocument, file: URL, line: Int) -> PDFLocation? {
        forwardMatches(document, file: file, line: line, column: 0).first?.location
    }

    static func forwardMatches(_ document: SyncTeXDocument, file: URL, line: Int, column: Int) -> [ForwardMatch] {
        sync(document, arguments: ["view", "-i", "\(line):\(column):\(file.path)", "-o", document.pdf.path],
             recordKey: "Output").compactMap { fields in
            guard let page = fields["Page"].flatMap(Int.init), page > 0,
                  let x = fields["x"].flatMap(Double.init), x.isFinite,
                  let y = fields["y"].flatMap(Double.init), y.isFinite else { return nil }
            let bounds: CGRect?
            if let left = fields["h"].flatMap(Double.init), let bottom = fields["v"].flatMap(Double.init),
               let width = fields["W"].flatMap(Double.init), let height = fields["H"].flatMap(Double.init),
               left.isFinite, bottom.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 {
                bounds = CGRect(x: left, y: bottom - height, width: width, height: height)
            } else {
                bounds = nil
            }
            return ForwardMatch(location: PDFLocation(page: page, x: x, y: y), bounds: bounds)
        }
    }

    static func reverse(_ document: SyncTeXDocument, location: PDFLocation) -> SourceLocation? {
        guard let fields = sync(document, arguments: ["edit", "-o", "\(location.page):\(location.x):\(location.y):\(document.pdf.path)"],
                                recordKey: "Input").first,
              let path = fields["Input"], let line = fields["Line"].flatMap(Int.init), line > 0 else { return nil }
        let column = fields["Column"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        return SourceLocation(file: URL(fileURLWithPath: path, relativeTo: document.source.deletingLastPathComponent()).standardizedFileURL,
                              line: line, column: column)
    }

    private static func sync(_ document: SyncTeXDocument, arguments: [String], recordKey: String) -> [[String: String]] {
        guard let tool = executable("synctex"),
              let result = try? run(tool, in: document.source.deletingLastPathComponent(), arguments: arguments,
                                    logDirectory: fileManager.temporaryDirectory),
              result.status == 0, let start = result.output.range(of: "SyncTeX result begin") else { return [] }
        var records: [[String: String]] = []
        var fields: [String: String] = [:]
        for line in result.output[start.upperBound...].split(whereSeparator: \.isNewline) {
            if line == "SyncTeX result end" { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            if key == recordKey, fields[key] != nil {
                records.append(fields)
                fields.removeAll(keepingCapacity: true)
            }
            if fields[key] == nil { fields[key] = String(line[line.index(after: colon)...]) }
        }
        if !fields.isEmpty { records.append(fields) }
        return records
    }

    private static func run(_ tool: URL, in directory: URL, arguments: [String], logDirectory: URL) throws -> (status: Int32, output: String) {
        let log = logDirectory.appendingPathComponent(".transcript-\(UUID().uuidString)")
        try Data().write(to: log)
        defer { try? fileManager.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = tool
        process.currentDirectoryURL = directory
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (searchDirectories + [environment["PATH"] ?? ""]).joined(separator: ":")
        if tool.lastPathComponent == "synctex" {
            environment.removeValue(forKey: "SYNCTEX_EDITOR")
            environment.removeValue(forKey: "SYNCTEX_VIEWER")
        }
        process.environment = environment
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let reader = try FileHandle(forReadingFrom: log)
        defer { try? reader.close() }
        // Keep the start and end available even for an unusually verbose TeX run.
        let size = try reader.seekToEnd()
        try reader.seek(toOffset: 0)
        let limit = 128 * 1024
        var data = try reader.read(upToCount: limit) ?? Data()
        if size > UInt64(limit) {
            let tail = min(UInt64(limit / 2), size - UInt64(limit))
            try reader.seek(toOffset: size - tail)
            data.append(Data("\n…\n".utf8))
            data.append(try reader.read(upToCount: Int(tail)) ?? Data())
        }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
