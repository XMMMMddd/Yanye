import AppKit
import SwiftUI

@MainActor
private final class GitPanelState: ObservableObject {
    @Published var commitMessage = ""
    @Published var createGitignoreOnInit = true
    @Published var showingIdentityPopover = false
    @Published var identityName = ""
    @Published var identityEmail = ""
    @Published var identityGlobal = false
    @Published var showingHistory = true
    @Published var hoveredRowID: String?
    @Published var hoveredCommitID: String?
}

struct GitSidebarView: View {
    @ObservedObject var model: Workspace
    @StateObject private var uiState = GitPanelState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dark: Bool { colorScheme == .dark }

    var body: some View {
        Group {
            if model.gitWorkingDirectory == nil {
                unsavedStateView
            } else if let snapshot = model.gitSnapshot {
                if !snapshot.isGitInstalled {
                    gitUnavailableView
                } else if !snapshot.isRepository {
                    uninitializedView(directory: snapshot.projectDirectory)
                } else {
                    repositoryView(snapshot)
                }
            } else {
                loadingStateView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if model.gitSnapshot == nil, model.gitWorkingDirectory != nil {
                model.refreshGitStatus()
            }
        }
    }

    // MARK: - Empty / Setup States

    private var unsavedStateView: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 24)
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 28, weight: .ultraLight))
                .foregroundStyle(.secondary)
            Text("保存文稿以启用 Git")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
            Text("保存项目后，可在砚页内初始化 Git 仓库、追踪每行修改与提交版本。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button("保存文稿…") {
                _ = model.save()
            }
            .yanyeProminentGlassButton()
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
    }

    private var gitUnavailableView: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 24)
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.orange)
            Text("未检测到 Git 工具")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
            Text("请在终端运行 xcode-select --install 安装命令行工具。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
    }

    private var loadingStateView: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 24)
            ProgressView()
                .controlSize(.small)
            Text("正在读取 Git 状态…")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func uninitializedView(directory: URL) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(nsColor: PaperPalette.accent))
                        Text("初始化 Git 仓库")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    }
                    Text("为「\(directory.lastPathComponent)」开启版本控制，仅追踪 .tex 文稿修改，在行号栏实时高亮新增与修改，并保留每次提交记录。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle(isOn: $uiState.createGitignoreOnInit) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("生成 .gitignore（仅追踪 .tex）")
                            .font(.system(size: 11.5, weight: .medium))
                        Text("忽略除 .tex 以外的编译产物、图片与附属文件")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)

                Button {
                    Task {
                        _ = await model.initializeGitRepository(createGitignore: uiState.createGitignoreOnInit)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.isPerformingGitAction {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 11))
                        }
                        Text("初始化 Git 仓库")
                            .lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .fixedSize()
                }
                .yanyeProminentGlassButton()
                .disabled(model.isPerformingGitAction)
            }
            .padding(12)
            .background(
                Color(nsColor: PaperPalette.floating),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(dark ? 0.10 : 0.07), lineWidth: 0.5)
            )
            .padding(10)
        }
        .yanyeSoftTopScrollEdge()
    }

    // MARK: - Active Repository

    private func repositoryView(_ snapshot: GitSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                branchAndSyncBar(snapshot)
                sectionDivider
                commitComposer(snapshot)
                sectionDivider
                changesSection(snapshot)
                sectionDivider
                historySection(snapshot)
            }
            .padding(.bottom, 12)
        }
        .yanyeSoftTopScrollEdge()
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(dark ? 0.09 : 0.07))
            .frame(height: 0.5)
    }

    private func branchAndSyncBar(_ snapshot: GitSnapshot) -> some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(model.gitBranches) { branch in
                    Button {
                        guard !branch.isCurrent else { return }
                        Task { _ = await model.switchGitBranch(branch.name) }
                    } label: {
                        HStack {
                            Text(branch.name)
                            if branch.isCurrent {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if !model.gitBranches.isEmpty {
                    Divider()
                }
                Button("新建分支…") {
                    model.promptCreateGitBranch()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    Text(snapshot.branch ?? "main")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 92)
                        .contentTransition(.opacity)
                    if snapshot.ahead > 0 || snapshot.behind > 0 {
                        Text(syncBadgeText(ahead: snapshot.ahead, behind: snapshot.behind))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize()
                            .contentTransition(.numericText())
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .yanyeGlassSurface(in: Capsule(), interactive: true)
            .help("当前分支：\(snapshot.branch ?? "main")。切换或新建 Git 分支。")

            Spacer(minLength: 4)

            Button {
                model.refreshGitStatus()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(model.isRefreshingGit)
            .help("刷新 Git 状态")

            Menu {
                if snapshot.hasRemote {
                    Button("拉取（Pull）") {
                        Task { await model.pullGitChanges() }
                    }
                    Button("推送（Push）") {
                        Task { await model.pushGitChanges() }
                    }
                    Divider()
                }
                Button("编辑 .gitignore") {
                    model.openGitignore()
                }
                Button("设置作者姓名与邮箱…") {
                    prepareIdentityEditor(snapshot.identity)
                    uiState.showingIdentityPopover = true
                }
                if let root = snapshot.repositoryRoot {
                    Divider()
                    Button("在 Finder 中显示仓库") {
                        model.revealInFinder(root)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多 Git 操作")
            .popover(isPresented: $uiState.showingIdentityPopover, arrowEdge: .bottom) {
                identityPopover(snapshot)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .animation(reduceMotion ? nil : .smooth, value: "\(snapshot.branch ?? "")|\(snapshot.ahead)|\(snapshot.behind)")
    }

    private func syncBadgeText(ahead: Int, behind: Int) -> String {
        var parts: [String] = []
        if ahead > 0 { parts.append("↑\(ahead)") }
        if behind > 0 { parts.append("↓\(behind)") }
        return parts.joined(separator: " ")
    }

    private func commitComposer(_ snapshot: GitSnapshot) -> some View {
        let trimmed = uiState.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let stagedCount = snapshot.stagedFiles.count
        let unstagedCount = snapshot.unstagedFiles.count
        let canCommit = !trimmed.isEmpty && (stagedCount > 0 || unstagedCount > 0) && !model.isPerformingGitAction

        return VStack(alignment: .leading, spacing: 8) {
            if !snapshot.identity.isComplete {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text("提交前需配置作者信息")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("设置") {
                        prepareIdentityEditor(snapshot.identity)
                        uiState.showingIdentityPopover = true
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(dark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 6))
            }

            TextField("提交说明（例如：补充实验结果分析）", text: $uiState.commitMessage, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .lineLimit(1...5)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    Color(nsColor: PaperPalette.floating),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(dark ? 0.12 : 0.10), lineWidth: 0.5)
                )

            Button {
                submitCommit(snapshot)
            } label: {
                HStack(spacing: 6) {
                    if model.isPerformingGitAction {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 11))
                    }
                    Text(commitButtonTitle(stagedCount: stagedCount, unstagedCount: unstagedCount))
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                .font(.system(size: 11.5, weight: .semibold))
                    .fixedSize()
            }
            .yanyeProminentGlassButton()
            .disabled(!canCommit)
            .animation(reduceMotion ? nil : .smooth, value: commitButtonTitle(stagedCount: stagedCount, unstagedCount: unstagedCount))
            .keyboardShortcut(.return, modifiers: .command)
            .help("提交更改（⌘↩）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func commitButtonTitle(stagedCount: Int, unstagedCount: Int) -> String {
        if stagedCount > 0 {
            return "提交已暂存 (\(stagedCount))"
        }
        if unstagedCount > 0 {
            return "暂存全部并提交 (\(unstagedCount))"
        }
        return "提交"
    }

    private func submitCommit(_ snapshot: GitSnapshot) {
        if !snapshot.identity.isComplete {
            prepareIdentityEditor(snapshot.identity)
            uiState.showingIdentityPopover = true
            return
        }
        let message = uiState.commitMessage
        Task {
            if await model.commitGitChanges(message: message, stageAllIfEmpty: true) {
                uiState.commitMessage = ""
            }
        }
    }

    // MARK: - Staged & Unstaged Changes

    @ViewBuilder
    private func changesSection(_ snapshot: GitSnapshot) -> some View {
        if snapshot.stagedFiles.isEmpty && snapshot.unstagedFiles.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                Text("工作区干净")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                Text("当前没有未提交的修改。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 12)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if !snapshot.stagedFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        sectionHeader(
                            title: "已暂存的更改",
                            count: snapshot.stagedFiles.count,
                            actionSymbol: "minus.circle",
                            actionHelp: "全部取消暂存"
                        ) {
                            Task { await model.unstageAllGitFiles() }
                        }
                        ForEach(snapshot.stagedFiles) { file in
                            changedFileRow(file)
                        }
                    }
                }

                if !snapshot.unstagedFiles.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        sectionHeader(
                            title: "更改",
                            count: snapshot.unstagedFiles.count,
                            actionSymbol: "plus.circle",
                            actionHelp: "全部暂存"
                        ) {
                            Task { await model.stageAllGitFiles() }
                        }
                        ForEach(snapshot.unstagedFiles) { file in
                            changedFileRow(file)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
        }
    }

    private func sectionHeader(title: String, count: Int, actionSymbol: String, actionHelp: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(dark ? 0.10 : 0.07), in: Capsule())
                .contentTransition(.numericText())
            Spacer()
            Button(action: action) {
                Image(systemName: actionSymbol)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(actionHelp)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 2)
    }

    private func changedFileRow(_ file: GitChangedFile) -> some View {
        let hovered = uiState.hoveredRowID == file.id
        let selected = model.gitDiffPresentation?.id == file.id
        return HStack(spacing: 6) {
            Button {
                model.showGitDiff(for: file)
            } label: {
                HStack(spacing: 6) {
                    Text(file.status.shortCode)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(gitStatusColor(file.status))
                        .frame(width: 14)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.fileName)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(nsColor: PaperPalette.ink))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !file.directoryPath.isEmpty {
                            Text(file.directoryPath)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if hovered {
                HStack(spacing: 2) {
                    if !file.isStaged {
                        Button {
                            model.promptDiscardGitFile(file)
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .help(file.status == .untracked ? "移到废纸篓" : "放弃更改")
                    }

                    Button {
                        Task {
                            if file.isStaged {
                                await model.unstageGitFile(file)
                            } else {
                                await model.stageGitFile(file)
                            }
                        }
                    } label: {
                        Image(systemName: file.isStaged ? "minus.circle" : "plus.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(file.isStaged ? "取消暂存" : "暂存")
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .background(
            (selected || hovered) ? Color(nsColor: PaperPalette.activeRow) : .clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .onHover { inside in
            uiState.hoveredRowID = inside ? file.id : (uiState.hoveredRowID == file.id ? nil : uiState.hoveredRowID)
        }
        .help("\(file.path) · \(file.status.label)")
        .contextMenu {
            Button("查看差异") {
                model.showGitDiff(for: file)
            }
            if file.status != .deleted {
                Button("在编辑器中打开") {
                    if model.openBuffer(file.url) {
                        model.window?.makeFirstResponder(model.editor)
                    }
                }
            }
            Divider()
            if file.isStaged {
                Button("取消暂存") {
                    Task { await model.unstageGitFile(file) }
                }
            } else {
                Button("暂存") {
                    Task { await model.stageGitFile(file) }
                }
                if file.status == .untracked {
                    Button("添加到 .gitignore") {
                        Task { await model.addToGitignore(file) }
                    }
                }
                Button(file.status == .untracked ? "移到废纸篓…" : "放弃更改…", role: .destructive) {
                    model.promptDiscardGitFile(file)
                }
            }
            Divider()
            Button("复制相对路径") {
                model.copyRelativePath(file.url)
            }
            if FileManager.default.fileExists(atPath: file.url.path) {
                Button("在 Finder 中显示") {
                    model.revealInFinder(file.url)
                }
            }
        }
    }

    // MARK: - Commit History

    private func historySection(_ snapshot: GitSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DisclosureGroup(isExpanded: $uiState.showingHistory) {
                if snapshot.recentCommits.isEmpty {
                    Text("尚未创建任何提交。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(snapshot.recentCommits) { commit in
                            commitRow(commit)
                        }
                    }
                    .padding(.top, 4)
                }
            } label: {
                HStack(spacing: 6) {
                    Text("提交历史")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if !snapshot.recentCommits.isEmpty {
                        Text("\(snapshot.recentCommits.count)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(dark ? 0.10 : 0.07), in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func commitRow(_ commit: GitCommit) -> some View {
        let hovered = uiState.hoveredCommitID == commit.id
        let selected = model.gitDiffPresentation?.id == commit.id
        return Button {
            model.showGitCommitDiff(for: commit)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(commit.subject)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 5) {
                    Text(commit.shortHash)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    Text("· \(commit.author)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(commit.relativeDate)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (selected || hovered) ? Color(nsColor: PaperPalette.activeRow) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            uiState.hoveredCommitID = inside ? commit.id : (uiState.hoveredCommitID == commit.id ? nil : uiState.hoveredCommitID)
        }
        .contextMenu {
            Button("查看提交详情与差异") {
                model.showGitCommitDiff(for: commit)
            }
            Button("复制 Commit Hash") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commit.id, forType: .string)
                model.statusMessage = "已复制 Commit Hash（\(commit.shortHash)）"
            }
        }
    }

    // MARK: - Identity Popover

    private func prepareIdentityEditor(_ identity: GitIdentity) {
        uiState.identityName = identity.name
        uiState.identityEmail = identity.email
    }

    private func identityPopover(_ snapshot: GitSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Git 作者信息")
                .font(.system(size: 12.5, weight: .semibold))
            Text("用于标识你的提交记录（user.name 与 user.email）。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            TextField("姓名（例如：Zhang San）", text: $uiState.identityName)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

            TextField("邮箱（例如：zhangsan@example.com）", text: $uiState.identityEmail)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

            Toggle("设为全局默认（所有 Git 仓库生效）", isOn: $uiState.identityGlobal)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))

            HStack {
                Spacer()
                Button("取消") {
                    uiState.showingIdentityPopover = false
                }
                .controlSize(.small)
                Button("保存") {
                    let name = uiState.identityName
                    let email = uiState.identityEmail
                    let global = uiState.identityGlobal
                    Task {
                        if await model.setGitIdentity(name: name, email: email, global: global) {
                            uiState.showingIdentityPopover = false
                        }
                    }
                }
                .yanyeProminentGlassButton()
                .controlSize(.small)
                .disabled(
                    uiState.identityName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    uiState.identityEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    snapshot.isGitInstalled == false
                )
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func gitStatusColor(_ status: GitFileStatus) -> Color {
        switch status {
        case .modified: Color(nsColor: PaperPalette.accent)
        case .added, .untracked: Color(nsColor: PaperPalette.mathDelimiter)
        case .deleted: Color.red
        case .renamed, .copied: Color.orange
        case .conflicted: Color.red
        }
    }
}

@MainActor
private final class GitSideBySideDiffState: ObservableObject {
    @Published var onlyChanges = false
    @Published var currentHunkIndex = 0
}

struct GitSideBySideDiffView: View {
    @ObservedObject var model: Workspace
    let presentation: GitDiffPresentation
    @StateObject private var uiState = GitSideBySideDiffState()
    @ObservedObject private var typography = SourceTypography.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dark: Bool { colorScheme == .dark }

    private var codeFontSize: CGFloat {
        CGFloat(min(max(typography.size, 11), 18))
    }

    private var codeFont: NSFont {
        SourceTypography.font(named: typography.fontName, size: codeFontSize)
    }

    private var displayItems: [GitSideBySideDiff.DisplayItem] {
        if uiState.onlyChanges {
            return presentation.sideBySide.compactItems(contextLines: 3)
        }
        return presentation.sideBySide.rows.map(GitSideBySideDiff.DisplayItem.row)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            columnHeaders
            Divider()
            contentBody
        }
        .background(Color(nsColor: PaperPalette.source))
    }

    private var headerBar: some View {
        VStack(spacing: 0) {
            PaneHeader {
                Image(systemName: isCommit ? "clock.arrow.circlepath" : "doc.text")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))

                Text(presentation.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(presentation.badge)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: PaperPalette.accent).opacity(dark ? 0.18 : 0.12), in: Capsule())

                if presentation.sideBySide.hasChanges {
                    HStack(spacing: 4) {
                        if presentation.sideBySide.addedCount > 0 {
                            Text("+\(presentation.sideBySide.addedCount)")
                                .foregroundStyle(Color(nsColor: PaperPalette.mathDelimiter))
                                .monospacedDigit()
                        }
                        if presentation.sideBySide.removedCount > 0 {
                            Text("-\(presentation.sideBySide.removedCount)")
                                .foregroundStyle(Color(nsColor: PaperPalette.mathCommand))
                                .monospacedDigit()
                        }
                    }
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .fixedSize()
                }

                Spacer(minLength: 4)
                Button("返回源稿", systemImage: "xmark") { model.dismissGitDiff() }
                    .labelStyle(.iconOnly)
                    .frame(width: 28, height: 28)
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("返回源稿（Esc）")
            }
            HStack(spacing: 8) {
                LiquidGlassContainerView(spacing: 4) {
                    HStack(spacing: 8) {
                        if isCommit && presentation.commitFiles.count > 1 { commitFilePicker }
                        if !presentation.sideBySide.hunkStartRowIDs.isEmpty { modeSegmentedPill }
                    }
                }
                Spacer(minLength: 4)
                actionMenu
            }
            .font(.system(.caption, weight: .medium))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            Divider()
        }
        .background(Color(nsColor: PaperPalette.chrome))
        .animation(reduceMotion ? nil : .smooth, value: "\(presentation.id)|\(presentation.selectedCommitFileIndex)|\(uiState.onlyChanges)")
    }

    private var isCommit: Bool {
        if case .commit = presentation.source { return true }
        return false
    }

    @ViewBuilder
    private var commitFilePicker: some View {
        let current = presentation.commitFiles[presentation.selectedCommitFileIndex]
        Menu {
            ForEach(Array(presentation.commitFiles.enumerated()), id: \.element.id) { index, file in
                Button {
                    model.selectCommitDiffFile(at: index)
                } label: {
                    HStack {
                        Text("\(file.status.shortCode)  \(file.path)")
                        if index == presentation.selectedCommitFileIndex {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 100)
                if presentation.commitFiles.count > 1 {
                    Text("\(presentation.selectedCommitFileIndex + 1)/\(presentation.commitFiles.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .medium))
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .yanyeGlassSurface(in: Capsule(), interactive: true)
        .help("切换此提交中的文件")
    }

    private var modeSegmentedPill: some View {
        HStack(spacing: 2) {
            modeButton("全文", active: !uiState.onlyChanges) {
                uiState.onlyChanges = false
            }
            modeButton("仅变更", active: uiState.onlyChanges) {
                uiState.onlyChanges = true
            }
        }
        .padding(3)
        .fixedSize()
        .yanyeGlassSurface(in: Capsule())
    }

    private func modeButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth) {
                action()
            }
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color(nsColor: PaperPalette.sidebarHeading) : .secondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(
                    active ? Color(nsColor: PaperPalette.accent).opacity(dark ? 0.26 : 0.16) : .clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var actionMenu: some View {
        Menu {
            switch presentation.source {
            case .workingFile(let file):
                if file.status != .deleted {
                    Button("打开源稿", systemImage: "doc.text") {
                        if model.openBuffer(file.url) { model.window?.makeFirstResponder(model.editor) }
                    }
                }
                if file.isStaged {
                    Button("取消暂存", systemImage: "minus.circle") {
                        Task {
                            await model.unstageGitFile(file)
                            model.dismissGitDiff()
                        }
                    }
                } else {
                    Button("暂存", systemImage: "plus.circle") {
                        Task {
                            await model.stageGitFile(file)
                            model.dismissGitDiff()
                        }
                    }
                    Button(file.status == .untracked ? "移到废纸篓" : "放弃更改", role: .destructive) {
                        model.promptDiscardGitFile(file)
                    }
                }
            case .commit(let commit):
                Button("复制 Hash", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(commit.id, forType: .string)
                    model.statusMessage = "已复制 Commit Hash（\(commit.shortHash)）"
                }
            }
        } label: {
            Label("差异操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("差异操作")
    }

    private var columnHeaders: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(presentation.oldTitle)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("修改前")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle()
                .fill(Color.primary.opacity(dark ? 0.12 : 0.09))
                .frame(width: 0.5)

            HStack(spacing: 6) {
                Text(presentation.newTitle)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    .lineLimit(1)
                Spacer()
                Text("修改后")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 25)
        .background(Color(nsColor: PaperPalette.chrome).opacity(0.65))
    }

    @ViewBuilder
    private var contentBody: some View {
        if let note = presentation.note {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 28, weight: .ultraLight))
                    .foregroundStyle(.secondary)
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if presentation.sideBySide.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 26, weight: .ultraLight))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                Text("文件内容完全一致，暂无差异")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(displayItems) { item in
                                switch item {
                                case .row(let row):
                                    sideBySideRow(row)
                                        .id("r-\(row.id)")
                                case .collapsed(_, let lineCount):
                                    collapsedSeparator(lineCount: lineCount)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .textSelection(.enabled)

                    if presentation.sideBySide.hunkStartRowIDs.count > 0 {
                        hunkNavigatorPill(proxy: proxy)
                            .padding(14)
                    }
                }
                .task(id: "\(presentation.id)|\(presentation.selectedCommitFileIndex)") {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    uiState.currentHunkIndex = 0
                    if let firstRowID = presentation.sideBySide.hunkStartRowIDs.first {
                        proxy.scrollTo("r-\(firstRowID)", anchor: .center)
                    }
                }
            }
        }
    }

    private func hunkNavigatorPill(proxy: ScrollViewProxy) -> some View {
        let total = presentation.sideBySide.hunkStartRowIDs.count
        return HStack(spacing: 6) {
            Button {
                jumpToHunk((uiState.currentHunkIndex - 1 + total) % total, proxy: proxy)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("上一处修改")

            Text("第 \(min(uiState.currentHunkIndex + 1, total)) / \(total) 处修改")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .fixedSize()
                .contentTransition(.numericText())

            Button {
                jumpToHunk((uiState.currentHunkIndex + 1) % total, proxy: proxy)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("下一处修改")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .fixedSize()
        .yanyeGlassSurface(in: Capsule())
        .animation(reduceMotion ? nil : .smooth, value: uiState.currentHunkIndex)
    }

    private func jumpToHunk(_ index: Int, proxy: ScrollViewProxy) {
        let hunks = presentation.sideBySide.hunkStartRowIDs
        guard hunks.indices.contains(index) else { return }
        let targetID = "r-\(hunks[index])"
        withAnimation(reduceMotion ? nil : .smooth) {
            uiState.currentHunkIndex = index
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    private func collapsedSeparator(lineCount: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth) {
                uiState.onlyChanges = false
            }
        } label: {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(Color.primary.opacity(dark ? 0.10 : 0.08))
                    .frame(height: 0.5)
                Text("展开中间未修改的 \(lineCount) 行")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Rectangle()
                    .fill(Color.primary.opacity(dark ? 0.10 : 0.08))
                    .frame(height: 0.5)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(dark ? 0.03 : 0.02))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sideBySideRow(_ row: GitSideBySideDiff.Row) -> some View {
        HStack(alignment: .top, spacing: 0) {
            sideHalf(
                lineNumber: row.leftLineNumber,
                text: row.leftText,
                kind: row.leftKind,
                highlightRange: row.leftHighlightRange
            )
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Color.clear.frame(width: 0.5)

            sideHalf(
                lineNumber: row.rightLineNumber,
                text: row.rightText,
                kind: row.rightKind,
                highlightRange: row.rightHighlightRange
            )
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background {
            HStack(spacing: 0) {
                sideBackground(for: row.leftKind)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle()
                    .fill(Color.primary.opacity(dark ? 0.12 : 0.09))
                    .frame(width: 0.5)
                sideBackground(for: row.rightKind)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func sideHalf(lineNumber: Int?, text: String, kind: GitSideBySideDiff.SideKind, highlightRange: NSRange?) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(lineNumber.map(String.init) ?? "")
                .font(.system(size: max(9.5, codeFontSize * 0.72), design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(gutterNumberColor(for: kind))
                .frame(width: 40, alignment: .trailing)
                .padding(.trailing, 8)
                .padding(.vertical, 2.5)

            Text(markerSymbol(for: kind))
                .font(.system(size: max(10, codeFontSize * 0.8), weight: .semibold, design: .monospaced))
                .foregroundStyle(markerColor(for: kind))
                .frame(width: 14, alignment: .center)
                .padding(.vertical, 2)

            Text(attributedCode(text: text, kind: kind, highlightRange: highlightRange))
                .font(Font(codeFont))
                .foregroundStyle(kind == .empty ? Color.secondary.opacity(0.5) : Color(nsColor: PaperPalette.ink))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
                .padding(.trailing, 10)
        }
    }

    private func attributedCode(text: String, kind: GitSideBySideDiff.SideKind, highlightRange: NSRange?) -> AttributedString {
        let display = text.isEmpty ? " " : text
        var attributed = AttributedString(display)
        guard let highlightRange,
              let swiftRange = Range(highlightRange, in: text),
              let attrRange = Range(swiftRange, in: attributed) else {
            return attributed
        }
        switch kind {
        case .removed:
            attributed[attrRange].backgroundColor = Color.red.opacity(dark ? 0.34 : 0.22)
        case .added:
            attributed[attrRange].backgroundColor = Color.green.opacity(dark ? 0.30 : 0.22)
        case .unchanged, .empty:
            break
        }
        return attributed
    }

    private func markerSymbol(for kind: GitSideBySideDiff.SideKind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "-"
        case .unchanged, .empty: " "
        }
    }

    private func markerColor(for kind: GitSideBySideDiff.SideKind) -> Color {
        switch kind {
        case .added: Color(nsColor: PaperPalette.mathDelimiter)
        case .removed: Color(nsColor: PaperPalette.mathCommand)
        case .unchanged, .empty: .clear
        }
    }

    private func gutterNumberColor(for kind: GitSideBySideDiff.SideKind) -> Color {
        switch kind {
        case .added: Color(nsColor: PaperPalette.mathDelimiter).opacity(0.85)
        case .removed: Color(nsColor: PaperPalette.mathCommand).opacity(0.85)
        case .unchanged, .empty: Color(nsColor: PaperPalette.comment).opacity(0.75)
        }
    }

    private func sideBackground(for kind: GitSideBySideDiff.SideKind) -> Color {
        switch kind {
        case .added:
            Color.green.opacity(dark ? 0.12 : 0.085)
        case .removed:
            Color.red.opacity(dark ? 0.12 : 0.08)
        case .empty:
            Color.primary.opacity(dark ? 0.03 : 0.025)
        case .unchanged:
            .clear
        }
    }
}
