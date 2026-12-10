import AppKit
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var model: Workspace
    @ObservedObject private var typography = SourceTypography.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func minimumWidth(outline: Bool, preview: Bool, audit: Bool, showingDiff: Bool) -> CGFloat {
        var width = WorkspacePaneController.Pane.source.minimumWidth
        if outline { width += WorkspacePaneController.Pane.sidebar.minimumWidth + 1 }
        if preview && !showingDiff { width += WorkspacePaneController.Pane.paper.minimumWidth + 1 }
        if audit { width += WorkspacePaneController.Pane.audit.minimumWidth + 1 }
        return max(840, width)
    }

    var body: some View {
        WorkspaceSplit(model: model)
            .tint(Color(nsColor: PaperPalette.accent))
            .sheet(isPresented: $model.showingLog) { logSheet }
    }

    fileprivate var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader(translucent: true) {
                SidebarHeaderControls(
                    navigation: $model.navigation,
                    showsOutlineActions: model.navigation == .outline && model.manuscript.outline.rows.contains(where: \.hasChildren),
                    gitChangeCount: model.gitSnapshot?.totalChangeCount ?? 0,
                    onExpandAll: { animateOutline { model.setOutlineCollapsed(false) } },
                    onCollapseAll: { animateOutline { model.setOutlineCollapsed(true) } }
                )
            }
            .animation(reduceMotion ? nil : .smooth, value: model.navigation)
            .animation(reduceMotion ? nil : .smooth, value: model.gitSnapshot?.totalChangeCount ?? 0)

            switch model.navigation {
            case .outline:
                let outline = model.manuscript.outline
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        let collapsed = model.collapsedOutline
                        let current = outline.rows.lastIndex { $0.heading.offset <= model.selection.location }
                        ForEach(outline.visibleRows(collapsed: collapsed)) { row in
                            outlineRow(row, collapsed: collapsed.contains(row.id), current: current)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                }
                .overlay {
                    if outline.rows.isEmpty {
                        ContentUnavailableView("当前文件还没有章节", systemImage: "list.bullet.indent")
                    }
                }
                .yanyeSoftTopScrollEdge()
            case .files:
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if model.files.isEmpty && model.projectDirectory == nil {
                            navigationRow(model.fileName, icon: "doc.text", selected: true) {
                                model.window?.makeFirstResponder(model.editor)
                            }
                            .contextMenu { untitledFileContextMenu }
                        } else {
                            let rows = model.projectFileTree?.visibleRows(expanded: model.expandedProjectFolders) ?? []
                            ForEach(rows) { row in
                                projectFileRow(row)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .contextMenu { emptyFilesContextMenu }
                .yanyeSoftTopScrollEdge()
            case .git:
                GitSidebarView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityLabel("文稿导航")
    }

    private func outlineRow(_ row: ManuscriptOutline.Row, collapsed: Bool, current: Int?) -> some View {
        let selected = current.map { $0 == row.index || (collapsed && ($0 > row.index && $0 < row.end)) } ?? false
        let topLevel = row.depth == 0
        let accent = Color(nsColor: PaperPalette.accent)
        return HStack(spacing: 1) {
            if row.hasChildren {
                Button {
                    animateOutline { model.toggleOutlineBranch(row.id) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .foregroundStyle(selected ? accent : Color(nsColor: PaperPalette.comment))
                        .frame(width: 21, height: 25)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed ? "展开 \(row.heading.title)" : "折叠 \(row.heading.title)")
                .help(collapsed ? "展开子章节" : "折叠子章节")
            } else if !topLevel {
                Circle()
                    .fill(Color(nsColor: PaperPalette.comment).opacity(0.65))
                    .frame(width: 3, height: 3)
                    .frame(width: 21)
                    .accessibilityHidden(true)
            } else {
                Spacer(minLength: 0).frame(width: 21)
            }
            Button {
                model.navigate(to: row.heading)
            } label: {
                Text(row.heading.title)
                    .font(.system(size: topLevel ? 13 : 12, weight: topLevel || selected ? .semibold : .regular))
                    .foregroundStyle(selected ? accent : Color(nsColor: topLevel ? PaperPalette.sidebarHeading : PaperPalette.ink))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: topLevel ? 27 : 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(row.heading.title)
        }
        .padding(.leading, 3 + CGFloat(min(row.depth, 4)) * 12)
        .padding(.trailing, 6)
        .background(selected ? Color(nsColor: PaperPalette.activeRow) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.top, topLevel && row.index > 0 ? 6 : 0)
    }

    private func animateOutline(_ update: () -> Void) {
        withAnimation(reduceMotion ? nil : .smooth, update)
    }

    @ViewBuilder
    private func projectFileRow(_ row: ProjectFileTree.Row) -> some View {
        let url = row.entry.url
        let title = url.lastPathComponent
        if row.entry.isDirectory {
            let expanded = model.expandedProjectFolders.contains(url)
            let hasChanges = model.gitSnapshot?.directoryHasChanges(url) == true
            navigationRow(title, icon: expanded ? "folder.fill" : "folder", selected: false,
                          depth: row.depth, expanded: expanded, path: model.relativeName(url),
                          directoryHasChanges: hasChanges) {
                model.toggleProjectFolder(url)
            }
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .contextMenu {
                Button("新建文件…") { model.promptCreateFile(in: url) }
                Button("在 Finder 中显示") { model.revealInFinder(url) }
                Button("刷新文件列表") { model.refreshProjectFiles() }
            }
        } else {
            let isEditable = Workspace.isEditableSource(url)
            let sourceIcon = url.pathExtension.lowercased() == "bib" ? "books.vertical" : "doc.text"
            let gitStatus = model.gitSnapshot?.status(for: url)
            navigationRow(title, icon: isEditable ? sourceIcon : "doc",
                          selected: url == model.active, depth: row.depth, path: model.relativeName(url),
                          isUnavailable: !isEditable, gitStatus: gitStatus) {
                if model.openBuffer(url) { model.window?.makeFirstResponder(model.editor) }
            }
            .accessibilityValue(isEditable ? "可在砚页中打开" : "砚页不支持打开此文件类型")
            .contextMenu { fileContextMenu(for: url, isEditable: isEditable) }
        }
    }

    private func navigationRow(_ title: String, icon: String, selected: Bool, depth: Int = 0,
                               expanded: Bool? = nil, path: String? = nil, isUnavailable: Bool = false,
                               gitStatus: GitFileStatus? = nil, directoryHasChanges: Bool = false,
                               action: @escaping () -> Void) -> some View {
        let iconColor = expanded == nil
            ? Color(nsColor: isUnavailable ? PaperPalette.comment : PaperPalette.accent)
            : .secondary
        let titleColor = isUnavailable ? Color(nsColor: PaperPalette.comment) : .primary
        let help = path ?? title
        return Button(action: action) {
            HStack(spacing: 8) {
                if let expanded {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 9)
                        .accessibilityHidden(true)
                } else {
                    Spacer(minLength: 0).frame(width: 9)
                }
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 13)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.vertical, 3)
                Spacer(minLength: 4)
                if let gitStatus {
                    Text(gitStatus.shortCode)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(fileRowGitColor(gitStatus))
                        .fixedSize()
                } else if directoryHasChanges {
                    Circle()
                        .fill(Color(nsColor: PaperPalette.accent).opacity(0.75))
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.leading, 9 + CGFloat(min(depth, 7)) * 12)
            .padding(.trailing, 7)
            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
            .background(selected ? Color(nsColor: PaperPalette.activeRow) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(isUnavailable ? "\(help)\n砚页不支持打开此文件类型" : help)
    }

    private func fileRowGitColor(_ status: GitFileStatus) -> Color {
        switch status {
        case .modified: Color(nsColor: PaperPalette.accent)
        case .added, .untracked: Color(nsColor: PaperPalette.mathDelimiter)
        case .deleted, .conflicted: Color.red
        case .renamed, .copied: Color.orange
        }
    }

    @ViewBuilder
    private func fileContextMenu(for url: URL, isEditable: Bool) -> some View {
        if isEditable {
            Button("打开") {
                if model.openBuffer(url) { model.window?.makeFirstResponder(model.editor) }
            }
            if model.project == nil {
                Button("在新窗口中打开") { model.openInNewWindow(url) }
            }
        }
        Button("在 Finder 中显示") {
            model.revealInFinder(url)
        }
        Divider()
        Button("新建文件…") {
            model.promptCreateFile(in: url.deletingLastPathComponent())
        }
        if url.pathExtension.lowercased() == "tex" {
            Button("排版此文稿") {
                model.compileFile(url)
            }
        }
        Divider()
        Button("复制路径") {
            model.copyPath(url)
        }
        Button("复制相对路径") {
            model.copyRelativePath(url)
        }
        Divider()
        Button("重命名…") {
            model.promptRenameFile(url)
        }
        Button("移到废纸篓", role: .destructive) {
            model.promptTrashFile(url)
        }
        Divider()
        Button("刷新文件列表") {
            model.refreshProjectFiles()
        }
    }

    @ViewBuilder
    private var emptyFilesContextMenu: some View {
        if model.projectDirectory != nil {
            Button("新建文件…") {
                model.promptCreateFile()
            }
            Button("在 Finder 中打开文件夹") {
                model.revealProjectFolderInFinder()
            }
            Divider()
            Button("刷新文件列表") {
                model.refreshProjectFiles()
            }
        } else {
            Button("保存文稿…") {
                _ = model.save()
            }
        }
    }

    @ViewBuilder
    private var untitledFileContextMenu: some View {
        Button("保存文稿…") {
            _ = model.save()
        }
    }

    fileprivate var source: some View {
        let feedback = model.chordHint ?? model.statusMessage
        return VStack(spacing: 0) {
            PaneHeader {
                Image(systemName: "doc.text")
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    .accessibilityHidden(true)
                Text(model.fileName)
                    .font(.system(.callout, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel("源稿：\(model.fileName)")
                    .help(model.fileName)
                if model.isDirty {
                    Circle()
                        .fill(Color(nsColor: PaperPalette.accent))
                        .frame(width: 5, height: 5)
                        .accessibilityLabel("有未保存的修改")
                }
                Spacer(minLength: 4)
                SourceFontMenu()
            }
            .animation(
                reduceMotion ? nil : .smooth,
                value: "\(typography.fontName)|\(typography.size)|\(typography.isJustified)"
            )
            SourceEditor(model: model)
            PaneStatusBar {
                sourceStatus
                AIWritingStatusMenu(controller: model.aiWriting)
                if let diagnostic = model.buildDiagnostic, feedback == nil {
                    let location = diagnostic.file.map { "\($0.lastPathComponent) · " } ?? ""
                    Button {
                        model.jumpToError()
                    } label: {
                        Text("\(location)第 \(diagnostic.line) 行 · \(diagnostic.message)").lineLimit(1)
                    }
                    .foregroundStyle(.red)
                    .help(diagnostic.message)
                    .accessibilityLabel("跳到编译错误，\(location)第 \(diagnostic.line) 行，\(diagnostic.message)")
                } else {
                    Text(feedback ?? model.buildState.title)
                        .foregroundStyle(model.chordHint == nil ? Color.secondary : Color(nsColor: PaperPalette.accent))
                        .lineLimit(1)
                        .help(feedback ?? model.buildState.title)
                        .contentTransition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth, value: feedback)
            .animation(reduceMotion ? nil : .smooth, value: model.syntaxIssues.isEmpty)
            .animation(reduceMotion ? nil : .smooth, value: model.buildState)
        }
        .background(Color(nsColor: PaperPalette.source))
    }

    fileprivate var paper: some View {
        VStack(spacing: 0) {
            PaneHeader {
                Label("PDF 预览", systemImage: "doc.richtext")
                    .font(.system(.callout, weight: .semibold))
                    .fixedSize()
                    .help("双击 PDF 正文跳转到源稿")
                Spacer(minLength: 4)
                if model.buildState == .running && model.pdfData != nil {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("正在排版")
                        .help("正在排版…")
                }
                if model.pageCount > 0 {
                    PDFNavigationControls(model: model)
                }
            }
            .animation(reduceMotion ? nil : .smooth, value: model.pdfViewport)
            .animation(reduceMotion ? nil : .smooth, value: model.buildState)

            ZStack {
                PDFPaper(model: model)
                if model.pdfData == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: 32, weight: .ultraLight))
                            .foregroundStyle(.secondary)
                        Text(model.buildState == .running ? "正在生成 PDF…" : "排版后可预览 PDF")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if model.buildState == .running {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("排版") { model.compile() }
                                .yanyeProminentGlassButton()
                        }
                    }
                    .padding()
                }
            }
            if model.pdfData != nil {
                pdfStatisticsBar
            }
        }
        .background(Color(nsColor: PaperPalette.desk))
    }

    private var pdfStatisticsBar: some View {
        let summary: String
        switch model.pdfTextStatistics {
        case nil:
            summary = "正在统计字数…"
        case .unavailable:
            summary = "无法提取文字"
        case let .counted(words, hanCharacters):
            var counts: [String] = []
            if words > 0 || hanCharacters == 0 { counts.append("\(words.formatted()) 词") }
            if hanCharacters > 0 { counts.append("\(hanCharacters.formatted()) 汉字") }
            summary = counts.joined(separator: " · ")
        }
        return PaneStatusBar {
            Text("PDF 字数")
                .foregroundStyle(.secondary)
            Text(summary)
                .monospacedDigit()
                .lineLimit(1)
                .help("统计整份 PDF 可提取的文字，包含标题、摘要、参考文献和图表文字。汉字逐字统计，其他文字按词统计，纯数字和标点不计。")
            Spacer(minLength: 0)
            if model.syncDocument == nil {
                Button("排版以启用定位") { model.compile() }
                    .fixedSize()
                    .disabled(model.buildState == .running)
                    .help("当前 PDF 缺少匹配的 SyncTeX 文件")
            }
        }
    }

    private var sourceStatus: some View {
        HStack(spacing: 8) {
            if !model.syntaxIssues.isEmpty {
                Button {
                    model.locateSyntaxIssue()
                } label: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                .help("\(model.syntaxIssues.count) 条语法提示")
                .accessibilityLabel("跳到下一处语法提示")
            }
            Menu {
                if let duration = model.buildDuration {
                    Text("\(model.buildState.title) · \(duration.formatted(.number.precision(.fractionLength(1)))) 秒")
                } else {
                    Text(model.buildState.title)
                }
                Button("显示排版日志") { model.showingLog = true }
                Divider()
                Text(model.recipe.title)
                Text("约 \(model.manuscript.words) 词")
                Text("行 \(model.cursor.line) · 列 \(model.cursor.column)")
            } label: {
                Image(systemName: model.buildState.symbol)
                    .foregroundStyle(buildColor)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("文稿状态")
            .accessibilityValue(model.buildState.title)
            .help(model.buildState.title)
        }
        .fixedSize()
    }

    private var buildColor: Color {
        switch model.buildState {
        case .success: Color(nsColor: PaperPalette.accent)
        case .failed: .red
        case .ready, .running: .secondary
        }
    }

    private var logSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("排版日志").font(.title2.weight(.semibold))
                Spacer()
                Label(model.buildState.title, systemImage: model.buildState.symbol)
                    .font(.callout)
                    .foregroundStyle(buildColor)
                    .fixedSize()
            }
            ScrollView([.horizontal, .vertical]) {
                Text(model.log.isEmpty ? "排版运行后会显示日志。" : model.log)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Color(nsColor: PaperPalette.source))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                if model.firstError != nil || model.untitledErrorLine != nil {
                    Button("跳到报错位置") { model.jumpToError() }
                }
                Spacer()
                Button("完成") { model.showingLog = false }
                    .yanyeProminentGlassButton()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 640, minHeight: 420)
    }
}

