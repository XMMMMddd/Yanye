import Foundation

struct AcademicReviewProfile {
    struct Category: Decodable, Identifiable {
        let id: String
        let title: String
    }

    struct Check: Decodable, Identifiable {
        let id: String
        let category: String
        let title: String
        let summary: String
        let instruction: String?
        let references: [String]
        let usesGlossary: Bool?
    }

    struct Preset: Decodable, Identifiable {
        let id: String
        let title: String
        let checks: Set<String>
    }

    private struct Catalog: Decodable {
        let version: Int
        let defaultPreset: String
        let categories: [Category]
        let checks: [Check]
        let presets: [Preset]
    }

    static let integrationPath = "integrations/yanye"
    private static let filenames = ["review.json", "review.md", "fix.md", "batch-fix.md"]

    let skillDirectory: URL
    private let definitionSkill: URL
    private let catalog: Catalog
    private let reviewTemplate: ReviewTemplate
    private let fixTemplate: ReviewTemplate
    private let batchFixTemplate: ReviewTemplate

    var categories: [Category] { catalog.categories }
    var checks: [Check] { catalog.checks }
    var presets: [Preset] { catalog.presets }
    var defaultChecks: Set<String> { presets.first { $0.id == catalog.defaultPreset }?.checks ?? [] }

    static func definitionDirectory(in skill: URL?, bundled: URL?) -> URL? {
        if let skill, hasIntegration(in: skill) {
            return skill.appendingPathComponent(integrationPath, isDirectory: true)
        }
        return bundled?.appendingPathComponent(integrationPath, isDirectory: true)
    }

    static func watchedFiles(in skill: URL?, bundled: URL?) -> [URL] {
        guard let directory = definitionDirectory(in: skill, bundled: bundled) else { return [] }
        return filenames.map { directory.appendingPathComponent($0) }
    }

