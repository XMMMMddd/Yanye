import AppKit
import Combine
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var model: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WorkspaceSplit(model: model)
            .background(Color(nsColor: PaperPalette.source))
            .tint(Color(nsColor: PaperPalette.accent))
            .sheet(isPresented: $model.showingLog) { logSheet }
    }

    fileprivate var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            paneHeader(translucent: true) {
                SidebarHeaderControls(
                    navigation: $model.navigation,
                    showsOutlineActions: model.navigation == .outline && model.manuscript.outline.rows.contains(where: \.hasChildren),
                    onExpandAll: { animateOutline { model.setOutlineCollapsed(false) } },
                    onCollapseAll: { animateOutline { model.setOutlineCollapsed(true) } }
                )
            }

            if model.navigation == .outline {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if model.manuscript.headings.isEmpty {
                            Text("当前文件还没有章节")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(8)
                        }
                        let collapsed = model.collapsedOutline
                        let current = model.currentHeadingIndex
                        ForEach(model.manuscript.outline.visibleRows(collapsed: collapsed)) { row in
                            outlineRow(row, collapsed: collapsed.contains(row.id), current: current)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                }
                .yanyeSoftTopScrollEdge()
            } else {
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(SidebarGlassBackground())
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
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.18), update)
    }

    @ViewBuilder
    private func projectFileRow(_ row: ProjectFileTree.Row) -> some View {
        let url = row.entry.url
        let title = url.lastPathComponent
        if row.entry.isDirectory {
            let expanded = model.expandedProjectFolders.contains(url)
            navigationRow(title, icon: expanded ? "folder.fill" : "folder", selected: false,
                          depth: row.depth, expanded: expanded, path: model.relativeName(url)) {
                model.toggleProjectFolder(url)
            }
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .contextMenu {
                Button("新建文件…") { model.promptCreateFile(in: url) }
                Button("在 Finder 中显示") { model.revealInFinder(url) }
                Button("刷新文件列表") { model.refreshProjectFiles() }
            }
        } else {
            navigationRow(title, icon: url.pathExtension.lowercased() == "bib" ? "books.vertical" : "doc.text",
                          selected: url == model.active, depth: row.depth, path: model.relativeName(url)) {
                if model.openBuffer(url) { model.window?.makeFirstResponder(model.editor) }
            }
            .contextMenu { fileContextMenu(for: url) }
        }
    }

    private func navigationRow(_ title: String, icon: String, selected: Bool, depth: Int = 0,
                               expanded: Bool? = nil, path: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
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
                    .foregroundStyle(selected ? Color(nsColor: PaperPalette.accent) : .secondary)
                    .frame(width: 13)
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.vertical, 3)
            }
            .padding(.leading, 9 + CGFloat(min(depth, 7)) * 12)
            .padding(.trailing, 7)
            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
            .background(selected ? Color(nsColor: PaperPalette.activeRow) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(path ?? title)
    }

    @ViewBuilder
    private func fileContextMenu(for url: URL) -> some View {
        Button("打开") {
            if model.openBuffer(url) { model.window?.makeFirstResponder(model.editor) }
        }
        Button("在新窗口中打开") {
            model.openInNewWindow(url)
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
        VStack(spacing: 0) {
            paneHeader {
                Label("源稿", systemImage: "pencil.line")
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize()
                Spacer(minLength: 12)
                if let feedback = model.chordHint ?? model.statusMessage {
                    Text(feedback)
                        .foregroundStyle(model.chordHint == nil ? Color.secondary : Color(nsColor: PaperPalette.accent))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .yanyeGlassSurface(
                            in: Capsule(),
                            tint: model.chordHint == nil ? nil : Color(nsColor: PaperPalette.accent)
                        )
                        .help(feedback)
                        .layoutPriority(1)
                }
                Text(model.fileName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.fileName)
                if model.isDirty {
                    Circle()
                        .fill(Color(nsColor: PaperPalette.accent))
                        .frame(width: 5, height: 5)
                        .accessibilityLabel("有未保存的修改")
                }
                LiquidGlassContainerView(spacing: 8) {
                    HStack(spacing: 8) {
                        SourceFontMenu()
                        Divider().frame(height: 12)
                        sourceStatus
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .yanyeGlassSurface(in: Capsule(), interactive: true)
                }
            }
            SourceEditor(model: model)
        }
        .background(Color(nsColor: PaperPalette.source))
    }

    fileprivate var paper: some View {
        VStack(spacing: 0) {
            paneHeader {
                Label("PDF 预览", systemImage: "doc.richtext")
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize()
                    .help("双击 PDF 正文跳转到源稿")
                if model.buildState == .running {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("正在排版…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .yanyeGlassSurface(in: Capsule())
                    .fixedSize()
                }
                Spacer(minLength: 12)
                if model.pageCount > 0 {
                    LiquidGlassContainerView(spacing: 8) {
                        HStack(spacing: 7) {
                            Button {
                                model.preview?.goToPreviousPage(nil)
                            } label: { Image(systemName: "chevron.left") }
                            .disabled(model.page <= 1)
                            .help("上一页")
                            .accessibilityLabel("上一页")
                            Text("\(model.page) / \(model.pageCount)")
                                .monospacedDigit()
                                .fixedSize()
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
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help("按住 ⌥ Option 并滚动可缩放 PDF")
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .yanyeGlassSurface(in: Capsule(), interactive: true)
                    }
                }
            }

            ZStack {
                PDFPaper(model: model)
                if model.pdfData == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: 32, weight: .ultraLight))
                            .foregroundStyle(.secondary)
                        Text("PDF 预览")
                            .font(.system(size: 21, design: .serif))
                        Text(model.buildState == .running ? "正在生成文稿…" : "排版后在这里查看文稿")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if model.buildState != .running {
                            Button("排版") { model.compile() }
                                .yanyeProminentGlassButton()
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 26)
                    .yanyeGlassSurface(in: RoundedRectangle(cornerRadius: 16), fallbackFill: Color(nsColor: PaperPalette.chrome))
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
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                Text("PDF 字数")
                    .foregroundStyle(.secondary)
                Text(summary)
                    .monospacedDigit()
                if model.syncDocument == nil {
                    Spacer(minLength: 4)
                    Button("排版以启用定位") { model.compile() }
                        .buttonStyle(.borderless)
                        .disabled(model.buildState == .running)
                        .help("当前 PDF 缺少匹配的 SyncTeX 文件")
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .accessibilityElement(children: .combine)
            .help("统计整份 PDF 可提取的文字，包含标题、摘要、参考文献和图表文字。汉字逐字统计，其他文字按词统计，纯数字和标点不计。")
        }
        .background(Color(nsColor: PaperPalette.chrome))
    }

    private func paneHeader<Content: View>(translucent: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8, content: content)
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderless)
                .padding(.horizontal, 16)
                .frame(height: 43)
            if translucent {
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
            } else {
                Divider()
            }
        }
        .background(translucent ? Color.clear : Color(nsColor: PaperPalette.chrome))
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
        VStack(alignment: .leading, spacing: 14) {
            Text("排版日志").font(.title2)
            Label(model.buildState.title, systemImage: model.buildState.symbol)
                .foregroundStyle(buildColor)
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
    let onExpandAll: () -> Void
    let onCollapseAll: () -> Void

    @Namespace private var tabNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        LiquidGlassContainerView(spacing: 8) {
            controlsRow
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.04), value: showsOutlineActions)
    }

    @ViewBuilder
    private var controlsRow: some View {
        HStack(spacing: 8) {
            segmentedPill
            if showsOutlineActions {
                outlineMenu
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
            }
        }
    }

    private var segmentedPill: some View {
        HStack(spacing: 2) {
            ForEach(Workspace.Navigation.allCases, id: \.self) { tab in
                let selected = navigation == tab
                Button {
                    guard navigation != tab else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.06)) {
                        navigation = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color(nsColor: PaperPalette.sidebarHeading) : Color(nsColor: PaperPalette.ink).opacity(0.72))
                        .padding(.horizontal, 12)
                        .frame(height: 22)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .background {
                    if selected {
                        activeTabPill
                            .matchedGeometryEffect(id: "SidebarNavigationTab", in: tabNamespace)
                    }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .yanyeGlassSurface(in: Capsule(), interactive: true, fallbackFill: Color(nsColor: PaperPalette.source))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("文稿导航")
        .help("切换大纲和文件")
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
        .contentShape(Circle())
        .yanyeGlassSurface(in: Circle(), interactive: true, fallbackFill: Color(nsColor: PaperPalette.source))
        .accessibilityLabel("大纲操作")
        .help("展开或折叠所有章节")
    }

    private var activeTabPill: some View {
        let dark = colorScheme == .dark
        return Capsule()
            .fill(Color(nsColor: PaperPalette.accent).opacity(reduceTransparency ? 0.28 : (dark ? 0.26 : 0.16)))
            .overlay {
                Capsule().strokeBorder(LiquidGlassStyle.borderGradient(dark: dark), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(dark ? 0.25 : 0.06), radius: 2, y: 1)
    }
}

private struct SidebarGlassBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(nsColor: PaperPalette.sidebar))
        } else {
            content.background(
                Color(nsColor: PaperPalette.sidebar).opacity(colorScheme == .dark ? 0.22 : 0.30)
            )
        }
    }
}

