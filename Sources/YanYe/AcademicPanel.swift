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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var dark: Bool { colorScheme == .dark }

    private var glossaries: [URL] {
        AcademicSkillManager.discoveredGlossaries(in: model.academicSkillProjectDirectory)
    }

    private var filteredFindings: [AcademicFinding] {
        guard let report = model.academicReport else { return [] }
        let query = uiState.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return report.findings }
        return report.findings.filter { finding in
            finding.message.localizedCaseInsensitiveContains(query) ||
            finding.excerpt.localizedCaseInsensitiveContains(query) ||
            finding.kind.localizedCaseInsensitiveContains(query) ||
            model.academicCheckTitle(finding.check).localizedCaseInsensitiveContains(query) ||
            finding.check.localizedCaseInsensitiveContains(query) ||
            finding.fileName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    skillSection
                    Divider()
                    runnerSection
                    Divider()
                    resultsSection
                }
            }
            .yanyeSoftTopScrollEdge()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            model.refreshSkillInstallStatus()
            model.refreshAcademicReport()
            uiState.cliInstalled = AcademicSkillManager.isCLILinkInstalled()
        }
    }

    private var header: some View {
        PaneHeader(translucent: true) {
            Label("学术检查", systemImage: "checklist")
                .font(.system(.callout, weight: .semibold))
                .fixedSize()
            Spacer(minLength: 4)
            Button("AI 桥接", systemImage: "terminal") { uiState.showingAISetup.toggle() }
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
                .help("AI 桥接与 CLI / MCP 配置")
                .popover(isPresented: $uiState.showingAISetup, arrowEdge: .bottom) { aiSetupPopover }

            Button("关闭学术检查面板", systemImage: "xmark") { model.showingAcademicAudit = false }
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
                .help("关闭学术检查面板")
        }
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
                    Button(model.updatingAcademicSkill ? "正在下载 ScholarWrite…" : "从 Gitee 更新到项目") {
                        Task {
                            do { try await model.updateAcademicSkill() }
                            catch { model.statusMessage = error.localizedDescription }
                        }
                    }
                    .disabled(model.updatingAcademicSkill || model.academicSkillProjectDirectory == nil)
                    Divider()
                    Button("复制内置 Skill 到项目") {
                        model.installAcademicSkill()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                        Text(status.isInstalledInProject ? "更新 Skill" : "引入到项目")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.ink))
                    .fixedSize()
                }
                .controlSize(.small)
                .help("从 Gitee 将 ScholarWrite 更新到主文稿的项目目录")
            }

            if model.academicSkillProjectDirectory == nil {
                Text("保存文稿后可将 Skill 引入工作目录。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func statusBadgeText(_ status: SkillInstallStatus) -> String {
        if status.isInstalledInProject { return "skill/" }
        return ScholarWrite.downloadedDirectory() == nil ? "内置版本" : "本机缓存"
    }

    // MARK: - Section 2: Audit Controls

    @ViewBuilder
    private var runnerSection: some View {
        if let profile = model.academicReviewProfile {
            runnerControls(profile)
        } else if let error = model.academicReviewProfileError {
            Text(error)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
    }

    private func runnerControls(_ profile: AcademicReviewProfile) -> some View {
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
                ForEach(profile.presets) { preset in
                    let active = model.selectedAcademicChecks == preset.checks
                    Button {
                        model.selectedAcademicChecks = preset.checks
                    } label: {
                        Text(preset.title)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color(nsColor: PaperPalette.sidebarHeading) : Color(nsColor: PaperPalette.ink).opacity(0.75))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, minHeight: 27)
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
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help(preset.title)
                }
            }

            DisclosureGroup(
                "自定义检查项（\(model.selectedAcademicChecks.count)/\(profile.checks.count)）",
                isExpanded: $uiState.showingCustomChecks
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(profile.categories) { category in
                        let items = profile.checks.filter { $0.category == category.id }
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(category.title)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 5)
                                ForEach(items) { check in
                                    HStack(spacing: 6) {
                                        Toggle(isOn: Binding(
                                            get: { model.selectedAcademicChecks.contains(check.id) },
                                            set: { on in
                                                if on { model.selectedAcademicChecks.insert(check.id) }
                                                else { model.selectedAcademicChecks.remove(check.id) }
                                            }
                                        )) {
                                            Text(check.title)
                                                .font(.system(size: 11.5))
                                                .lineLimit(2)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .toggleStyle(.checkbox)
                                        .help(check.summary)
                                        Spacer(minLength: 4)
                                        Button {
                                            model.copyAcademicPrompt(for: [check.id])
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
                    }

                    if profile.checks.contains(where: { $0.usesGlossary == true && model.selectedAcademicChecks.contains($0.id) }) {
                        Divider().padding(.vertical, 3)
                        HStack {
                            Text("术语表 JSON")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Menu {
                                Button("自动选择项目词库") { model.academicGlossaryURL = nil }
                                ForEach(glossaries, id: \.self) { url in
                                    Button(model.relativeName(url)) { model.academicGlossaryURL = url }
                                }
                                Divider()
                                Button("选择本地术语表 JSON…") { pickGlossaryFile() }
                            } label: {
                                Text(model.academicGlossary?.lastPathComponent ?? "未找到词库")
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
                    model.copyAcademicPrompt(for: Array(model.selectedAcademicChecks))
                } label: {
                    Label("复制 AI 审阅提示词", systemImage: "doc.on.doc")
                        .lineLimit(1)
                        .fixedSize()
                }
                .yanyeProminentGlassButton()
                .disabled(model.selectedAcademicChecks.isEmpty)

                Menu {
                    ForEach(profile.categories) { category in
                        let items = profile.checks.filter { $0.category == category.id }
                        if !items.isEmpty {
                            Menu(category.title) {
                                ForEach(items) { check in
                                    Button(check.title) {
                                        model.copyAcademicPrompt(for: [check.id])
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "ellipsis")
                        Text("更多")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.ink))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("复制单项审阅提示词")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Section 3: Results

    @ViewBuilder
    private var resultsSection: some View {
        if let error = model.academicReportError {
            Text(error)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
        }
        if let report = model.academicReport {
            let isFiltered = !uiState.filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("\(report.findings.count) 处待复核")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                        .fixedSize()
                        .contentTransition(.numericText())
                    Text("· \(URL(fileURLWithPath: report.targetPath).lastPathComponent)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    if !filteredFindings.isEmpty {
                        let title = isFiltered ? "复制修复提示词 (\(filteredFindings.count))" : "复制修复提示词"
                        let canCopy = model.academicReviewProfile != nil
                        Button {
                            model.copyAcademicFixAllPrompt(for: filteredFindings, isFiltered: isFiltered)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9.5, weight: .medium))
                                Text(title)
                                    .lineLimit(1)
                                    .contentTransition(.opacity)
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(nsColor: PaperPalette.accent))
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canCopy)
                        .accessibilityHint(isFiltered ? "复制筛选结果的提示词，供 AI 修订文稿" : "复制全部结果的提示词，供 AI 修订文稿")
                        .animation(reduceMotion ? nil : .smooth, value: title)
                    }
                }
                .animation(reduceMotion ? nil : .smooth, value: "\(report.findings.count)|\(filteredFindings.count)|\(isFiltered)")

                if !report.reviewedFiles.isEmpty {
                    Text("已审阅 \(report.reviewedFiles.count) 个文件")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                if let notes = report.coverageNotes, !notes.isEmpty {
                    Text("覆盖说明：\(notes)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                if !report.findings.isEmpty {
                    PanelSearchField(prompt: "筛选关键词或检查项", text: $uiState.filterText)
                }

                if filteredFindings.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: report.findings.isEmpty ? "checkmark.circle" : "line.3.horizontal.decrease.circle")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(Color(nsColor: PaperPalette.accent))
                        Text(report.findings.isEmpty ? "没有待处理的问题" : "没有符合筛选条件的条目")
                            .font(.system(size: 12, weight: .medium))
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
        } else {
            VStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass")
                    .font(.system(size: 26, weight: .ultraLight))
                    .foregroundStyle(.secondary)
                Text("交给 AI 审阅原文")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                Text("将提示词交给能读取项目文件的 AI。写入结果文件后，此处会自动更新。")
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
                Text(model.academicCheckTitle(finding.check))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    .lineLimit(2)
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
                .disabled(model.academicReviewProfile == nil)
                .help("复制此条问题的 AI 提示词")
                Button {
                    model.removeAcademicFinding(finding)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("从审阅结果中移除此条")
                .accessibilityLabel("移除此条审阅意见")
            }

            Button {
                _ = model.navigate(to: model.academicFindingFile(finding), line: finding.line ?? 1)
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
                _ = model.navigate(to: model.academicFindingFile(finding), line: finding.line ?? 1)
            }
            Button("复制此条 AI 提示词") {
                model.copyAcademicPrompt(for: finding)
            }
            .disabled(model.academicReviewProfile == nil)
            if model.academicReviewProfile?.checks.contains(where: { $0.id == finding.check }) == true {
                Button("复制「\(model.academicCheckTitle(finding.check))」整类提示词") {
                    model.copyAcademicPrompt(for: [finding.check])
                }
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
                        .fixedSize()
                }
                .yanyeProminentGlassButton()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AcademicSkillManager.mcpConfigJSON(), forType: .string)
                    uiState.bridgeNotice = "已复制 MCP 配置 JSON"
                } label: {
                    Text("复制 MCP 配置").fixedSize()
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
