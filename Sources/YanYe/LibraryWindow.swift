import AppKit
import SwiftUI

@MainActor
final class LibraryWindow: NSWindowController {
    init(library: DocumentLibrary, open: @escaping (URL) -> Void,
         browse: @escaping () -> Void, create: @escaping (ManuscriptTemplate) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 660),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "文稿导航"
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        let view = LibraryView(library: library, open: open, browse: browse, create: create)
            .frame(minWidth: 730, minHeight: 530)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.minSize]
        window.contentViewController = host
        if let screen = NSScreen.main?.visibleFrame {
            window.setContentSize(NSSize(width: min(900, screen.width - 48),
                                         height: min(660, screen.height - 72)))
        }
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Use init(library:open:browse:create:)") }
}

private enum LibrarySection: String, CaseIterable, Identifiable {
    case start = "开始"
    case templates = "模板"
    case recent = "最近"
    case favorites = "收藏"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .start: "house"
        case .templates: "doc.badge.plus"
        case .recent: "clock"
        case .favorites: "star"
        }
    }
}

@MainActor
private final class LibraryNavigation: ObservableObject {
    @Published var section = LibrarySection.start
    @Published var search = ""
    @Published var selection: URL?
}

private struct LibraryView: View {
    @ObservedObject var library: DocumentLibrary
    let open: (URL) -> Void
    let browse: () -> Void
    let create: (ManuscriptTemplate) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @StateObject private var navigation = LibraryNavigation()