private struct SourceFontMenu: View {
    @ObservedObject private var typography = SourceTypography.shared

    var body: some View {
        Menu {
            Button("增大字号") { typography.setSize(typography.size + 1) }
                .disabled(typography.size >= SourceTypography.limits.upperBound)
            Button("减小字号") { typography.setSize(typography.size - 1) }
                .disabled(typography.size <= SourceTypography.limits.lowerBound)
            Button("恢复默认字号") { typography.setSize(SourceTypography.defaultSize) }
                .disabled(typography.size == SourceTypography.defaultSize)
            Divider()
            Picker("常用字号", selection: Binding(get: { typography.size }, set: typography.setSize)) {
                ForEach(Set([12, 14, 16, 18, 20, 24, 28, 32, typography.size]).sorted(), id: \.self) { size in
                    Text("\(size) pt").tag(size)
                }
            }
            .labelsHidden()
        } label: {
            Text("\(typography.size) pt")
                .monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("源稿字号")
        .help("调整源稿字号")
    }
}

private struct WorkspaceSplit: NSViewControllerRepresentable {
    let model: Workspace

    enum Pane: Int, CaseIterable {
        case sidebar, source, paper, audit
    }

    private struct HostedPane: View {
        @ObservedObject var model: Workspace
        let pane: Pane

