import Foundation

enum AcademicCheckCategory: String, CaseIterable, Identifiable, Codable {
    case structure = "结构与待办"
    case language = "表达与语言"
    case terminology = "术语与缩写"
    case references = "公式与引用"
    case numbers = "数值与表格"
    case journal = "投稿规范"

    var id: Self { self }
}

enum AcademicCheck: String, CaseIterable, Identifiable, Codable {
    case paragraphStructure = "paragraph-structure"
    case unfinishedContent = "unfinished-content"
    case plainLanguage = "plain-language"
    case claimStrength = "claim-strength"
    case connectiveRepetition = "connective-repetition"
    case sentenceLength = "sentence-length"
    case methodExposition = "method-exposition"
    case nounChains = "noun-chains"
    case terminologyConsistency = "terminology-consistency"
    case abbreviationFirstUse = "abbreviation-first-use"
    case headingAbbreviations = "heading-abbreviations"
    case abbreviationFrequency = "abbreviation-frequency"
    case mathematicalNotation = "mathematical-notation"
    case figureTable = "figure-table"
    case crossReference = "cross-reference"
    case citationConsistency = "citation-consistency"
    case numberReporting = "number-reporting"
    case tableNumbers = "table-numbers"
    case journalConventions = "journal-conventions"

    var id: Self { self }

    var scriptName: String { "check-\(rawValue).py" }

    var category: AcademicCheckCategory {
        switch self {
        case .paragraphStructure, .unfinishedContent: .structure
        case .plainLanguage, .claimStrength, .connectiveRepetition, .sentenceLength, .methodExposition, .nounChains: .language
        case .terminologyConsistency, .abbreviationFirstUse, .headingAbbreviations, .abbreviationFrequency: .terminology
        case .mathematicalNotation, .figureTable, .crossReference, .citationConsistency: .references
        case .numberReporting, .tableNumbers: .numbers
        case .journalConventions: .journal
        }
    }

    var title: String {
        switch self {
        case .paragraphStructure: "段落结构"
        case .unfinishedContent: "未完成标记 / TODO"
        case .plainLanguage: "套话与晦涩表达"
        case .claimStrength: "结论强度与绝对化"
        case .connectiveRepetition: "连接词重复"
        case .sentenceLength: "长句与句段"
        case .methodExposition: "方法步骤清晰度"
        case .nounChains: "长名词串"
        case .terminologyConsistency: "术语一致性"
        case .abbreviationFirstUse: "缩写首次定义"
        case .headingAbbreviations: "标题中的缩写"
        case .abbreviationFrequency: "缩写频次"
        case .mathematicalNotation: "数学记号与公式"
        case .figureTable: "图表标题与引用"
        case .crossReference: "交叉引用与标签"
        case .citationConsistency: "引文与 BibTeX"
        case .numberReporting: "数值与统计报告"
        case .tableNumbers: "表格数值"
        case .journalConventions: "投稿格式规范"
        }
    }

    var summary: String {
        switch self {
        case .paragraphStructure: "检查过短/过长段落与结构断裂"
        case .unfinishedContent: "查找 TODO、占位符与待补内容"
        case .plainLanguage: "提示防御性套话与生硬表达"
        case .claimStrength: "提示过强因果与绝对化措辞"
        case .connectiveRepetition: "检查相邻句连接词重复"
        case .sentenceLength: "标记过长或碎片化句子"
        case .methodExposition: "检查方法步骤与输入条件交代"
        case .nounChains: "提示可读性较差的长名词短语"
        case .terminologyConsistency: "对照术语表检查中英文用词一致"
        case .abbreviationFirstUse: "检查缩写是否在正文首次出现时展开"
        case .headingAbbreviations: "检查章节标题中的未展开缩写"
        case .abbreviationFrequency: "统计低频缩写，评估是否需要保留"
        case .mathematicalNotation: "检查公式记号、上下标与常见格式"
        case .figureTable: "核对图表编号、标题与正文引用"
        case .crossReference: "检查 \\label 与 \\ref/\\eqref 配对"
        case .citationConsistency: "核对 \\cite 键与 .bib 条目及序号"
        case .numberReporting: "检查统计数值、单位与区间写法"
        case .tableNumbers: "核对表格内数值格式与一致性"
        case .journalConventions: "检查标点、空格等一般排版规范"
        }
    }

