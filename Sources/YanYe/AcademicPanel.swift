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
    @Published var hoveredFindingID: String?
}

struct AcademicAuditView: View {
    @ObservedObject var model: Workspace
    @StateObject private var uiState = AcademicPanelState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var dark: Bool { colorScheme == .dark }
    private var primaryActionFill: Color {
        dark ? Color(red: 0.29, green: 0.41, blue: 0.67) : Color(red: 0.25, green: 0.37, blue: 0.60)
    }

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
                VStack(alignment: .leading, spacing: 0) {
                    skillSection
                    sectionDivider
                    runnerSection
                    sectionDivider
                    resultsSection
                }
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

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(dark ? 0.09 : 0.07))
            .frame(height: 0.5)
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("学术检查", systemImage: "checklist")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
                Button {
                    uiState.showingAISetup.toggle()
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(nsColor: PaperPalette.ink).opacity(0.82))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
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
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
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

    // MARK: - Section 1: Workspace Skill & AI Bridge

    private var skillSection: some View {
        let status = model.skillInstallStatus
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: status.isInstalledInProject ? "checkmark.seal.fill" : "sparkles")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                Text("工作区 Skill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(statusBadgeText(status))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(status.isInstalledInProject ? Color(nsColor: PaperPalette.accent) : .secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (status.isInstalledInProject ? Color(nsColor: PaperPalette.accent) : Color.primary)
                            .opacity(dark ? 0.16 : 0.10),
                        in: Capsule()
                    )
            }

            HStack(spacing: 8) {
                Menu {
                    Button("引入到 .agents/skills（通用规范）") {
                        model.installAcademicSkill(target: .agents)
                    }
                    Button("引入到 .claude/skills（Claude Code）") {
                        model.installAcademicSkill(target: .claude)
                    }
                    Button("同时引入到两处") {
                        model.installAcademicSkill(target: .both)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                        Text(status.isInstalledInProject ? "更新 Skill" : "引入到项目")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.ink))
                    .frame(maxWidth: .infinity)
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
                .help("将 academic-writing 与 yanye-editor Skill 写入当前工作目录")

                Button {
                    uiState.showingAISetup = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "link")
                        Text("AI 桥接")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.ink))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                }
                .buttonStyle(.plain)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
                .help("安装 yanye 命令行工具或复制 MCP 配置")
            }

            if model.projectDirectory == nil {
                Text("保存文稿后可引入到工作目录；当前可直接运行内置检查。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func statusBadgeText(_ status: SkillInstallStatus) -> String {
        if status.agentsInstalled && status.claudeInstalled { return ".agents + .claude" }
        if status.agentsInstalled { return ".agents/skills" }
        if status.claudeInstalled { return ".claude/skills" }
        return "仅内置"
    }

    // MARK: - Section 2: Audit Controls

    private var runnerSection: some View {
        let presetColumns = [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6)
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("检查范围")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: 6)
                Picker("检查范围", selection: $model.academicScope) {
                    Text("主文稿").tag(AcademicAuditScope.projectRoot)
                    Text("当前文件").tag(AcademicAuditScope.activeFile)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 152)
            }

            LazyVGrid(columns: presetColumns, spacing: 6) {
                ForEach(AcademicCheckPreset.allCases) { preset in
                    let active = model.selectedAcademicChecks == preset.checks
                    Button {
                        model.selectedAcademicChecks = preset.checks
                    } label: {
                        Text(preset.rawValue)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color(nsColor: PaperPalette.sidebarHeading) : Color(nsColor: PaperPalette.ink).opacity(0.75))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 27)
                            .background {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(active
                                          ? Color(nsColor: PaperPalette.accent).opacity(dark ? 0.22 : 0.14)
                                          : Color.primary.opacity(dark ? 0.055 : 0.04))
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(
                                        active
                                            ? Color(nsColor: PaperPalette.accent).opacity(dark ? 0.45 : 0.35)
                                            : Color.primary.opacity(dark ? 0.08 : 0.06),
                                        lineWidth: 0.5
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                }
            }

            DisclosureGroup(
                "自定义检查项（\(model.selectedAcademicChecks.count)/\(AcademicCheck.allCases.count)）",
                isExpanded: $uiState.showingCustomChecks
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(AcademicCheckCategory.allCases) { category in
                        let items = AcademicCheck.allCases.filter { $0.category == category }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(category.rawValue)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 5)
                            ForEach(items) { check in
                                HStack(spacing: 6) {
                                    Toggle(isOn: Binding(
                                        get: { model.selectedAcademicChecks.contains(check) },
                                        set: { on in
                                            if on { model.selectedAcademicChecks.insert(check) }
                                            else { model.selectedAcademicChecks.remove(check) }
                                        }
                                    )) {
                                        Text(check.title)
                                            .font(.system(size: 11.5))
                                            .lineLimit(1)
                                    }
                                    .toggleStyle(.checkbox)
                                    .help(check.summary)
                                    Spacer(minLength: 4)
                                    Button {
                                        model.copyAcademicPrompt(for: [check])
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20, height: 18)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .help("复制「\(check.title)」给其他 AI 执行的提示词")
                                }
                            }
                        }
                    }

                    if model.selectedAcademicChecks.contains(.terminologyConsistency) {
                        Divider().padding(.vertical, 3)
                        HStack {
                            Text("术语表 JSON")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Menu {
                                Button("自动 / 不使用") { model.academicGlossaryURL = nil }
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
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(nsColor: PaperPalette.ink).opacity(0.85))

            HStack(spacing: 8) {
                Button {
                    Task { await model.runAcademicAudit() }
                } label: {
                    HStack(spacing: 6) {
                        if model.runningAcademicAudit {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10))
                        }
                        Text(model.runningAcademicAudit ? "检查中…" : "运行检查")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        Capsule()
                            .fill(primaryActionFill)
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(dark ? 0.18 : 0.25), lineWidth: 0.5)
                            )
                    )
                    .shadow(color: primaryActionFill.opacity(0.28), radius: 4, y: 1)
                }
                .buttonStyle(.plain)
                .disabled(model.runningAcademicAudit || model.selectedAcademicChecks.isEmpty)
                .opacity((model.runningAcademicAudit || model.selectedAcademicChecks.isEmpty) ? 0.65 : 1)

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
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                        Text("提示词")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.ink))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: 30)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
                .help("复制某项检查或检查结果的 AI 提示词，交给其他 AI Harness 运行")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Section 3: Results

    @ViewBuilder
    private var resultsSection: some View {
        if let report = model.academicReport {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("\(report.findings.count) 处待复核")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    Text("· \(URL(fileURLWithPath: report.targetPath).lastPathComponent)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if !report.findings.isEmpty {
                        Button {
                            let checks = Array(Set(report.findings.map(\.check)))
                            model.copyAcademicPrompt(for: checks, label: "全部待复核结果")
                        } label: {
                            Label("全部提示词", systemImage: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(nsColor: PaperPalette.accent))
                        }
                        .buttonStyle(.borderless)
                        .help("将本次检出的全部待复核项打包为提示词，交给外部 AI 处理")
                    }
                }

                if !report.failedChecks.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(report.failedChecks) { failed in
                            Text("• \(failed.check.title)：\(failed.errorMessage ?? "运行失败")")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                if !report.findings.isEmpty {
                    TextField("筛选关键词、行号或检查项", text: $uiState.filterText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }

                if filteredFindings.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: report.findings.isEmpty ? "checkmark.circle" : "line.3.horizontal.decrease.circle")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(Color(nsColor: PaperPalette.accent))
                        Text(report.findings.isEmpty ? "未发现机械规则候选项" : "没有符合筛选条件的条目")
                            .font(.system(size: 12, weight: .medium))
                        Text("规则未命中不代表无需润色；论证与推导仍建议结合上下文复核。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredFindings) { finding in
                            findingCard(finding)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        } else if !model.runningAcademicAudit {
            VStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass")
                    .font(.system(size: 26, weight: .ultraLight))
                    .foregroundStyle(.secondary)
                Text("选择预设并运行检查")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                Text("点击检出条目可跳回源稿对应行，也可按单项或单条问题复制提示词交给外部 AI 处理。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            .padding(.horizontal, 14)
        }
    }

    private func findingCard(_ finding: AcademicFinding) -> some View {
        let hovered = uiState.hoveredFindingID == finding.id
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(finding.check.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: PaperPalette.accent).opacity(dark ? 0.18 : 0.12), in: Capsule())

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
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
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
                            .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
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
        .background(
            Color(nsColor: hovered ? PaperPalette.activeRow : PaperPalette.floating),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(hovered ? 0.14 : 0.07), lineWidth: 0.5)
        )
        .onHover { inside in
            uiState.hoveredFindingID = inside ? finding.id : (uiState.hoveredFindingID == finding.id ? nil : uiState.hoveredFindingID)
        }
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

    private var aiSetupPopover: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("AI 交互桥接（CLI & MCP）")
                .font(.system(size: 13, weight: .semibold))

            Text("砚页运行时开放本地 Socket（bridge.sock），供 Claude Code、Codex、Antigravity、Cursor 等外部 AI Harness 读取光标选区、以支持撤销的方式改稿与触发排版。")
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
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(primaryActionFill, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AcademicSkillManager.mcpConfigJSON(), forType: .string)
                    uiState.bridgeNotice = "已复制 MCP 配置 JSON"
                } label: {
                    Text("复制 MCP 配置")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                }
                .buttonStyle(.plain)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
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