    static func hasIntegration(in skill: URL) -> Bool {
        let path = skill.appendingPathComponent(integrationPath).path
        return FileManager.default.fileExists(atPath: path) ||
            (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    static func load(skill: URL?, bundled: URL?) throws -> Self {
        guard let skill, let directory = definitionDirectory(in: skill, bundled: bundled) else {
            throw configurationError("未找到可用的 ScholarWrite 审阅配置。")
        }
        do {
            return try Self(skill: skill, directory: directory)
        } catch {
            throw configurationError("无法读取 ScholarWrite 审阅配置（\(directory.path)）。\(error.localizedDescription)")
        }
    }

    private init(skill: URL, directory: URL) throws {
        let definitionSkill = directory.deletingLastPathComponent().deletingLastPathComponent()
        func data(_ name: String) throws -> Data {
            let file = directory.appendingPathComponent(name)
            guard file.resolvingSymlinksInPath().path.hasPrefix(definitionSkill.resolvingSymlinksInPath().path + "/"),
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Self.configurationError("\(name) 必须是 Skill 目录内的普通文件。")
            }
            return try Data(contentsOf: file)
        }

        let catalog = try JSONDecoder().decode(Catalog.self, from: data("review.json"))
        let categories = Set(catalog.categories.map(\.id))
        let checks = Set(catalog.checks.map(\.id))
        let presets = Set(catalog.presets.map(\.id))
        guard catalog.version == 1 else {
            throw Self.configurationError("此版本的砚页无法读取配置版本 \(catalog.version)。")
        }
        guard categories.count == catalog.categories.count,
              checks.count == catalog.checks.count,
              presets.count == catalog.presets.count,
              !checks.isEmpty, presets.contains(catalog.defaultPreset),
              (categories.union(checks).union(presets)).allSatisfy({ !$0.isEmpty }),
              catalog.checks.allSatisfy({ check in
                  categories.contains(check.category) && check.references.allSatisfy {
                      $0.hasPrefix("references/") &&
                          $0.components(separatedBy: "/").allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
                  }
              }),
              catalog.presets.allSatisfy({ !$0.checks.isEmpty && $0.checks.isSubset(of: checks) }) else {
            throw Self.configurationError("请核对 review.json 中的 ID、预设成员及参考文档路径。")
        }

        self.skillDirectory = skill
        self.definitionSkill = definitionSkill
        self.catalog = catalog
        reviewTemplate = try ReviewTemplate(data("review.md"), name: "review.md")
        fixTemplate = try ReviewTemplate(data("fix.md"), name: "fix.md")
        batchFixTemplate = try ReviewTemplate(data("batch-fix.md"), name: "batch-fix.md")
    }

    func checkTitle(_ id: String) -> String {
        checks.first { $0.id == id }?.title ?? id
    }

    func selection(_ ids: [String]?, preset: String?) throws -> Set<String> {
        if let ids {
            let unknown = Set(ids).subtracting(checks.map(\.id))
            guard unknown.isEmpty, !ids.isEmpty else {
                throw Self.configurationError("无效的检查项。可用 ID 为 \(checks.map(\.id).joined(separator: "、"))。")
            }
            return Set(ids)
        }
        guard let preset else { return defaultChecks }
        guard let match = presets.first(where: { $0.id == preset || $0.id == preset.lowercased() }) else {
            throw Self.configurationError("未知预设「\(preset)」。可用 ID 为 \(presets.map(\.id).joined(separator: "、"))。")
        }
        return match.checks
    }

    func reviewPrompt(for ids: Set<String>, target: String, project: String?,
                      report: String, glossary: String?, scope: AcademicAuditScope) -> String {
        var fields = context(for: ids, target: target, project: project, report: report, glossary: glossary)
        fields[scope == .projectRoot ? "projectScope" : "activeScope"] = .text("true")
        return reviewTemplate.render(fields)
    }

    func fixPrompt(for finding: AcademicFinding, target: String, project: String?,
                   report: String?, glossary: String?, surrounding: String?) -> String {
        let fields = context(for: [finding.check], target: target, project: project, report: report, glossary: glossary)
        var issue = findingFields(finding, target: target)
        issue["context"] = .text(surrounding ?? "")
        return fixTemplate.render(fields.merging(issue) { _, field in field })
    }

    func batchFixPrompt(for findings: [AcademicFinding], target: String, project: String?,
                        report: String?, glossary: String?, isFiltered: Bool) -> String {
        var fields = context(for: Set(findings.map(\.check)), target: target, project: project,
                             report: report, glossary: glossary)
        fields["count"] = .text(String(findings.count))
        fields[isFiltered ? "filtered" : "allFindings"] = .text("true")
        fields["findings"] = .rows(findings.enumerated().map { index, finding in
            var issue = findingFields(finding, target: target)
            issue["index"] = .text(String(index + 1))
            return issue
        })
        return batchFixTemplate.render(fields)
    }

    private func context(for ids: Set<String>, target: String, project: String?,
                         report: String?, glossary: String?) -> ReviewTemplate.Fields {
        let selected = checks.filter { ids.contains($0.id) }
        let references = Set(selected.flatMap(\.references)).sorted().map { reference in
            let projectFile = skillDirectory.appendingPathComponent(reference)
            let file = FileManager.default.isReadableFile(atPath: projectFile.path)
                ? projectFile : definitionSkill.appendingPathComponent(reference)
            return ["path": ReviewTemplate.Field.text(file.path)]
        }
        return [
            "target": .text(target), "project": .text(project ?? ""), "report": .text(report ?? ""),
            "skill": .text(skillDirectory.path),
            "glossary": .text(selected.contains { $0.usesGlossary == true } ? glossary ?? "" : ""),
            "references": .rows(references),
            "checks": .rows(selected.map {
                ["check": .text($0.id), "title": .text($0.title), "instruction": .text($0.instruction ?? $0.summary)]
            })
        ]
    }

    private func findingFields(_ finding: AcademicFinding, target: String) -> ReviewTemplate.Fields {
        let check = checks.first { $0.id == finding.check }
        let location = (finding.filePath ?? target) + (finding.line.map { ":\($0)" } ?? "")
        return [
            "id": .text(finding.id), "check": .text(finding.check), "title": .text(check?.title ?? finding.check),
            "instruction": .text(check.map { $0.instruction ?? $0.summary } ?? ""),
            "kind": .text(finding.kind), "location": .text(location), "excerpt": .text(finding.excerpt),
            "message": .text(finding.message), "suggestion": .text(finding.suggestion ?? "")
        ]
    }

    fileprivate static func configurationError(_ message: String) -> NSError {
        NSError(domain: "ScholarWriteReview", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private struct ReviewTemplate {
    typealias Fields = [String: Field]

    enum Field {
        case text(String)
        case rows([Fields])
    }

    private enum Token {
        case literal(String)
        case field(String)
        case section(String, [Token])
    }

    private static let marker = #/\{\{([#/]?)([A-Za-z][A-Za-z0-9]*)\}\}/#
    private static let fieldNames: Set<String> = [
        "target", "project", "report", "skill", "glossary", "references", "path",
        "checks", "check", "title", "instruction", "projectScope", "activeScope",
        "id", "kind", "location", "excerpt", "message", "suggestion", "context",
        "count", "filtered", "allFindings", "findings", "index"
    ]

    private let tokens: [Token]

    init(_ data: Data, name: String) throws {
        let error = AcademicReviewProfile.configurationError("\(name) 中的模板字段或区块无效。")
        guard let source = String(data: data, encoding: .utf8),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw error }

        var sections: [(name: String, tokens: [Token])] = [("", [])]
        var cursor = source.startIndex
        for match in source.matches(of: Self.marker) {
            sections[sections.count - 1].tokens.append(.literal(String(source[cursor..<match.range.lowerBound])))
            cursor = match.range.upperBound
            let key = String(match.2)
            guard Self.fieldNames.contains(key) else { throw error }
            switch match.1 {
            case "#":
                sections.append((key, []))
            case "/":
                guard sections.count > 1, let section = sections.popLast(), section.name == key else { throw error }
                sections[sections.count - 1].tokens.append(.section(key, section.tokens))
            default:
                sections[sections.count - 1].tokens.append(.field(key))
            }
        }
        guard sections.count == 1 else { throw error }
        tokens = sections[0].tokens + [.literal(String(source[cursor...]))]
    }

    func render(_ fields: Fields) -> String {
        Self.render(tokens, fields).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func render(_ tokens: [Token], _ fields: Fields) -> String {
        tokens.map { token in
            switch token {
            case .literal(let value):
                return value
            case .field(let key):
                guard case .text(let value) = fields[key] else { return "" }
                return value
            case .section(let key, let children):
                switch fields[key] {
                case .text(let value) where !value.isEmpty:
                    return render(children, fields)
                case .rows(let rows):
                    return rows.map { render(children, fields.merging($0) { _, field in field }) }.joined()
                default:
                    return ""
                }
            }
        }.joined()
    }
}
