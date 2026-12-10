import Darwin
import Foundation

enum ScholarWrite {
    static let repository = "https://gitee.com/jiahaomai152XMMMM/scholarwrite.git"
    static let projectSkillPath = "skill"
    private static let revisionFile = "REVISION"

    static var storageDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/YanYe/ScholarWrite", isDirectory: true)
    }

    static func resolve(in project: URL?, bundled: URL?, storage: URL = storageDirectory) -> URL? {
        if let project, let directory = projectCopy(in: project) { return directory }
        return downloadedDirectory(in: storage) ?? bundled.flatMap { containsSkill(at: $0) ? $0 : nil }
    }

    static func projectCopy(in project: URL) -> URL? {
        let directory = project.appendingPathComponent(projectSkillPath, isDirectory: true)
        guard let text = try? String(contentsOf: directory.appendingPathComponent("SKILL.md"), encoding: .utf8) else {
            return nil
        }
        let revision = try? String(contentsOf: directory.appendingPathComponent(revisionFile), encoding: .utf8)
        return revision.map(isCommitID) == true || text.split(whereSeparator: \.isNewline).prefix(10).contains("name: academic-writing")
            ? directory : nil
    }

    static func downloadedDirectory(in storage: URL = storageDirectory) -> URL? {
        guard let revision = try? String(contentsOf: storage.appendingPathComponent("current"), encoding: .utf8),
              isCommitID(revision) else { return nil }
        let directory = storage.appendingPathComponent(revision, isDirectory: true)
        return containsSkill(at: directory) ? directory : nil
    }

    static func install(from source: URL, in project: URL, bundled: URL? = nil) throws -> URL {
        if let directory = projectCopy(in: project) { return directory }
        let fm = FileManager.default
        let destination = project.appendingPathComponent(projectSkillPath, isDirectory: true)
        try checkDestination(destination, in: project)
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: project, create: true)
        defer { try? fm.removeItem(at: staging) }
        let payload = staging.appendingPathComponent(projectSkillPath, isDirectory: true)
        try copyPayload(from: source, to: payload, bundled: bundled)
        try checkDestination(destination, in: project)
        try place(payload, at: destination)
        return destination
    }

    static func update(in project: URL, from remote: String = repository, storage: URL = storageDirectory) throws
        -> (revision: String, directory: URL, backup: URL?) {
        let fm = FileManager.default
        guard (try project.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: project])
        }
        let destination = project.appendingPathComponent(projectSkillPath, isDirectory: true)
        let lock = open(project.path, O_RDONLY)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        try checkDestination(destination, in: project)

        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: project, create: true)
        defer { try? fm.removeItem(at: staging) }
        let checkout = staging.appendingPathComponent("checkout", isDirectory: true)
        _ = try git(["clone", "--quiet", "--depth", "1", "--", remote, checkout.path])
        let revision = try git(["-C", checkout.path, "rev-parse", "HEAD"])
        guard isCommitID(revision) else { throw CocoaError(.fileReadCorruptFile) }

        if containsSkill(at: destination),
           (try? String(contentsOf: destination.appendingPathComponent(revisionFile), encoding: .utf8)) == revision {
            return (revision, destination, nil)
        }

        let replacement = staging.appendingPathComponent(projectSkillPath, isDirectory: true)
        try copyPayload(from: checkout, to: replacement)
        var savedBackup: URL?
        try revision.write(to: replacement.appendingPathComponent(revisionFile), atomically: true, encoding: .utf8)

        try checkDestination(destination, in: project)
        if projectCopy(in: project) != nil {
            let backups = storage.appendingPathComponent("Backups", isDirectory: true)
            try fm.createDirectory(at: backups, withIntermediateDirectories: true)
            let backup = backups.appendingPathComponent("\(project.lastPathComponent)-\(UUID())", isDirectory: true)
            try fm.copyItem(at: destination, to: backup)
            savedBackup = backup
        }
        try place(replacement, at: destination)
        return (revision, destination, savedBackup)
    }

    static func enclosingProject(for file: URL) -> URL? {
        let isDirectory = file.hasDirectoryPath || (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        var folder = file.resolvingSymlinksInPath()
        if !isDirectory { folder.deleteLastPathComponent() }
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".yanye/workspace.json").path) {
                return folder
            }
            let parent = folder.deletingLastPathComponent()
            guard parent != folder else { break }
            folder = parent
        }
        return nil
    }

    static func projectStorage(in project: URL) throws -> URL {
        let directory = project.resolvingSymlinksInPath().appendingPathComponent(".yanye", isDirectory: true)
        let backups = directory.appendingPathComponent("Backups", isDirectory: true)
        guard directory.resolvingSymlinksInPath().path == directory.path,
              backups.resolvingSymlinksInPath().path == backups.path else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "无法写入项目的 Skill 备份目录。"])
        }
        return directory
    }

    private static func checkDestination(_ directory: URL, in project: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.appendingPathComponent(".git").path) ||
           (try? fm.destinationOfSymbolicLink(atPath: directory.path)) != nil {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "项目的 skill 已是独立 Git 副本或链接，请在该副本中更新。"
            ])
        }
        if fm.fileExists(atPath: directory.path), projectCopy(in: project) == nil,
           (try? fm.contentsOfDirectory(atPath: directory.path).isEmpty) != true {
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "项目已有其他用途的 skill，请保留该目录并为 ScholarWrite 腾出位置。"
            ])
        }
    }

    private static func copyPayload(from source: URL, to directory: URL, bundled: URL? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        for name in ["LICENSE", "SKILL.md", "references"] {
            try fm.copyItem(at: source.appendingPathComponent(name), to: directory.appendingPathComponent(name))
        }
        let definition = AcademicReviewProfile.hasIntegration(in: source) ? source : bundled
        if let definition, AcademicReviewProfile.hasIntegration(in: definition) {
            let path = AcademicReviewProfile.integrationPath
            let integration = directory.appendingPathComponent(path, isDirectory: true)
            try fm.createDirectory(at: integration.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: definition.appendingPathComponent(path), to: integration)
            _ = try AcademicReviewProfile.load(skill: directory, bundled: nil)
        }
    }

    private static func place(_ payload: URL, at destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            // Both directories are on the project volume. Swap only after the new copy is complete.
            guard renameatx_np(AT_FDCWD, payload.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try fm.moveItem(at: payload, to: destination)
        }
    }

    private static func containsSkill(at directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("SKILL.md").path)
    }

    private static func isCommitID(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func git(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { _, value in value }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "ScholarWrite", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: message.isEmpty ? "无法从 Gitee 获取 ScholarWrite" : message
            ])
        }
        return message
    }
}