    private var documents: [DocumentLibrary.Entry] {
        library.documents(favoritesOnly: navigation.section == .favorites, search: navigation.search)
    }
    private var isSearching: Bool { !navigation.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var selectedDocument: URL? { documents.first { $0.id == navigation.selection }?.url }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                header
                if navigation.section == .templates || (navigation.section == .start && !isSearching) {
                    templates
                    if navigation.section == .templates { Spacer(minLength: 0) }
                }
                if navigation.section != .templates {
                    documentList
                    footer
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: PaperPalette.source))
        .tint(Color(nsColor: PaperPalette.accent))
        .onChange(of: navigation.search) { _, _ in navigation.selection = nil }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                Text("砚页")
                    .font(.system(size: 16, weight: .semibold))
            }
            .padding(.leading, 5)
            .padding(.bottom, 21)

            ForEach(LibrarySection.allCases) { item in
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                        navigation.section = item
                        navigation.search = ""
                        navigation.selection = nil
                    }
                } label: {
                    Label(item.rawValue, systemImage: item.symbol)
                        .font(.system(size: 13, weight: navigation.section == item ? .semibold : .regular))
                        .foregroundStyle(navigation.section == item ? Color(nsColor: PaperPalette.accent) : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 11)
                        .frame(height: 33)
                        .background {
                            if navigation.section == item {
                                RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: PaperPalette.activeRow))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(navigation.section == item ? .isSelected : [])
            }

            Spacer(minLength: 24)

            Button(action: browse) {
                Label("打开文件…", systemImage: "folder")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .controlSize(.regular)
            .accessibilityIdentifier("library-browse")
        }
        .padding(15)
        .padding(.top, 9)
        .frame(width: 172, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background { LibrarySidebarGlass() }
    }

    private var header: some View {
        HStack {
            Text(navigation.section == .start ? "文稿" : navigation.section.rawValue)
                .font(.system(size: 28, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 20)
            if navigation.section != .templates {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("搜索文稿", text: $navigation.search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityIdentifier("library-search")
                        .onSubmit {
                            if let url = selectedDocument ?? (documents.count == 1 ? documents.first?.url : nil) {
                                open(url)
                            }
                        }
                    if !navigation.search.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { navigation.search = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(width: 210)
                .yanyeGlassSurface(in: Capsule(), interactive: true)
                .background {
                    Button("聚焦搜索") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 23)
        .padding(.bottom, 16)
    }

    private var templates: some View {
        VStack(alignment: .leading, spacing: 10) {
            if navigation.section == .start {
                Text("新建")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: 12) {
                ForEach(ManuscriptTemplate.allCases) { template in
                    Button { create(template) } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            TemplatePaper(template: template)
                                .frame(maxWidth: .infinity)
                                .frame(height: 106)
                                .background(Color(nsColor: PaperPalette.chrome))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(template.title).font(.system(size: 13, weight: .semibold))
                                Text(template.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                        }
                        .background(Color(nsColor: PaperPalette.floating))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.10)) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TemplateButtonStyle())
                    .accessibilityIdentifier("library-template-\(template.rawValue)")
                    .accessibilityLabel("新建\(template.title)")
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 20)
    }

    private var documentList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if navigation.section == .start {
                Text(isSearching ? "搜索结果" : "最近打开")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            if documents.isEmpty {
                ContentUnavailableView(
                    isSearching ? "没有符合条件的文稿" : navigation.section == .favorites ? "还没有收藏" : "还没有最近文稿",
                    systemImage: isSearching ? "magnifyingglass" : navigation.section == .favorites ? "star" : "clock",
                    description: Text(isSearching ? "试试其他文件名或路径。" :
                                       navigation.section == .favorites ? "点击最近文稿旁的星标即可收藏。" : "打开或保存的文稿会显示在这里。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table
            }
        }
        .padding(.horizontal, 26)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var table: some View {
        Table(documents, selection: $navigation.selection) {
            TableColumn("文稿") { entry in
                HStack(spacing: 9) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Color(nsColor: PaperPalette.accent))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name).fontWeight(.medium).lineLimit(1)
                        Text(entry.location).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.vertical, 5)
                .help(entry.url.path)
            }
            .width(min: 190, ideal: 335)
            TableColumn("上次打开") { entry in
                if let date = entry.lastOpened {
                    Text(date, format: .relative(presentation: .named))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .width(min: 77, ideal: 95)
            TableColumn("收藏") { entry in
                Button {
                    library.toggleFavorite(entry.url)
                } label: {
                    Image(systemName: entry.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(entry.isFavorite ? Color(nsColor: PaperPalette.accent) : Color.secondary)
                        .frame(width: 29, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(entry.isFavorite ? "取消收藏" : "添加到收藏")
                .accessibilityLabel(entry.isFavorite ? "取消收藏 \(entry.name)" : "收藏 \(entry.name)")
            }
            .width(54)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: PaperPalette.floating))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contextMenu(forSelectionType: URL.self) { urls in
            if let url = urls.first, let entry = documents.first(where: { $0.url == url }) {
                Button("打开") { open(url) }
                Button(entry.isFavorite ? "取消收藏" : "添加到收藏") { library.toggleFavorite(url) }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        } primaryAction: { urls in
            if let url = urls.first { open(url) }
        }
        .accessibilityIdentifier("library-documents")
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("打开所选文稿") {
                if let selectedDocument { open(selectedDocument) }
            }
            .yanyeProminentGlassButton()
            .keyboardShortcut(.defaultAction)
            .disabled(selectedDocument == nil)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 13)
    }
}

private struct TemplateButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct TemplatePaper: View {
    let template: ManuscriptTemplate

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            switch template {
            case .blank:
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .light))
                    .foregroundStyle(Color(red: 0.31, green: 0.38, blue: 0.53))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .latexCustom:
                previewTitle("论文标题")
                previewHeading("摘要")
                Text("目的、方法、结果、结论").font(.system(size: 4.4, design: .serif))
                previewHeading("1    引言")
                previewHeading("2    材料与方法")
            case .article:
                previewTitle("Research Article")
                previewHeading("Abstract")
                Text("Research question and main findings.").font(.system(size: 4.4, design: .serif))
                previewHeading("1    Introduction")
                previewHeading("2    Methods")
            case .notes:
                previewTitle("Mathematical Notes")
                previewHeading("1    Definitions")
                Text("Definition 1.1. Closure under an operation.").font(.system(size: 4.4, design: .serif))
                Text("a ⋆ b ∈ S").font(.system(size: 8, design: .serif)).italic()
                    .frame(maxWidth: .infinity)
                previewHeading("2    Results")
            }
            if template != .blank { Spacer(minLength: 0) }
        }
        .padding(9)
        .frame(width: 71, height: 88)
        .foregroundStyle(Color(red: 0.20, green: 0.22, blue: 0.29))
        .background(Color(red: 0.99, green: 0.985, blue: 0.97), in: RoundedRectangle(cornerRadius: 3))
        .shadow(color: .black.opacity(0.13), radius: 3, y: 2)
        .accessibilityHidden(true)
    }

    private func previewTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 6, weight: .semibold, design: .serif))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
    }

    private func previewHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 5, weight: .semibold, design: .serif))
    }
}

private struct LibrarySidebarGlass: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color(nsColor: PaperPalette.sidebar)
        } else {
            ZStack {
                BehindWindowSidebarMaterial()
                Color(nsColor: PaperPalette.sidebar)
                    .opacity(colorScheme == .dark ? 0.24 : 0.34)
            }
        }
    }
}

private struct BehindWindowSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