private struct SidebarHeaderControls: View {
    @Binding var navigation: Workspace.Navigation
    let showsOutlineActions: Bool
    let gitChangeCount: Int
    let onExpandAll: () -> Void
    let onCollapseAll: () -> Void

    @Namespace private var tabNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            segmentedPill
            if showsOutlineActions {
                outlineMenu
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: showsOutlineActions)
    }

    private var segmentedPill: some View {
        HStack(spacing: 2) {
            ForEach(Workspace.Navigation.allCases, id: \.self) { tab in
                let selected = navigation == tab
                Button {
                    guard navigation != tab else { return }
                    navigation = tab
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.rawValue)
                            .lineLimit(1)
                        if tab == .git && gitChangeCount > 0 {
                            Text("\(gitChangeCount)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(selected ? Color(nsColor: PaperPalette.accent) : .secondary)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(
                                    (selected ? Color(nsColor: PaperPalette.accent) : Color.primary).opacity(0.12),
                                    in: Capsule()
                                )
                                .contentTransition(.numericText())
                        }
                    }
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color(nsColor: PaperPalette.sidebarHeading) : Color(nsColor: PaperPalette.ink).opacity(0.72))
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .background {
                    if selected {
                        Capsule().fill(Color(nsColor: PaperPalette.activeRow))
                            .matchedGeometryEffect(id: "SidebarNavigationTab", in: tabNamespace)
                    }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .yanyeGlassSurface(in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("文稿导航")
        .help("切换大纲、文件与 Git")
    }

    private var outlineMenu: some View {
        Menu {
            Button("展开所有章节", action: onExpandAll)
            Button("折叠所有章节", action: onCollapseAll)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: PaperPalette.ink).opacity(0.8))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(Color(nsColor: PaperPalette.ink))
        .fixedSize()
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .accessibilityLabel("大纲操作")
        .help("展开或折叠所有章节")
    }

}