        var body: some View {
            Group {
                switch pane {
                case .sidebar: WorkspaceView(model: model).sidebar
                case .source: WorkspaceView(model: model).source
                case .paper: WorkspaceView(model: model).paper
                case .audit: AcademicAuditView(model: model)
                }
            }
            .tint(Color(nsColor: PaperPalette.accent))
        }
    }

    func makeNSViewController(context: Context) -> NSSplitViewController {
        let controller = NSSplitViewController()
        controller.splitView.isVertical = true
        controller.splitView.dividerStyle = .thin

        for pane in Pane.allCases {
            let host = NSHostingController(rootView: HostedPane(model: model, pane: pane))
            host.sizingOptions = []
            let item: NSSplitViewItem
            switch pane {
            case .sidebar:
                item = NSSplitViewItem(sidebarWithViewController: host)
                item.minimumThickness = 190
                item.maximumThickness = 360
                item.preferredThicknessFraction = 0.18
                item.isCollapsed = !model.showingOutline
            case .source:
                item = NSSplitViewItem(viewController: host)
                item.minimumThickness = 340
            case .paper:
                item = NSSplitViewItem(viewController: host)
                item.minimumThickness = 300
                item.preferredThicknessFraction = 0.40
                item.isCollapsed = !model.showingPreview
            case .audit:
                item = NSSplitViewItem(viewController: host)
                item.minimumThickness = 290
                item.maximumThickness = 460
                item.preferredThicknessFraction = 0.24
                item.isCollapsed = !model.showingAcademicAudit
            }
            if pane != .source {
                item.canCollapse = false
                item.canCollapseFromWindowResize = false
                item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            }
            controller.addSplitViewItem(item)
        }
        context.coordinator.bind(model, to: controller)
        return controller
    }

    func updateNSViewController(_ controller: NSSplitViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        private weak var controller: NSSplitViewController?
        private var subscriptions: Set<AnyCancellable> = []

        func bind(_ model: Workspace, to controller: NSSplitViewController) {
            self.controller = controller
            model.$showingOutline.removeDuplicates().dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] visible in self?.setCollapsed(!visible, pane: .sidebar) }
                .store(in: &subscriptions)
            model.$showingPreview.removeDuplicates().dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] visible in self?.setCollapsed(!visible, pane: .paper) }
                .store(in: &subscriptions)
            model.$showingAcademicAudit.removeDuplicates().dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] visible in self?.setCollapsed(!visible, pane: .audit) }
                .store(in: &subscriptions)
        }

        private func setCollapsed(_ collapsed: Bool, pane: Pane) {
            guard let controller,
                  controller.splitViewItems.indices.contains(pane.rawValue) else { return }
            let item = controller.splitViewItems[pane.rawValue]
            guard item.isCollapsed != collapsed else { return }
            item.isCollapsed = collapsed
            controller.splitView.adjustSubviews()
            controller.splitView.layoutSubtreeIfNeeded()
            guard controller.view.window != nil else { return }
            if collapsed, controller.splitViewItems.indices.contains(Pane.source.rawValue) {
                let source = controller.splitViewItems[Pane.source.rawValue]
                EditorMotion.reveal(source.viewController.view, offset: pane == .sidebar ? 12 : -8,
                                    axis: .horizontal, fadesIn: false)
            } else {
                EditorMotion.reveal(item.viewController.view, offset: pane == .sidebar ? -14 : 14,
                                    axis: .horizontal)
            }
        }
    }
}
