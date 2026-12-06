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
            paneHeader {
                Picker("文稿导航", selection: $model.navigation) {
                    ForEach(Workspace.Navigation.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("文稿导航")
                .help("切换大纲和文件")
                if model.navigation == .outline && model.manuscript.outline.rows.contains(where: \.hasChildren) {
                    Menu {
                        Button("展开所有章节") { animateOutline { model.setOutlineCollapsed(false) } }
                        Button("折叠所有章节") { animateOutline { model.setOutlineCollapsed(true) } }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 13))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("大纲操作")
                    .help("展开或折叠所有章节")
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if model.navigation == .outline {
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
                    } else if model.files.isEmpty {
                        navigationRow(model.fileName, icon: "doc.text", selected: true) {
                            model.window?.makeFirstResponder(model.editor)
                        }
                    } else {
                        ForEach(model.files, id: \.self) { url in
                            navigationRow(model.relativeName(url), icon: url.pathExtension == "bib" ? "books.vertical" : "doc.text", selected: url == model.active) {
                                if model.openBuffer(url) { model.window?.makeFirstResponder(model.editor) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: PaperPalette.sidebar))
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

    private func navigationRow(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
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
            .padding(.leading, 9)
            .padding(.trailing, 7)
            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
            .background(selected ? Color(nsColor: PaperPalette.activeRow) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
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
                SourceFontMenu()
                sourceStatus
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
                Spacer(minLength: 12)
                if model.pageCount > 0 {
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
                    Divider().frame(height: 13).padding(.horizontal, 2)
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
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding()
                }
            }
        }
        .background(Color(nsColor: PaperPalette.desk))
    }

    private func paneHeader<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8, content: content)
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.borderless)
                .padding(.horizontal, 16)
                .frame(height: 43)
            Divider()
        }
        .background(Color(nsColor: PaperPalette.chrome))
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

    enum Pane: CaseIterable {
        case sidebar, source, paper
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
                item.preferredThicknessFraction = 0.43
                item.isCollapsed = !model.showingPreview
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
        }

        private func setCollapsed(_ collapsed: Bool, pane: Pane) {
            guard let controller, let item = pane == .sidebar ? controller.splitViewItems.first : controller.splitViewItems.last,
                  item.isCollapsed != collapsed else { return }
            item.isCollapsed = collapsed
            controller.splitView.adjustSubviews()
            controller.splitView.layoutSubtreeIfNeeded()
            guard controller.view.window != nil else { return }
            if collapsed, let source = controller.splitViewItems.dropFirst().first {
                EditorMotion.reveal(source.viewController.view, offset: pane == .sidebar ? 12 : -8,
                                    axis: .horizontal, fadesIn: false)
            } else {
                EditorMotion.reveal(item.viewController.view, offset: pane == .sidebar ? -14 : 14,
                                    axis: .horizontal)
            }
        }
    }
}
