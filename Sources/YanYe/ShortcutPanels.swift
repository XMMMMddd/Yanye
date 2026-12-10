import AppKit
import SwiftUI

@MainActor
final class ShortcutPanel: NSWindowController, NSWindowDelegate {
    let store: ShortcutStore

    init(store: ShortcutStore) {
        self.store = store
        let controller = NSHostingController(rootView: ShortcutPreferences(store: store))
        controller.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 600),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "键盘快捷键"
        window.contentViewController = controller
        window.minSize = NSSize(width: 560, height: 440)
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 840, height: 720)
        window.setContentSize(NSSize(width: min(740, screen.width - 56), height: min(600, screen.height - 72)))
        super.init(window: window)
        window.delegate = self
        window.center()
        window.isReleasedWhenClosed = false
    }

    required init?(coder: NSCoder) { fatalError("Use init(store:)") }

    func windowWillClose(_ notification: Notification) {
        store.recording = nil
        store.captured = []
    }

    func capture(_ event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, let command = store.recording,
              let key = KeyStroke(event: event) else { return false }
        if key.key == "escape", key.modifiers == 0 {
            store.recording = nil
            store.captured = []
            store.message = nil
        } else if key.key == "enter", key.modifiers == 0, !store.captured.isEmpty {
            store.set(command, sequence: store.captured)
        } else if !event.isARepeat, store.captured.count < 2 {
            store.captured.append(key)
        }
        return true
    }
}

@MainActor
private final class ShortcutFilter: ObservableObject {
    @Published var query = ""
}

private struct ShortcutPreferences: View {
    @ObservedObject var store: ShortcutStore
    @StateObject private var filter = ShortcutFilter()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var commands: [WritingCommand] {
        let query = filter.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return WritingCommand.allCases }
        return WritingCommand.allCases.filter {
            $0.title.localizedCaseInsensitiveContains(query) ||
                $0.rawValue.localizedCaseInsensitiveContains(query) ||
                $0.group.localizedCaseInsensitiveContains(query) ||
                (store.bindings[$0] ?? []).contains { $0.display.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneHeader {
                PanelSearchField(prompt: "搜索命令或快捷键", text: $filter.query)
                    .frame(maxWidth: 290)
                Spacer(minLength: 4)
                Button("导入 VS Code…", systemImage: "square.and.arrow.down", action: importFile)
                    .disabled(store.recording != nil)
                Button("恢复默认") { store.reset() }
                    .disabled(store.recording != nil)
            }
            if let command = store.recording {
                HStack {
                    Image(systemName: "keyboard")
                    Text(store.captured.isEmpty ? "按下「\(command.title)」的快捷键" : store.captured.display)
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Button("重新录制") { store.captured = []; store.message = nil }
                    Button("取消") { store.recording = nil; store.captured = []; store.message = nil }
                    Button("保存") { store.set(command, sequence: store.captured) }
                        .disabled(store.captured.isEmpty)
                        .yanyeProminentGlassButton()
                }
                .padding(10)
                .background(Color(nsColor: PaperPalette.activeRow), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
                .padding(.top, 8)
            } else if let source = store.discovered {
                Text("默认键位来自 \(source)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
            if let message = store.message {
                Text(message).font(.callout).foregroundStyle(.secondary).padding(12)
            }
            List {
                ForEach(["文件", "源稿编辑", "排版与预览", "LaTeX 写作", "窗口"], id: \.self) { group in
                    let rows = commands.filter { $0.group == group }
                    if !rows.isEmpty {
                        Section(group) {
                            ForEach(rows) { command in row(command) }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .yanyeSoftTopScrollEdge()
            .overlay {
                if commands.isEmpty {
                    ContentUnavailableView("没有匹配的命令", systemImage: "magnifyingglass")
                }
            }
        }
        .background(Color(nsColor: PaperPalette.source))
        .tint(Color(nsColor: PaperPalette.accent))
        .animation(reduceMotion ? nil : .smooth, value: store.recording)
    }

    private func row(_ command: WritingCommand) -> some View {
        HStack {
            Text(command.title)
            Spacer()
            let keys = (store.bindings[command] ?? []).map(\.display).joined(separator: " / ")
            Text(keys.isEmpty ? "—" : keys)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
            Button {
                store.recording = command
                store.captured = []
                store.message = nil
            } label: {
                Image(systemName: "pencil")
            }
            .accessibilityLabel("修改「\(command.title)」的快捷键")
            .help("录制快捷键")
            Button {
                store.set(command, sequence: [])
            } label: {
                Image(systemName: "xmark.circle")
            }
            .accessibilityLabel("清除「\(command.title)」的快捷键")
            .help("清除快捷键")
            .disabled(keys.isEmpty)
        }
        .buttonStyle(.borderless)
        .disabled(store.recording != nil)
        .padding(.vertical, 3)
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "选择 VS Code 的 keybindings.json。"
        if panel.runModal() == .OK, let url = panel.url { store.importBindings(from: url) }
    }
}

@MainActor
final class WritingPicker: NSWindowController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    struct Choice {
        let title: String
        var detail = ""
        var searchable = ""
        let perform: () -> Void
    }

    private let input = NSSearchField()
    private let table = NSTableView()
    private let choices: [Choice]
    private var matches: [Choice]
    private weak var parent: NSWindow?

    init(title: String, placeholder: String, choices: [Choice], parent: NSWindow?) {
        self.choices = choices
        self.matches = choices
        self.parent = parent
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 320),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = title
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        input.placeholderString = placeholder
        input.delegate = self
        input.sendsSearchStringImmediately = true
        input.setAccessibilityLabel(title)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("choice")))
        table.headerView = nil
        table.rowHeight = 29
        table.backgroundColor = .clear
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(choose)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let stack = NSStackView(views: [input, scroll])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let surface = LiquidGlassSurfaceView(cornerRadius: 12, blending: .behindWindow)
        let container = surface.contentContainer
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        window.contentView = surface
        window.setContentSize(NSSize(width: 540, height: 320))
        window.initialFirstResponder = input
        if let parent {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: parent.frame.midX - size.width / 2, y: parent.frame.maxY - size.height - 36))
        } else {
            window.center()
        }
        if !choices.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    required init?(coder: NSCoder) { fatalError("Use init(title:placeholder:choices:parent:)") }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let choice = matches[row]
        let title = NSTextField(labelWithString: choice.title)
        title.lineBreakMode = .byTruncatingMiddle
        let detail = NSTextField(labelWithString: choice.detail)
        detail.textColor = .secondaryLabelColor
        detail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let stack = NSStackView(views: [title, detail])
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return stack
    }

    func controlTextDidChange(_ notification: Notification) {
        let text = input.stringValue.trimmingCharacters(in: .whitespaces)
        matches = text.isEmpty ? choices : choices.filter {
            $0.title.localizedCaseInsensitiveContains(text) || $0.searchable.localizedCaseInsensitiveContains(text)
        }
        table.reloadData()
        if !matches.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): choose(); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !matches.isEmpty else { return true }
            let step = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = max(0, min(matches.count - 1, table.selectedRow + step))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
            return true
        default: return false
        }
    }

    @objc private func choose() {
        guard matches.indices.contains(table.selectedRow) else { return }
        let chosen = matches[table.selectedRow]
        close()
        parent?.makeKeyAndOrderFront(nil)
        chosen.perform()
    }
}