    var referenceFiles: [String] {
        switch self {
        case .paragraphStructure, .unfinishedContent:
            ["references/review-and-revision.md", "references/sentences-paragraphs-repetition.md"]
        case .plainLanguage, .claimStrength, .connectiveRepetition, .sentenceLength, .nounChains:
            ["references/sentences-paragraphs-repetition.md", "references/review-and-revision.md"]
        case .methodExposition:
            ["references/manuscript-and-correspondence.md", "references/review-and-revision.md"]
        case .terminologyConsistency, .abbreviationFirstUse, .headingAbbreviations, .abbreviationFrequency:
            ["references/language-and-terminology.md"]
        case .mathematicalNotation, .numberReporting, .tableNumbers:
            ["references/results-numbers-notation.md", "references/figures-formulas-citations.md"]
        case .figureTable, .crossReference, .citationConsistency:
            ["references/figures-formulas-citations.md"]
        case .journalConventions:
            ["references/journal-submission-conventions.md", "references/layout-and-validation.md"]
        }
    }
}

enum AcademicCheckPreset: String, CaseIterable, Identifiable {
    case recommended = "常用体检"
    case language = "语言与结构"
    case references = "公式与引用"
    case all = "全部检查"

    var id: Self { self }

    var checks: Set<AcademicCheck> {
        switch self {
        case .recommended:
            [.unfinishedContent, .plainLanguage, .claimStrength, .abbreviationFirstUse,
             .mathematicalNotation, .figureTable, .crossReference, .citationConsistency]
        case .language:
            [.paragraphStructure, .unfinishedContent, .plainLanguage, .claimStrength,
             .connectiveRepetition, .sentenceLength, .methodExposition, .nounChains]
        case .references:
            [.mathematicalNotation, .figureTable, .crossReference, .citationConsistency,
             .numberReporting, .tableNumbers, .journalConventions]
        case .all:
            Set(AcademicCheck.allCases)
        }
    }
}

enum AcademicAuditScope: String, CaseIterable, Identifiable {
    case projectRoot = "主文稿项目"
    case activeFile = "当前文件"

    var id: Self { self }
}

enum SkillInstallTarget: String, CaseIterable, Identifiable, Codable {
    case agents = ".agents/skills"
    case claude = ".claude/skills"
    case both = "同时引入两处"

    var id: Self { self }

    var directories: [String] {
        switch self {
        case .agents: [".agents/skills"]
        case .claude: [".claude/skills"]
        case .both: [".agents/skills", ".claude/skills"]
        }
    }
}

struct SkillInstallStatus: Equatable, Codable {
    let agentsInstalled: Bool
    let claudeInstalled: Bool
    let yanYeSkillInstalled: Bool
    let resolvedSkillPath: String?

    var isInstalledInProject: Bool { agentsInstalled || claudeInstalled }
}

struct AcademicFinding: Identifiable, Codable, Equatable {
    let id: String
    let check: AcademicCheck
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

struct AcademicCheckResult: Identifiable, Codable, Equatable {
    let check: AcademicCheck
    let exitCode: Int32
    let candidateCount: Int
    let findings: [AcademicFinding]
    let output: String
    let errorMessage: String?

    var id: AcademicCheck { check }
    var succeeded: Bool { errorMessage == nil && (exitCode == 0 || exitCode == 1) }
}

struct AcademicAuditReport: Codable, Equatable {
    let runDate: Date
    let targetPath: String
    let skillSourcePath: String
    let results: [AcademicCheckResult]

