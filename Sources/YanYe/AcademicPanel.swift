import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class AcademicPanelState: ObservableObject {
    @Published var showingCustomChecks = false
    @Published var showingAISetup = false
    @Published var filterText = ""
    @Published var cliInstalled = AcademicSkillManager.isCLILinkInstalled()
    @Published var bridgeNotice: String?
}

struct AcademicAuditView: View {
    @ObservedObject var model: Workspace
    @StateObject private var uiState = AcademicPanelState()

    private var glossaries: [URL] {
        AcademicSkillManager.discoveredGlossaries(in: model.projectDirectory)
    }

    private var filteredFindings: [AcademicFinding] {
        guard let report = model.academicReport else { return [] }
        let query = uiState.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return report.findings }
        return report.findings.filter { finding in
            finding.message.localizedCaseInsensitiveContains(query) ||
            finding.excerpt.localizedCaseInsensitiveContains(query) ||
            finding.kind.localizedCaseInsensitiveContains(query) ||
            finding.check.title.localizedCaseInsensitiveContains(query) ||
            finding.fileName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    skillCard
                    runnerCard
                    if let report = model.academicReport {
                        reportSection(report)
                    } else if !model.runningAcademicAudit {
                        emptyGuide
                    }
                }
                .padding(14)
            }
            .yanyeSoftTopScrollEdge()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: PaperPalette.sidebar))
        .onAppear {
            model.refreshSkillInstallStatus()
            uiState.cliInstalled = AcademicSkillManager.isCLILinkInstalled()
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("学术检查与 AI", systemImage: "checklist")
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize()
                Spacer(minLength: 8)
                Button {
                    uiState.showingAISetup.toggle()
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("AI 桥接与 CLI / MCP 配置")
                .popover(isPresented: $uiState.showingAISetup, arrowEdge: .bottom) {
                    aiSetupPopover
                }

                Button {
                    model.showingAcademicAudit = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("关闭学术检查面板")
                .accessibilityLabel("关闭学术检查面板")
            }
            .padding(.horizontal, 14)
            .frame(height: 43)
            Divider()
        }
        .background(Color(nsColor: PaperPalette.chrome))
    }

    private var skillCard: some View {
        let status = model.skillInstallStatus
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: status.isInstalledInProject ? "checkmark.seal.fill" : "sparkles")
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                Text("工作区 Academic Skill")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if status.isInstalledInProject {
                    Text(statusBadgeText(status))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(nsColor: PaperPalette.accent))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: PaperPalette.accent).opacity(0.14), in: Capsule())
                }
            }

            Text(model.projectDirectory == nil
                 ? "文稿尚未保存到工作目录；内置检查器可直接运行，保存后可将 Skill 一键引入项目。"
                 : (status.isInstalledInProject
                    ? "已在工作目录引入 academic-writing 与 yanye-editor，AI 助手可直接调用本地审稿脚本与编辑器联动。"
                    : "一键将 academic-writing（学术检查）与 yanye-editor（AI 联动）引入当前工作目录。"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Menu {
                    Button("引入到 .agents/skills（通用 Agent 规范）") {
                        model.installAcademicSkill(target: .agents)
                    }
                    Button("引入到 .claude/skills（Claude Code）") {
                        model.installAcademicSkill(target: .claude)
                    }
                    Button("同时引入到两处") {
                        model.installAcademicSkill(target: .both)
                    }
                } label: {
                    Label(status.isInstalledInProject ? "更新 / 引入到工作目录" : "引入到工作目录", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .yanyeGlassSurface(in: Capsule(), tint: Color(nsColor: PaperPalette.accent), interactive: true)

                Button {
                    uiState.showingAISetup = true
                } label: {
                    Label("AI 联动", systemImage: "link")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
            }
        }
        .padding(12)
        .background(Color(nsColor: PaperPalette.floating), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private func statusBadgeText(_ status: SkillInstallStatus) -> String {
        if status.agentsInstalled && status.claudeInstalled { return ".agents + .claude" }
        if status.agentsInstalled { return ".agents/skills" }
        if status.claudeInstalled { return ".claude/skills" }
        return "已内置"
    }

    private var runnerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("检查范围")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Picker("检查范围", selection: $model.academicScope) {
                    ForEach(AcademicAuditScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 176)
            }

            HStack(spacing: 6) {
                ForEach(AcademicCheckPreset.allCases) { preset in
                    let active = model.selectedAcademicChecks == preset.checks
                    Button {
                        model.selectedAcademicChecks = preset.checks
                    } label: {
                        Text(preset.rawValue)
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color(nsColor: PaperPalette.accent) : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                active ? Color(nsColor: PaperPalette.accent).opacity(0.16) : Color.primary.opacity(0.05),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            DisclosureGroup("自定义检查项（已选 \(model.selectedAcademicChecks.count) / \(AcademicCheck.allCases.count)）", isExpanded: $uiState.showingCustomChecks) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(AcademicCheckCategory.allCases) { category in
                        let items = AcademicCheck.allCases.filter { $0.category == category }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(category.rawValue)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                            ForEach(items) { check in
                                HStack(spacing: 6) {
                                    Toggle(isOn: Binding(
                                        get: { model.selectedAcademicChecks.contains(check) },
                                        set: { on in
                                            if on { model.selectedAcademicChecks.insert(check) }
                                            else { model.selectedAcademicChecks.remove(check) }
                                        }
                                    )) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(check.title).font(.system(size: 11.5))
                                            Text(check.summary).font(.system(size: 10)).foregroundStyle(.secondary)
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                    Spacer(minLength: 4)
                                    Button {
                                        model.copyAcademicPrompt(for: [check])
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("复制「\(check.title)」给其他 AI 执行的提示词")
                                }
                            }
                        }
                    }

                    if model.selectedAcademicChecks.contains(.terminologyConsistency) {
                        Divider().padding(.vertical, 2)
                        HStack {
                            Text("术语表 JSON")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Menu {
                                Button("自动/不使用") { model.academicGlossaryURL = nil }
                                ForEach(glossaries, id: \.self) { url in
                                    Button(url.lastPathComponent) { model.academicGlossaryURL = url }
                                }
                                Divider()
                                Button("选择本地术语表 JSON…") { pickGlossaryFile() }
                            } label: {
                                Text(model.academicGlossaryURL?.lastPathComponent ?? "未选择")
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                }
                .padding(.top, 4)
            }
            .font(.system(size: 11.5))

            HStack(spacing: 8) {
                Button {
                    Task { await model.runAcademicAudit() }
                } label: {
                    HStack(spacing: 6) {
                        if model.runningAcademicAudit {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(model.runningAcademicAudit ? "正在检查…" : "运行学术检查")
                    }
                    .frame(maxWidth: .infinity)
                }
                .yanyeProminentGlassButton()
                .disabled(model.runningAcademicAudit || model.selectedAcademicChecks.isEmpty)

                Menu {
                    Button("复制「当前已选检查项」提示词") {
                        model.copyAcademicPrompt(for: Array(model.selectedAcademicChecks))
                    }
                    .disabled(model.selectedAcademicChecks.isEmpty)

                    if let report = model.academicReport, !report.findings.isEmpty {
                        Button("复制「本次全部待复核结果」提示词") {
                            let checks = Array(Set(report.findings.map(\.check)))
                            model.copyAcademicPrompt(for: checks, label: "全部待复核结果")
                        }
                    }

                    Divider()
                    ForEach(AcademicCheckCategory.allCases) { category in
                        Menu(category.rawValue) {
                            ForEach(AcademicCheck.allCases.filter { $0.category == category }) { check in
                                Button(check.title) {
                                    model.copyAcademicPrompt(for: [check])
                                }
                            }
                        }
                    }
                } label: {
                    Label("复制提示词", systemImage: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 26)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
                .help("复制某项检查或检查结果的 AI 提示词，交给其他 AI Harness 运行")
            }
        }
        .padding(12)
        .background(Color(nsColor: PaperPalette.floating), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    @ViewBuilder
    private func reportSection(_ report: AcademicAuditReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("检查结果 · \(report.findings.count) 处待复核")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if !report.findings.isEmpty {
                    Button {
                        let checks = Array(Set(report.findings.map(\.check)))
                        model.copyAcademicPrompt(for: checks, label: "全部待复核结果")
                    } label: {
                        Label("复制提示词", systemImage: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .help("将本次检出的待复核项与参考规范打包为提示词，交给外部 AI 处理")
                }
                Text(URL(fileURLWithPath: report.targetPath).lastPathComponent)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if !report.failedChecks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.failedChecks) { failed in
                        Text("⚠️ \(failed.check.title)：\(failed.errorMessage ?? "运行失败")")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            }

            if !report.findings.isEmpty {
                TextField("筛选结果（关键词、行号或检查项）", text: $uiState.filterText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            if filteredFindings.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: report.findings.isEmpty ? "checkmark.circle" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 20))
                        .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    Text(report.findings.isEmpty ? "所选检查项未发现候选项" : "没有符合筛选条件的记录")
                        .font(.system(size: 12, weight: .medium))
                    Text("机械规则仅作审阅线索；语义、推导与论证强度仍建议结合上下文通读。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color(nsColor: PaperPalette.floating), in: RoundedRectangle(cornerRadius: 10))
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filteredFindings) { finding in
                        findingCard(finding)
                    }
                }
            }
        }
    }

    private func findingCard(_ finding: AcademicFinding) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(finding.check.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: PaperPalette.accent).opacity(0.14), in: Capsule())

                if let line = finding.line {
                    Text(finding.fileName.isEmpty ? "L\(line)" : "\(finding.fileName):L\(line)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.copyAcademicPrompt(for: finding)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("复制此条问题的 AI 提示词")
            }

            Button {
                let url = finding.filePath.map { URL(fileURLWithPath: $0) }
                _ = model.navigate(to: url, line: finding.line ?? 1)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if !finding.excerpt.isEmpty {
                        Text(finding.excerpt)
                            .font(.system(size: 11))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }

                    Text(finding.message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    if let suggestion = finding.suggestion, !suggestion.isEmpty {
                        Text("建议：\(suggestion)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(nsColor: PaperPalette.mathDelimiter))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: PaperPalette.floating), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .contextMenu {
            Button("跳转到源稿") {
                let url = finding.filePath.map { URL(fileURLWithPath: $0) }
                _ = model.navigate(to: url, line: finding.line ?? 1)
            }
            Button("复制此条 AI 提示词") {
                model.copyAcademicPrompt(for: finding)
            }
            Button("复制「\(finding.check.title)」整类提示词") {
                model.copyAcademicPrompt(for: [finding.check])
            }
        }
    }

    private var emptyGuide: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("内置学术审稿与 AI 协同")
                .font(.system(size: 11.5, weight: .semibold))
            Text("1. 点击上方「运行学术检查」，即刻在本地检测套话、术语、缩写、公式记号、图表引用与 BibTeX 一致性，点击结果可直接跳回源稿。")
            Text("2. 点击「引入到工作目录」可将 academic-writing 与 yanye-editor Skill 写入项目，配合 CLI / MCP 让外部 AI 直接读取光标选区、修改缓冲区与触发 XeLaTeX 编译。")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: PaperPalette.floating).opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
    }

    private var aiSetupPopover: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("AI 交互桥接（CLI & MCP）")
                .font(.system(size: 13, weight: .semibold))

            Text("砚页在运行时会开放本地通信接口（`bridge.sock`），让 Claude Code、Codex、Antigravity、Cursor 等 AI 工具读取光标选区、支持撤销地改稿、触发排版并运行学术检查。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    do {
                        let url = try AcademicSkillManager.installCLISymlink()
                        uiState.cliInstalled = true
                        uiState.bridgeNotice = "已安装到 \(url.path)"
                    } catch {
                        uiState.bridgeNotice = error.localizedDescription
                    }
                } label: {
                    Label(uiState.cliInstalled ? "更新 ~/.local/bin/yanye" : "安装 yanye 命令行", systemImage: "terminal.fill")
                }
                .yanyeProminentGlassButton()

                Button("复制 MCP 配置") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AcademicSkillManager.mcpConfigJSON(), forType: .string)
                    uiState.bridgeNotice = "已复制 MCP 配置 JSON"
                }
                .buttonStyle(.bordered)
            }

            Text(AcademicSkillManager.mcpConfigJSON())
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: PaperPalette.source), in: RoundedRectangle(cornerRadius: 6))

            if let bridgeNotice = uiState.bridgeNotice {
                Text(bridgeNotice)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
            }
        }
        .padding(14)
        .frame(width: 390)
    }

    private func pickGlossaryFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "选择术语表 JSON（格式：{\"terms\":[{\"zh\":\"样本量\",\"en\":\"sample size\"}]}）。"
        if panel.runModal() == .OK, let url = panel.url {
            model.academicGlossaryURL = url
        }
    }
}