@MainActor
private final class SourceFontMenuState: ObservableObject {
    enum FontFilter: String, CaseIterable, Identifiable {
        case recommended = "推荐"
        case monospaced = "等宽"
        case all = "全部"
        var id: Self { self }
    }

    @Published var showingPopover = false
    @Published var filter: FontFilter = .recommended
    @Published var searchText = ""
}

private struct SourceFontMenu: View {
    @ObservedObject private var typography = SourceTypography.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var uiState = SourceFontMenuState()

    private var displayedOptions: [SourceTypography.FontOption] {
        let query = uiState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [SourceTypography.FontOption]
        if !query.isEmpty && uiState.filter == .recommended {
            // Search across all system fonts when typing so any installed font is easy to find.
            base = allOptions
        } else {
            switch uiState.filter {
            case .recommended:
                base = typography.recommendedFonts()
            case .monospaced:
                base = allOptions.filter(\.isMonospaced)
            case .all:
                base = allOptions
            }
        }
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.badge?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var allOptions: [SourceTypography.FontOption] {
        let recommendedByID = Dictionary(uniqueKeysWithValues: typography.recommendedFonts().map { ($0.id, $0) })
        var items: [SourceTypography.FontOption] = [
            recommendedByID[SourceTypography.systemMonospacedID]
                ?? SourceTypography.FontOption(id: SourceTypography.systemMonospacedID, title: "SF Mono", badge: "系统等宽", isMonospaced: true)
        ]
        for family in typography.allSystemFontFamilies() {
            if let existing = recommendedByID[family] {
                items.append(existing)
            } else {
                items.append(SourceTypography.FontOption(
                    id: family,
                    title: family,
                    badge: nil,
                    isMonospaced: SourceTypography.isMonospacedFamily(family)
                ))
            }
        }
        return items
    }

    var body: some View {
        Button {
            uiState.showingPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "textformat.size")
                    .accessibilityHidden(true)
                Text(SourceTypography.displayName(for: typography.fontName))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 126)
                    .contentTransition(.opacity)
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("\(typography.size) pt")
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if typography.isJustified {
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Image(systemName: "text.justify")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("已开启两端对齐")
                        .transition(.opacity)
                }
            }
            .foregroundStyle(Color(nsColor: .labelColor))
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .yanyeGlassSurface(in: Capsule(), interactive: true)
        .animation(
            reduceMotion ? nil : .smooth,
            value: "\(typography.fontName)|\(typography.size)|\(typography.isJustified)"
        )
        .accessibilityLabel("编辑区设置")
        .accessibilityValue("\(SourceTypography.displayName(for: typography.fontName))，\(typography.size) 点")
        .help("设置编辑区字体、字号与对齐")
        .popover(isPresented: $uiState.showingPopover, arrowEdge: .bottom) {
            popoverContent
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("编辑区设置")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("恢复默认") {
                    withAnimation(reduceMotion ? nil : .smooth) {
                        typography.reset()
                    }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: PaperPalette.accent))
                .disabled(typography.isDefault)
            }

            HStack(spacing: 6) {
                Text("字号")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : .smooth) {
                        typography.setSize(typography.size - 1)
                    }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(typography.size <= SourceTypography.limits.lowerBound)

                Text("\(typography.size) pt")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .frame(width: 42, alignment: .center)

                Button {
                    withAnimation(reduceMotion ? nil : .smooth) {
                        typography.setSize(typography.size + 1)
                    }
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(typography.size >= SourceTypography.limits.upperBound)
            }

            HStack(spacing: 4) {
                ForEach([12, 14, 16, 18, 20, 24], id: \.self) { size in
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth) {
                            typography.setSize(size)
                        }
                    } label: {
                        Text("\(size)")
                            .font(.system(size: 10.5, weight: typography.size == size ? .semibold : .regular))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .background(
                                typography.size == size
                                    ? Color(nsColor: PaperPalette.accent).opacity(0.18)
                                    : Color.primary.opacity(0.05),
                                in: RoundedRectangle(cornerRadius: 5)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("两端对齐")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("软换行段落左右边缘对齐")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("两端对齐", isOn: Binding(
                    get: { typography.isJustified },
                    set: { next in
                        withAnimation(reduceMotion ? nil : .smooth) {
                            typography.setJustified(next)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("折叠引用")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("将 \\cite、\\ref 收起为徽章，点击或光标移入展开")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("折叠引用", isOn: Binding(
                    get: { typography.foldsCitations },
                    set: { next in
                        withAnimation(reduceMotion ? nil : .smooth) {
                            typography.setFoldsCitations(next)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("渲染转义符号")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("将 \\%、\\&、--、\\ldots 等显示为排版符号")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("渲染转义符号", isOn: Binding(
                    get: { typography.rendersProseSymbols },
                    set: { next in
                        withAnimation(reduceMotion ? nil : .smooth) {
                            typography.setRendersProseSymbols(next)
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Divider()

            Picker("", selection: $uiState.filter) {
                ForEach(SourceFontMenuState.FontFilter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            PanelSearchField(prompt: "搜索字体", text: $uiState.searchText)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    let options = displayedOptions
                    if options.isEmpty {
                        Text("未找到匹配的字体")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(options) { option in
                            fontRow(option)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 220)
        }
        .padding(12)
        .frame(width: 296)
    }

    private func fontRow(_ option: SourceTypography.FontOption) -> some View {
        let selected = typography.fontName == option.id
        return Button {
            withAnimation(reduceMotion ? nil : .smooth) {
                typography.setFontName(option.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark" : "")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: PaperPalette.accent))
                    .frame(width: 12)

                Text(option.title)
                    .font(Font(SourceTypography.font(named: option.id, size: 12.5)))
                    .foregroundStyle(Color(nsColor: PaperPalette.sidebarHeading))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let badge = option.badge {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(selected ? Color(nsColor: PaperPalette.accent) : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            (selected ? Color(nsColor: PaperPalette.accent) : Color.primary).opacity(0.08),
                            in: Capsule()
                        )
                } else {
                    Text("Aa 123")
                        .font(Font(SourceTypography.font(named: option.id, size: 10.5)))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color(nsColor: PaperPalette.activeRow) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PDFNavigationControls: View {
    @ObservedObject var model: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 7) {
            Button {
                model.preview?.goToPreviousPage(nil)
            } label: { Image(systemName: "chevron.left") }
            .disabled(model.page <= 1)
            .help("上一页")
            .accessibilityLabel("上一页")
            Text("\(model.page) / \(model.pageCount)")
                .foregroundStyle(Color(nsColor: .labelColor))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
                .accessibilityLabel("第 \(model.page) 页，共 \(model.pageCount) 页")
            Button {
                model.preview?.goToNextPage(nil)
            } label: { Image(systemName: "chevron.right") }
            .disabled(model.page >= model.pageCount)
            .help("下一页")
            .accessibilityLabel("下一页")
            Divider().frame(height: 12).padding(.horizontal, 1)
            Menu {
                Button("适合宽度") { model.preview?.fitWidth() }
                Button("放大") { model.preview?.changeZoom(increase: true) }
                Button("缩小") { model.preview?.changeZoom(increase: false) }
            } label: {
                Text("\(model.zoom)%").monospacedDigit()
                    .contentTransition(.numericText())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("按住 ⌥ Option 并滚动可缩放 PDF")
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .fixedSize()
        .yanyeGlassSurface(in: Capsule())
        .animation(reduceMotion ? nil : .smooth, value: model.pdfViewport)
    }
}

private struct WorkspaceSplit: NSViewControllerRepresentable {
    let model: Workspace

    private typealias Pane = WorkspacePaneController.Pane

    private struct HostedPane: View {
        @ObservedObject var model: Workspace
        let pane: Pane

        var body: some View {
            Group {
                switch pane {
                case .sidebar:
                    WorkspaceView(model: model).sidebar.background(Color(nsColor: PaperPalette.sidebar))
                case .source:
                    ZStack {
                        WorkspaceView(model: model).source
                            .opacity(model.gitDiffPresentation == nil ? 1 : 0)
                            .allowsHitTesting(model.gitDiffPresentation == nil)
                            .accessibilityHidden(model.gitDiffPresentation != nil)
                        if let presentation = model.gitDiffPresentation {
                            GitSideBySideDiffView(model: model, presentation: presentation)
                        }
                    }
                case .paper: WorkspaceView(model: model).paper
                case .audit:
                    AcademicAuditView(model: model).background(Color(nsColor: PaperPalette.sidebar))
                }
            }
            .tint(Color(nsColor: PaperPalette.accent))
        }
    }

    func makeNSViewController(context: Context) -> WorkspacePaneController {
        let hosts = Pane.allCases.map { pane in
            let host = NSHostingController(rootView: HostedPane(model: model, pane: pane))
            host.sizingOptions = []
            return host
        }
        return WorkspacePaneController(model: model, hosts: hosts)
    }

    func updateNSViewController(_ controller: WorkspacePaneController, context: Context) {}
}