    var findings: [AcademicFinding] { results.flatMap(\.findings) }
    var totalCandidates: Int { results.reduce(0) { $0 + max($1.candidateCount, $1.findings.count) } }
    var failedChecks: [AcademicCheckResult] { results.filter { !$0.succeeded } }
}

enum AcademicSkillManager {
    static let academicSkillFolderName = "academic-writing"
    static let yanYeSkillFolderName = "yanye-editor"

    static func bundledAcademicSkillURL(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "AcademicWritingSkill", withExtension: nil)
    }

    static func bundledYanYeSkillURL(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "YanYeSkill", withExtension: nil)
    }

    static func resolveSkillDirectory(in projectDirectory: URL?, bundle: Bundle = .main) -> URL? {
        let fm = FileManager.default
        if let projectDirectory {
            for rel in [".agents/skills/\(academicSkillFolderName)", ".claude/skills/\(academicSkillFolderName)"] {
                let candidate = projectDirectory.appendingPathComponent(rel, isDirectory: true)
                if fm.fileExists(atPath: candidate.appendingPathComponent("SKILL.md").path) {
                    return candidate
                }
            }
        }
        if let bundled = bundledAcademicSkillURL(bundle: bundle),
           fm.fileExists(atPath: bundled.appendingPathComponent("SKILL.md").path) {
            return bundled
        }
        return nil
    }

    static func installStatus(in projectDirectory: URL?, bundle: Bundle = .main) -> SkillInstallStatus {
        let fm = FileManager.default
        let agentsSkill = projectDirectory?.appendingPathComponent(".agents/skills/\(academicSkillFolderName)/SKILL.md")
        let claudeSkill = projectDirectory?.appendingPathComponent(".claude/skills/\(academicSkillFolderName)/SKILL.md")
        let agentsYanYe = projectDirectory?.appendingPathComponent(".agents/skills/\(yanYeSkillFolderName)/SKILL.md")
        let claudeYanYe = projectDirectory?.appendingPathComponent(".claude/skills/\(yanYeSkillFolderName)/SKILL.md")

        let hasAgents = agentsSkill.map { fm.fileExists(atPath: $0.path) } ?? false
        let hasClaude = claudeSkill.map { fm.fileExists(atPath: $0.path) } ?? false
        let hasYanYe = (agentsYanYe.map { fm.fileExists(atPath: $0.path) } ?? false) ||
                       (claudeYanYe.map { fm.fileExists(atPath: $0.path) } ?? false)

        return SkillInstallStatus(
            agentsInstalled: hasAgents,
            claudeInstalled: hasClaude,
            yanYeSkillInstalled: hasYanYe,
            resolvedSkillPath: resolveSkillDirectory(in: projectDirectory, bundle: bundle)?.path
        )
    }

    @discardableResult
    static func installSkill(into projectDirectory: URL, target: SkillInstallTarget = .agents, bundle: Bundle = .main) throws -> [URL] {
        guard let academicSource = bundledAcademicSkillURL(bundle: bundle) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "未在应用资源中找到内置的 academic-writing skill。"])
        }
        let yanYeSource = bundledYanYeSkillURL(bundle: bundle)
        let fm = FileManager.default
        var installed: [URL] = []

        for baseRel in target.directories {
            let skillsRoot = projectDirectory.appendingPathComponent(baseRel, isDirectory: true)
            try fm.createDirectory(at: skillsRoot, withIntermediateDirectories: true)

            let academicDest = skillsRoot.appendingPathComponent(academicSkillFolderName, isDirectory: true)
            try replaceDirectory(at: academicDest, from: academicSource)
            installed.append(academicDest)

            if let yanYeSource {
                let yanYeDest = skillsRoot.appendingPathComponent(yanYeSkillFolderName, isDirectory: true)
                try replaceDirectory(at: yanYeDest, from: yanYeSource)
                installed.append(yanYeDest)
            }
        }
        return installed
    }

    private static func replaceDirectory(at destination: URL, from source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.copyItem(at: source, to: destination)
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
        guard let entries = try? fm.contentsOfDirectory(at: projectDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries.filter { url in
            guard url.pathExtension.lowercased() == "json" else { return false }
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            return name.contains("glossary") || name.contains("term") || name.contains("术语")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

enum AcademicAuditRunner {
    static func pythonExecutable() -> String? {
        for candidate in ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"] {
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func run(
        targetFile: URL,
        checks: [AcademicCheck],
        glossaryURL: URL? = nil,
        skillDirectory: URL,
        projectDirectory: URL? = nil
    ) async -> AcademicAuditReport {
        let ordered = AcademicCheck.allCases.filter { checks.contains($0) }
        guard let python = pythonExecutable() else {
            let err = AcademicCheckResult(
                check: ordered.first ?? .plainLanguage,
                exitCode: -1,
                candidateCount: 0,
                findings: [],
                output: "",
                errorMessage: "未找到 python3（请确认系统已安装 Python 3）。"
            )
            return AcademicAuditReport(runDate: Date(), targetPath: targetFile.path, skillSourcePath: skillDirectory.path, results: [err])
        }

        let results = await Task.detached(priority: .userInitiated) {
            var collected: [AcademicCheckResult] = []
            for check in ordered {
                let result = runSingleCheck(
                    python: python,
                    check: check,
                    targetFile: targetFile,
                    glossaryURL: glossaryURL,
                    skillDirectory: skillDirectory,
                    projectDirectory: projectDirectory
                )
                collected.append(result)
            }
            return collected
        }.value

        return AcademicAuditReport(
            runDate: Date(),
            targetPath: targetFile.path,
            skillSourcePath: skillDirectory.path,
            results: results
        )
    }

    private static func runSingleCheck(
        python: String,
        check: AcademicCheck,
        targetFile: URL,
        glossaryURL: URL?,
        skillDirectory: URL,
        projectDirectory: URL?
    ) -> AcademicCheckResult {
        let script = skillDirectory.appendingPathComponent("scripts/\(check.scriptName)")
        guard FileManager.default.fileExists(atPath: script.path) else {
            return AcademicCheckResult(
                check: check, exitCode: -1, candidateCount: 0, findings: [], output: "",
                errorMessage: "找不到检查脚本 \(check.scriptName)"
            )
        }

        var args = [script.path, targetFile.path, "--json"]
        if check == .terminologyConsistency, let glossaryURL {
            args.append(contentsOf: ["--glossary", glossaryURL.path])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = args
        if let cwd = projectDirectory ?? targetFile.deletingLastPathComponent() as URL? {
            process.currentDirectoryURL = cwd
        }
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return AcademicCheckResult(
                check: check, exitCode: -1, candidateCount: 0, findings: [], output: "",
                errorMessage: error.localizedDescription
            )
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let exitCode = process.terminationStatus
        let stderrText = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !stdoutData.isEmpty else {
            return AcademicCheckResult(
                check: check, exitCode: exitCode, candidateCount: 0, findings: [], output: "",
                errorMessage: stderrText.isEmpty ? "脚本未返回输出（退出码 \(exitCode)）" : stderrText
            )
        }

        return parseReportJSON(data: stdoutData, exitCode: exitCode, stderr: stderrText, check: check, defaultFile: targetFile.path)
    }

    private static func parseReportJSON(
        data: Data,
        exitCode: Int32,
        stderr: String,
        check: AcademicCheck,
        defaultFile: String
    ) -> AcademicCheckResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            return AcademicCheckResult(
                check: check, exitCode: exitCode, candidateCount: 0, findings: [], output: raw,
                errorMessage: stderr.isEmpty ? "无法解析检查器 JSON 输出" : stderr
            )
        }

        let output = root["output"] as? String ?? ""
        var rawFindings: [[String: Any]] = []
        var candidateCount = 0

        if let audit = root["audit"] as? [String: Any] {
            rawFindings = audit["findings"] as? [[String: Any]] ?? []
            candidateCount = audit["candidateCount"] as? Int ?? rawFindings.count
        } else if let conventions = root["conventions"] as? [String: Any] {
            rawFindings = conventions["findings"] as? [[String: Any]] ?? []
            candidateCount = conventions["candidateCount"] as? Int ?? rawFindings.count
        } else if let frequency = root["frequency"] as? [String: Any] {
            let entries = frequency["entries"] as? [[String: Any]] ?? []
            candidateCount = frequency["candidateCount"] as? Int ?? 0
            rawFindings = entries.filter { ($0["status"] as? String) == "review" }
        }

        var findings: [AcademicFinding] = []
        for (index, item) in rawFindings.enumerated() {
            let kind = (item["kind"] as? String) ?? (check == .abbreviationFrequency ? "abbreviation-frequency" : check.rawValue)
            let severity = (item["severity"] as? String) ?? (item["status"] as? String) ?? "review"
            let filePath = (item["file"] as? String) ?? defaultFile
            let line = item["line"] as? Int
            let endLine = item["endLine"] as? Int
            let token = item["token"] as? String
            let text = (item["text"] as? String) ?? (item["excerpt"] as? String) ?? (item["sentence"] as? String) ?? token ?? ""
            var message = (item["message"] as? String) ?? (item["reason"] as? String) ?? ""
            if message.isEmpty, check == .abbreviationFrequency {
                let problems = (item["problems"] as? [String])?.joined(separator: ", ") ?? ""
                message = problems.isEmpty ? "缩写出现频次较低，请确认是否有必要缩写。" : "在 \(problems) 中出现频次低于阈值，请核对是否保留缩写。"
            } else if message.isEmpty {
                message = kind
            }
            let suggestion = (item["suggestion"] as? String) ?? (item["guidance"] as? String)

            let id = "\(check.rawValue)-\(index)-\(line ?? 0)-\(kind)"
            findings.append(AcademicFinding(
                id: id,
                check: check,
                kind: kind,
                severity: severity,
                filePath: filePath,
                line: line,
                endLine: endLine,
                token: token,
                excerpt: text,
                message: message,
                suggestion: suggestion
            ))
        }

        let failure = (exitCode == 0 || exitCode == 1) ? nil : (stderr.isEmpty ? "检查器返回状态码 \(exitCode)" : stderr)
        return AcademicCheckResult(
            check: check,
            exitCode: exitCode,
            candidateCount: candidateCount,
            findings: findings,
            output: output,
            errorMessage: failure
        )
    }
}

enum AcademicPromptBuilder {
    static func prompt(
        for checks: [AcademicCheck],
        targetPath: String,
        projectDirectory: String?,
        skillDirectory: String?,
        glossaryPath: String?,
        report: AcademicAuditReport?
    ) -> String {
        let ordered = AcademicCheck.allCases.filter { checks.contains($0) }
        let skillRoot = skillDirectory ?? ".agents/skills/academic-writing"
        let refs = Array(Set(ordered.flatMap(\.referenceFiles))).sorted()

        var lines: [String] = []
        if ordered.count == 1, let single = ordered.first {
            lines.append("请对我的学术文稿执行「\(single.title)」审阅与核查（\(single.summary)）。")
        } else {
            let titles = ordered.map(\.title).joined(separator: "、")
            lines.append("请对我的学术文稿执行以下学术写作检查：\(titles)。")
        }
        lines.append("")
        lines.append("## 目标与路径")
        if let projectDirectory, !projectDirectory.isEmpty {
            lines.append("- 工作目录：`\(projectDirectory)`")
        }
        lines.append("- 目标文稿：`\(targetPath)`")
        lines.append("- Skill 入口：`\(skillRoot)/SKILL.md`")
        if !refs.isEmpty {
            lines.append("- 优先查阅规范：\(refs.map { "`\(skillRoot)/\($0)`" }.joined(separator: "、"))")
        }
        if ordered.contains(.terminologyConsistency), let glossaryPath, !glossaryPath.isEmpty {
            lines.append("- 术语表 JSON：`\(glossaryPath)`")
        }

        lines.append("")
        lines.append("## 本地机械检查命令")
        for check in ordered {
            var cmd = "python3 \"\(skillRoot)/scripts/\(check.scriptName)\" \"\(targetPath)\" --json"
            if check == .terminologyConsistency, let glossaryPath, !glossaryPath.isEmpty {
                cmd += " --glossary \"\(glossaryPath)\""
            }
            lines.append("- \(check.title)：`\(cmd)`")
        }

        if let report {
            let matching = report.results.filter { ordered.contains($0.check) }
            let findings = matching.flatMap(\.findings)
            if !findings.isEmpty {
                lines.append("")
                lines.append("## 砚页本地检查已检出候选（共 \(findings.count) 条，请结合上下文逐条复核）")
                for finding in findings.prefix(40) {
                    let loc = finding.line.map { "\(finding.fileName.isEmpty ? "当前文稿" : finding.fileName):L\($0)" } ?? finding.fileName
                    var item = "- [\(finding.check.title)] `\(loc)` (\(finding.kind))：\(finding.message)"
                    if !finding.excerpt.isEmpty {
                        item += "\n  原文：\(finding.excerpt)"
                    }
                    if let suggestion = finding.suggestion, !suggestion.isEmpty {
                        item += "\n  方向：\(suggestion)"
                    }
                    lines.append(item)
                }
                if findings.count > 40 {
                    lines.append("- ……其余 \(findings.count - 40) 条请通过上方 `--json` 命令或直接读取文件查看。")
                }
            }
        }

        lines.append("")
        lines.append("## 要求与交付")
        lines.append("- 读取相关章节上下文、定义与数据依据后逐条判断，区分真正需要修改的问题与合理的学术表达（机械命中的候选项并非必然错误）。")
        lines.append("- 如需与正在运行的砚页（YanYe）编辑器联动，可通过 `yanye context --json`、`yanye read --json`、`yanye edit`、`yanye navigate` 和 `yanye compile --wait --json`（或 `yanye` MCP 工具）读取选区、以支持撤销的方式改稿并验证排版。")
        lines.append("- 默认先列出位置、问题依据与修改建议；若我确认改稿再写回源稿并保留未涉及段落原貌。")
        return lines.joined(separator: "\n")
    }

    static func prompt(
        for finding: AcademicFinding,
        targetPath: String,
        projectDirectory: String?,
        skillDirectory: String?,
        surroundingExcerpt: String?
    ) -> String {
        let skillRoot = skillDirectory ?? ".agents/skills/academic-writing"
        let file = finding.filePath ?? targetPath
        let lineText = finding.line.map { ":\($0)" } ?? ""
        var lines: [String] = [
            "请帮我复核并处理这一处「\(finding.check.title)」问题：",
            "",
            "- 位置：`\(file)\(lineText)`",
            "- 规则类型：`\(finding.kind)`（\(finding.check.title)）"
        ]
        if let projectDirectory, !projectDirectory.isEmpty {
            lines.append("- 工作目录：`\(projectDirectory)`")
        }
        lines.append("- 参考规范：\(finding.check.referenceFiles.map { "`\(skillRoot)/\($0)`" }.joined(separator: "、"))")
        if !finding.excerpt.isEmpty {
            lines.append("- 检出片段：\(finding.excerpt)")
        }
        lines.append("- 检出原因：\(finding.message)")
        if let suggestion = finding.suggestion, !suggestion.isEmpty {
            lines.append("- 修改方向：\(suggestion)")
        }
        if let surroundingExcerpt, !surroundingExcerpt.isEmpty {
            lines.append("")
            lines.append("### 周边源码上下文")
            lines.append("```tex")
            lines.append(surroundingExcerpt)
            lines.append("```")
        }
        lines.append("")
        lines.append("请结合上下段语义判断这里是否需要修改；如需改稿，给出可直接替换的 LaTeX 正文（或通过 `yanye edit` 写入砚页缓冲区）。")
        return lines.joined(separator: "\n")
    }
}
