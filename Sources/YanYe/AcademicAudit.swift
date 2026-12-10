import Darwin
import Foundation

enum AcademicAuditScope: String, CaseIterable, Identifiable {
    case projectRoot = "主文稿项目"
    case activeFile = "当前文件"

    var id: Self { self }
}

struct SkillInstallStatus: Equatable, Codable {
    let isInstalledInProject: Bool
    let resolvedSkillPath: String?
}

struct AcademicFinding: Identifiable, Codable, Equatable {
    let id: String
    let check: String
    let kind: String
    let severity: String
    let filePath: String?
    let line: Int?
    let endLine: Int?
    let token: String?
    let excerpt: String
    let message: String
    let suggestion: String?

    var fileName: String {
        guard let filePath else { return "" }
        return URL(fileURLWithPath: filePath).lastPathComponent
    }
}

struct AcademicAuditReport: Decodable {
    let targetPath: String
    let reviewedFiles: [String]
    let coverageNotes: String?
    let findings: [AcademicFinding]

    static func fileURL(for mainFile: URL) -> URL {
        mainFile.deletingLastPathComponent()
            .appendingPathComponent("\(mainFile.lastPathComponent).review.json")
    }

    static func migrateLegacyFile(for mainFile: URL) {
        let fm = FileManager.default
        let destination = fileURL(for: mainFile)
        guard !fm.fileExists(atPath: destination.path) else { return }
        let legacy = mainFile.deletingLastPathComponent()
            .appendingPathComponent(".yanye", isDirectory: true)
            .appendingPathComponent(destination.lastPathComponent)
        if fm.fileExists(atPath: legacy.path), (try? fm.moveItem(at: legacy, to: destination)) != nil {
            _ = rmdir(legacy.deletingLastPathComponent().path)
        }
    }

    static func decode(_ data: Data) throws -> Self {
        let report = try JSONDecoder().decode(Self.self, from: data)
        guard Set(report.findings.map(\.id)).count == report.findings.count,
              report.findings.allSatisfy({ ($0.line ?? 1) > 0 && ($0.endLine ?? 1) > 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return report
    }
}

enum AcademicSkillManager {
    static func bundledAcademicSkillURL(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "AcademicWritingSkill", withExtension: nil)
    }

    static func resolveSkillDirectory(in projectDirectory: URL?, bundle: Bundle = .main) -> URL? {
        ScholarWrite.resolve(in: projectDirectory, bundled: bundledAcademicSkillURL(bundle: bundle))
    }

    static func installStatus(in projectDirectory: URL?, bundle: Bundle = .main) -> SkillInstallStatus {
        SkillInstallStatus(
            isInstalledInProject: projectDirectory.flatMap { ScholarWrite.projectCopy(in: $0) } != nil,
            resolvedSkillPath: resolveSkillDirectory(in: projectDirectory, bundle: bundle)?.path
        )
    }

    @discardableResult
    static func installSkill(into projectDirectory: URL, bundle: Bundle = .main) throws -> URL {
        guard let source = resolveSkillDirectory(in: projectDirectory, bundle: bundle) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "未找到 academic-writing Skill。"])
        }
        return try ScholarWrite.install(from: source, in: projectDirectory, bundled: bundledAcademicSkillURL(bundle: bundle))
    }

    static func cliExecutableURL(bundle: Bundle = .main) -> URL? {
        let candidate = bundle.bundleURL.appendingPathComponent("Contents/Helpers/yanye")
        if FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        if let exec = bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("yanye"),
           FileManager.default.isExecutableFile(atPath: exec.path) {
            return exec
        }
        return nil
    }

    static func installedCLILinkURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/yanye")
    }

    static func isCLILinkInstalled(bundle: Bundle = .main) -> Bool {
        let link = installedCLILinkURL()
        guard let target = cliExecutableURL(bundle: bundle) else { return false }
        let resolved = (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        return resolved == target.path
    }

    @discardableResult
    static func installCLISymlink(bundle: Bundle = .main) throws -> URL {
        guard let target = cliExecutableURL(bundle: bundle) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "未在应用包中找到 yanye 命令行工具。"])
        }
        let fm = FileManager.default
        let link = installedCLILinkURL()
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: link.path) || (try? fm.attributesOfItem(atPath: link.path)) != nil {
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        return link
    }

    static func mcpConfigJSON(bundle: Bundle = .main) -> String {
        let command = isCLILinkInstalled(bundle: bundle)
            ? installedCLILinkURL().path
            : (cliExecutableURL(bundle: bundle)?.path ?? installedCLILinkURL().path)
        return """
        {
          "mcpServers": {
            "yanye": {
              "command": "\(command)",
              "args": ["mcp"]
            }
          }
        }
        """
    }

    static func discoveredGlossaries(in projectDirectory: URL?) -> [URL] {
        guard let projectDirectory else { return [] }
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: projectDirectory, includingPropertiesForKeys: [.isRegularFileKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        var glossaries = entries.filter { url in
            guard url.pathExtension.lowercased() == "json" else { return false }
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            guard !name.hasSuffix(".review"), (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                return false
            }
            return name.contains("glossary") || name.contains("term") || name.contains("术语")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let bank = projectDirectory.appendingPathComponent("biostatistics-terminology-bank/terms.json")
        if fm.isReadableFile(atPath: bank.path) { glossaries.append(bank) }
        return glossaries
    }
}
