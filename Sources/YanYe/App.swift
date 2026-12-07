import AppKit
import SwiftUI
import Combine

@main
struct YanYeApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = ApplicationController()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class ApplicationController: NSObject, NSApplicationDelegate, NSMenuItemValidation, AIBridgeHost {
    private var windows: [ManuscriptWindow] = []
    private var aiBridge: AIBridgeServer?
    private lazy var library = DocumentLibrary(existingURLs: NSDocumentController.shared.recentDocumentURLs)
    private var libraryWindow: LibraryWindow?
    private let shortcuts = ShortcutStore.shared
    private var shortcutPanel: ShortcutPanel?
    private var snippetPanel: MathSnippetPanel?
    private var picker: WritingPicker?
    private var shortcutMonitor: Any?
    private var shortcutSubscription: AnyCancellable?
    private var shortcutItems: [WritingCommand: [NSMenuItem]] = [:]
    private var waitingFor: [(WritingCommand, KeySequence)] = []
    private weak var chordWindow: NSWindow?
    private weak var chordWorkspace: Workspace?
    private var chordTimeout: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        installMenus()
        shortcutSubscription = shortcuts.$bindings.sink { [weak self] bindings in self?.updateMenuKeys(bindings) }
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleShortcut(event) ? nil : event
        }
        applyAppearance(UserDefaults.standard.string(forKey: "WritingAppearanceV2") ?? "system")
        let bridge = AIBridgeServer(host: self)
        bridge.start()
        aiBridge = bridge
    }

    var bridgeWindows: [AIBridgeWindow] { windows }

    func openDocumentForBridge(_ url: URL) -> AIBridgeWindow? {
        let url = url.standardizedFileURL
        if let existing = windows.first(where: {
            $0.model.root == url || $0.model.mainFile == url || $0.model.files.contains(url)
        }) {
            _ = existing.model.openBuffer(url)
            return existing
        }
        guard show(file: url) else { return nil }
        noteOpened(url)
        libraryWindow?.window?.orderOut(nil)
        return windows.last
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if windows.isEmpty { showLibrary(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func applicationShouldHandleReopen(_ application: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showLibrary(nil) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for controller in windows where controller.model.isDirty {
            controller.window?.makeKeyAndOrderFront(nil)
            if !controller.model.confirmClose() { return .terminateCancel }
        }
        for controller in windows { controller.model.cleanup() }
        aiBridge?.stop()
        return .terminateNow
    }

    private var current: Workspace? {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        return windows.first { $0.window === window }?.model
    }

    private func open(_ url: URL) {
        let url = url.standardizedFileURL
        if let existing = windows.first(where: { $0.model.root == url || $0.model.mainFile == url }) {
            existing.window?.makeKeyAndOrderFront(nil)
        } else {
            guard show(file: url) else { return }
        }
        noteOpened(url)
        libraryWindow?.window?.orderOut(nil)
    }

    private func noteOpened(_ url: URL) {
        library.noteOpened(url)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    @objc private func showLibrary(_ sender: Any?) {
        if libraryWindow == nil {
            libraryWindow = LibraryWindow(library: library,
                open: { [weak self] in self?.open($0) },
                browse: { [weak self] in self?.openFile() },
                create: { [weak self] in self?.createDocument(from: $0) })
        }
        if libraryWindow?.window?.isMiniaturized == true { libraryWindow?.window?.deminiaturize(nil) }
        libraryWindow?.showWindow(nil)
        libraryWindow?.window?.makeKeyAndOrderFront(nil)
    }

    private func createDocument(from template: ManuscriptTemplate) {
        guard template.projectResource != nil else {
            show(file: nil, template: template)
            return
        }
        guard let window = libraryWindow?.window else { return }
        let panel = NSSavePanel()
        panel.title = "新建\(template.title)"
        panel.message = "选择保存位置，并为新的项目文件夹命名。"
        panel.nameFieldLabel = "项目名称"
        panel.nameFieldStringValue = "论文项目"
        panel.prompt = "创建项目"
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let directory = panel.url, let self else { return }
            do {
                self.open(try template.createProject(at: directory))
            } catch {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
    }

    @discardableResult
    private func show(file: URL?, example: Bool = false, template: ManuscriptTemplate = .blank) -> Bool {
        do {
            let controller = try ManuscriptWindow(file: file, example: example, template: template)
            controller.model.didSaveNewDocument = { [weak self] in self?.noteOpened($0) }
            controller.model.openFileInNewWindow = { [weak self] in _ = self?.show(file: $0) }
            controller.closed = { [weak self, weak controller] in
                self?.windows.removeAll { $0 === controller }
            }
            if let last = windows.last?.window {
                controller.window?.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY))
            } else {
                controller.window?.center()
            }
            windows.append(controller)
            controller.updateToolbarHints(shortcuts.bindings)
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            if file == nil { libraryWindow?.window?.orderOut(nil) }
            if example { controller.model.compile() }
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    @objc private func example(_ sender: Any?) { show(file: nil, example: true) }
    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Workspace.texType]
        panel.allowsMultipleSelection = true
        panel.message = "选择 LaTeX 文稿的主 .tex 文件。"
        if panel.runModal() == .OK {
            for url in panel.urls { open(url) }
        }
    }
    @objc private func togglePreview(_ sender: Any?) { current?.showingPreview.toggle() }

    private var showsLineNumbers: Bool {
        UserDefaults.standard.object(forKey: SourceLineNumbers.preferenceKey) as? Bool ?? true
    }

    @objc private func toggleLineNumbers(_ sender: Any?) {
        UserDefaults.standard.set(!showsLineNumbers, forKey: SourceLineNumbers.preferenceKey)
    }

    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? String else { return }
        UserDefaults.standard.set(choice, forKey: "WritingAppearanceV2")
        applyAppearance(choice)
    }

    @objc private func changeSourceFontSize(_ sender: NSMenuItem) {
        let typography = SourceTypography.shared
        switch sender.tag {
        case 1: typography.setSize(typography.size + 1)
        case -1: typography.setSize(typography.size - 1)
        default: typography.setSize(SourceTypography.defaultSize)
        }
    }

    private func applyAppearance(_ choice: String) {
        switch choice {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
    private func showFind(_ action: NSTextFinder.Action, editor: ManuscriptTextView?) {
        guard let editor else { return }
        editor.window?.makeFirstResponder(editor)
        let item = NSMenuItem()
        item.tag = action.rawValue
        editor.performTextFinderAction(item)
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        if shortcutPanel?.capture(event) == true { return true }
        guard NSApp.modalWindow == nil, let window = event.window ?? NSApp.keyWindow,
              window !== picker?.window, window !== shortcutPanel?.window, window !== snippetPanel?.window,
              window.attachedSheet == nil, let key = KeyStroke(event: event) else {
            endChord()
            return false
        }
        let model = windows.first(where: { $0.window === window })?.model
        let editor = model?.editor
        let editing = editor != nil && window.firstResponder === editor
        if editing, editor?.hasMarkedText() == true { endChord(); return false }
        if !waitingFor.isEmpty {
            let matched = window === chordWindow ? waitingFor.first { $0.1.last == key }?.0 : nil
            endChord()
            if let matched, canPerform(matched, model: model) {
                perform(matched, model: model)
                return true
            }
            if key == KeyStroke("escape") { return true }
        }
        let possibilities = WritingCommand.allCases.flatMap { command -> [(WritingCommand, KeySequence)] in
            guard (!command.sourceOnly || editing), canPerform(command, model: model) else { return [] }
            return (shortcuts.bindings[command] ?? []).filter { $0.first == key }.map { (command, $0) }
        }
        if let command = possibilities.first(where: { $0.1.count == 1 })?.0 {
            if command == .newTableRow,
               editor?.assistance?.isSuggesting == true || editor?.assistance?.isInSnippet == true {
                return true
            }
            perform(command, model: model)
            return true
        }
        if !possibilities.isEmpty, !event.isARepeat {
            waitingFor = possibilities
            chordWindow = window
            chordWorkspace = model
            model?.chordHint = "\(key.display)  等待第二键…"
            chordTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { self?.endChord() }
            }
            return true
        }
        return false
    }

    private func installCLIBridgeFromMenu() {
        do {
            let link = try AcademicSkillManager.installCLISymlink()
            let alert = NSAlert()
            alert.messageText = "已安装 yanye 命令行与 AI 桥接"
            alert.informativeText = "已在 \(link.path) 创建软链接。你可以直接运行 yanye context / yanye audit / yanye mcp 与当前打开的砚页联动。"
            alert.addButton(withTitle: "好的")
            alert.addButton(withTitle: "复制 MCP 配置")
            if alert.runModal() == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(AcademicSkillManager.mcpConfigJSON(), forType: .string)
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func copyMCPConfig(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AcademicSkillManager.mcpConfigJSON(), forType: .string)
        current?.statusMessage = "已复制 MCP 配置 JSON"
    }

    @objc private func showMathSnippets() {
        if snippetPanel == nil { snippetPanel = MathSnippetPanel(store: .shared) }
        snippetPanel?.showWindow(nil)
        snippetPanel?.window?.makeKeyAndOrderFront(nil)
    }

    private func endChord() {
        chordTimeout?.cancel()
        waitingFor = []
        chordWindow = nil
        if chordWorkspace?.chordHint != nil { chordWorkspace?.chordHint = nil }
        chordWorkspace = nil
    }

    private func canPerform(_ command: WritingCommand, model: Workspace?) -> Bool {
        switch command {
        case .new, .open, .shortcuts, .commandPalette, .installCLIBridge: true
        case .close: NSApp.keyWindow != nil
        case .export, .zoomIn, .zoomOut, .fitWidth: model?.canExport == true
        case .typeset, .chooseRecipe: model != nil && model?.buildState != .running
        case .clearBuild: model?.product != nil && model?.buildState != .running
        case .locatePDF: model?.syncDocument != nil
        case .surround: (model?.editor?.selectedRange().length ?? 0) > 0
        default: model != nil
        }
    }

    private func perform(_ command: WritingCommand, model: Workspace?) {
        switch command {
        case .new: show(file: nil)
        case .open: openFile()
        case .close: (model?.window ?? NSApp.keyWindow)?.performClose(nil)
        case .save: _ = model?.save()
        case .export: model?.export()
        case .typeset: model?.compile()
        case .locatePDF: model?.syncToPDF()
        case .showPDF:
            model?.showingPreview = true
            if model?.pdfData == nil { model?.compile() }
        case .clearBuild: model?.clearBuildArtifacts()
        case .log: model?.showingLog = true
        case .academicAudit: model?.showingAcademicAudit.toggle()
        case .installAcademicSkill: _ = model?.installAcademicSkill(target: .agents)
        case .installCLIBridge: installCLIBridgeFromMenu()
        case .outline: model?.showingOutline.toggle()
        case .focusSource: model?.window?.makeFirstResponder(model?.editor)
        case .zoomIn: model?.preview?.changeZoom(increase: true)
        case .zoomOut: model?.preview?.changeZoom(increase: false)
        case .fitWidth: model?.preview?.fitWidth()
        case .find: showFind(.showFindInterface, editor: model?.editor)
        case .replace: showFind(.showReplaceInterface, editor: model?.editor)
        case .goToLine:
            guard let model else { return }
            let alert = NSAlert()
            alert.messageText = "跳转到行"
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 210, height: 24))
            input.placeholderString = "行号"
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
            alert.addButton(withTitle: "跳转")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn, input.integerValue > 0 {
                model.jump(toLine: input.integerValue)
                model.window?.makeFirstResponder(model.editor)
            }
        case .chooseRecipe:
            guard let model else { return }
            let choices = ([model.recipe] + TeXRecipe.options.filter { $0 != model.recipe }).map { recipe in
                WritingPicker.Choice(title: recipe.title, detail: recipe == model.recipe ? "当前" : "") {
                    model.recipe = recipe
                    model.compile()
                }
            }
            showPicker("选择排版方案", prompt: "搜索排版方案", choices: choices, parent: model.window)
        case .quickFile:
            guard let model else { return }
            model.refreshProjectFiles(notify: false)
            let choices = model.files.map { file in
                WritingPicker.Choice(title: model.relativeName(file), detail: file == model.active ? "当前" : "") {
                    if model.openBuffer(file) { model.window?.makeFirstResponder(model.editor) }
                }
            }
            if choices.isEmpty { openFile() }
            else { showPicker("打开项目文件", prompt: "搜索文件名", choices: choices, parent: model.window) }
        case .commandPalette:
            let choices = WritingCommand.allCases.filter { $0 != .commandPalette && canPerform($0, model: model) }.map { action in
                WritingPicker.Choice(title: action.title, detail: shortcuts.bindings[action]?.first?.display ?? "",
                                     searchable: action.rawValue + " " + action.group) { [weak self, weak model] in
                    self?.perform(action, model: model)
                }
            }
            showPicker("命令面板", prompt: "搜索命令", choices: choices, parent: model?.window)
        case .shortcuts:
            if shortcutPanel == nil { shortcutPanel = ShortcutPanel(store: shortcuts) }
            shortcutPanel?.showWindow(nil)
            shortcutPanel?.window?.makeKeyAndOrderFront(nil)
        default:
            guard let model, let editor = model.editor else { return }
            model.window?.makeFirstResponder(editor)
            editor.performWriting(command, model: model)
        }
    }

    private func showPicker(_ title: String, prompt: String, choices: [WritingPicker.Choice], parent: NSWindow?) {
        current?.editor?.assistance?.dismiss()
        picker?.close()
        picker = WritingPicker(title: title, placeholder: prompt, choices: choices, parent: parent)
        picker?.showWindow(nil)
        picker?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func performMenuCommand(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let command = WritingCommand(rawValue: raw) else { return }
        perform(command, model: current)
    }

    private func updateMenuKeys(_ bindings: ShortcutStore.Bindings) {
        for (command, items) in shortcutItems {
            let primary = bindings[command]?.first
            let equivalent = primary?.count == 1 ? primary?.first?.equivalent : nil
            for item in items {
                item.keyEquivalent = equivalent?.0 ?? ""
                item.keyEquivalentModifierMask = equivalent?.1 ?? []
                item.toolTip = primary?.display
            }
        }
        for window in windows { window.updateToolbarHints(bindings) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(performMenuCommand):
            guard let raw = item.representedObject as? String, let command = WritingCommand(rawValue: raw) else { return false }
            if command.sourceOnly, let model = current, model.window?.firstResponder !== model.editor { return false }
            return canPerform(command, model: current)
        case #selector(togglePreview): return current != nil
        case #selector(toggleLineNumbers):
            item.state = showsLineNumbers ? .on : .off
            return true
        case #selector(changeSourceFontSize):
            guard current != nil else { return false }
            let typography = SourceTypography.shared
            switch item.tag {
            case 1: return typography.size < SourceTypography.limits.upperBound
            case -1: return typography.size > SourceTypography.limits.lowerBound
            default: return typography.size != SourceTypography.defaultSize
            }
        case #selector(chooseAppearance):
            let appearance = UserDefaults.standard.string(forKey: "WritingAppearanceV2") ?? "system"
            item.state = (item.representedObject as? String) == appearance ? .on : .off
            return true
        default: return true
        }
    }

    private func installMenus() {
        let main = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                 target: AnyObject? = nil, modifiers: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            menu.addItem(item)
        }
        func addWriting(_ menu: NSMenu, _ command: WritingCommand, title: String? = nil) {
            let item = NSMenuItem(title: title ?? command.title, action: #selector(performMenuCommand(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command.rawValue
            menu.addItem(item)
            shortcutItems[command, default: []].append(item)
        }

        let app = addMenu("砚页")
        add(app, "关于砚页", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
        app.addItem(.separator())
        add(app, "LaTeX 输入规则…", #selector(showMathSnippets), ",", target: self)
        addWriting(app, .shortcuts)
        app.addItem(.separator())
        add(app, "隐藏砚页", #selector(NSApplication.hide(_:)), target: NSApp)
        add(app, "退出砚页", #selector(NSApplication.terminate(_:)), "q", target: NSApp)

        let file = addMenu("文件")
        add(file, "文稿导航", #selector(showLibrary(_:)), target: self)
        addWriting(file, .new)
        addWriting(file, .open, title: "打开…")
        addWriting(file, .quickFile)
        addWriting(file, .close)
        file.addItem(.separator())
        addWriting(file, .save)
        addWriting(file, .export, title: "导出 PDF…")
        file.addItem(.separator())
        add(file, "打开示例文稿", #selector(example), target: self)

        let edit = addMenu("编辑")
        add(edit, "撤销", Selector(("undo:")), "z")
        add(edit, "重做", Selector(("redo:")), "z", modifiers: [.command, .shift])
        edit.addItem(.separator())
        add(edit, "剪切", #selector(NSText.cut(_:)), "x")
        add(edit, "拷贝", #selector(NSText.copy(_:)), "c")
        add(edit, "粘贴", #selector(NSText.paste(_:)), "v")
        add(edit, "全选", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        addWriting(edit, .find, title: "查找…")
        addWriting(edit, .replace, title: "替换…")
        addWriting(edit, .goToLine, title: "跳转到行…")
        edit.addItem(.separator())
        for command: WritingCommand in [.suggest, .syntaxHelp, .comment, .format, .lowercase, .fold, .unfold, .newTableRow] {
            addWriting(edit, command)
        }

        let typeset = addMenu("排版")
        for command: WritingCommand in [.typeset, .chooseRecipe, .locatePDF, .showPDF, .log, .clearBuild] {
            addWriting(typeset, command)
        }

        let academic = addMenu("学术与 AI")
        addWriting(academic, .academicAudit)
        addWriting(academic, .installAcademicSkill)
        academic.addItem(.separator())
        addWriting(academic, .installCLIBridge)
        add(academic, "复制 MCP 配置 JSON", #selector(copyMCPConfig(_:)), target: self)

        let view = addMenu("显示")
        addWriting(view, .commandPalette)
        addWriting(view, .outline)
        add(view, "显示或隐藏 PDF 预览", #selector(togglePreview), target: self)
        add(view, "显示行号", #selector(toggleLineNumbers), target: self)
        view.addItem(.separator())
        addWriting(view, .fitWidth)
        addWriting(view, .zoomIn)
        addWriting(view, .zoomOut)
        view.addItem(.separator())
        let fontItem = NSMenuItem(title: "源稿字号", action: nil, keyEquivalent: "")
        let fontMenu = NSMenu(title: "源稿字号")
        for (title, key, tag) in [("增大字号", "=", 1), ("减小字号", "-", -1), ("恢复默认字号", "0", 0)] {
            let item = NSMenuItem(title: title, action: #selector(changeSourceFontSize(_:)), keyEquivalent: key)
            item.tag = tag
            item.target = self
            item.keyEquivalentModifierMask = [.command, .option]
            fontMenu.addItem(item)
        }
        fontItem.submenu = fontMenu
        view.addItem(fontItem)
        let appearanceItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let appearance = NSMenu(title: "外观")
        for (title, value) in [("跟随系统", "system"), ("浅色", "light"), ("深色", "dark")] {
            let item = NSMenuItem(title: title, action: #selector(chooseAppearance), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            appearance.addItem(item)
        }
        appearanceItem.submenu = appearance
        view.addItem(appearanceItem)

        let window = addMenu("窗口")
        add(window, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "缩放", #selector(NSWindow.performZoom(_:)))
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }
}

@MainActor
final class ManuscriptWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, AIBridgeWindow {
    var bridgeNSWindow: NSWindow? { window }
    private static let sidebar = NSToolbarItem.Identifier("ManuscriptSidebarToggle")
    private static let sync = NSToolbarItem.Identifier("LocateInPDF")
    private static let engine = NSToolbarItem.Identifier("Engine")
    private static let compile = NSToolbarItem.Identifier("Typeset")
    private static let preview = NSToolbarItem.Identifier("Preview")
    private static let audit = NSToolbarItem.Identifier("AcademicAudit")
    private static let export = NSToolbarItem.Identifier("Export")

    let model: Workspace
    var closed: (() -> Void)?
    private var subscriptions: Set<AnyCancellable> = []
    private weak var sidebarControl: NSToolbarItem?
    private weak var typesetButton: NSToolbarItem?
    private weak var typesetControl: NSButton?
    private weak var exportButton: NSToolbarItem?
    private weak var syncButton: NSToolbarItem?
    private weak var auditButton: NSToolbarItem?

    func updateToolbarHints(_ bindings: ShortcutStore.Bindings) {
        func hint(_ title: String, _ command: WritingCommand) -> String {
            guard let key = bindings[command]?.first else { return title }
            return "\(title) · \(key.display)"
        }
        typesetButton?.toolTip = hint("排版文稿", .typeset)
        sidebarControl?.toolTip = hint("显示或隐藏文稿导航", .outline)
        typesetControl?.toolTip = typesetButton?.toolTip
        syncButton?.toolTip = hint("在 PDF 中定位光标", .locatePDF)
        auditButton?.toolTip = hint("学术写作检查与 AI 联动", .academicAudit)
        exportButton?.toolTip = hint("导出 PDF", .export)
    }

    init(file: URL?, example: Bool, template: ManuscriptTemplate = .blank) throws {
        model = try Workspace(file: file, example: example, template: template)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        window.delegate = self
        window.title = model.title
        window.representedURL = model.mainFile
        window.minSize = NSSize(width: 840, height: 530)
        window.tabbingMode = .disallowed
        window.titlebarSeparatorStyle = .line
        window.toolbarStyle = .unified
        let hosting = NSHostingController(rootView: WorkspaceView(model: model))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        if let screen = NSScreen.main?.visibleFrame {
            window.setContentSize(NSSize(width: min(1320, screen.width - 64),
                                         height: min(825, screen.height - 76)))
        }
        let toolbar = NSToolbar(identifier: "ManuscriptToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        model.window = window
        model.$buildState.sink { [weak self] state in
            self?.typesetButton?.isEnabled = state != .running
            self?.typesetControl?.isEnabled = state != .running
        }.store(in: &subscriptions)
        model.$documentPreview.sink { [weak self] preview in
            self?.exportButton?.isEnabled = preview != nil
            self?.syncButton?.isEnabled = preview?.syncDocument != nil
        }.store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { fatalError("Use init(file:example:template:)") }

    func windowShouldClose(_ sender: NSWindow) -> Bool { model.confirmClose() }

    func windowDidBecomeKey(_ notification: Notification) {
        if model.navigation == .files { model.refreshProjectFiles(notify: false) }
    }

    func windowWillClose(_ notification: Notification) {
        model.cleanup()
        closed?()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebar, .flexibleSpace, Self.sync, Self.engine, Self.compile, Self.preview, Self.audit, Self.export]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == Self.engine {
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "排版方案"
            item.image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: "排版方案")
            item.showsIndicator = true
            item.menu = NSMenu()
            item.menu.delegate = self
            for (index, recipe) in TeXRecipe.options.enumerated() {
                let option = NSMenuItem(title: recipe.title, action: #selector(chooseRecipe(_:)), keyEquivalent: "")
                option.target = self
                option.tag = index
                item.menu.addItem(option)
            }
            return item
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        let config: (label: String, symbol: String, action: Selector, tip: String)
        switch identifier {
        case Self.sidebar:
            config = ("文稿导航", "sidebar.left", #selector(outline), "显示或隐藏文稿导航")
            item.isNavigational = true
            item.visibilityPriority = .high
            sidebarControl = item
        case Self.sync:
            config = ("跳转到 PDF", "scope", #selector(sync), "在 PDF 中定位光标")
            item.isEnabled = model.syncDocument != nil
            syncButton = item
        case Self.compile:
            config = ("排版", "play.fill", #selector(compile), "排版文稿")
            item.isEnabled = model.buildState != .running
            if let image = NSImage(systemSymbolName: config.symbol, accessibilityDescription: nil) {
                let button = NSButton(title: config.label, image: image, target: self, action: config.action)
                button.imagePosition = .imageLeading
                button.contentTintColor = PaperPalette.accent
                button.toolTip = config.tip
                button.isEnabled = item.isEnabled
                item.view = button
                typesetControl = button
            }
            typesetButton = item
        case Self.preview: config = ("预览", "rectangle.righthalf.inset.filled", #selector(preview), "显示或隐藏 PDF 预览")
        case Self.audit:
            config = ("学术检查", "checklist", #selector(academicAudit), "显示或隐藏学术写作检查与 AI 联动面板")
            auditButton = item
        case Self.export:
            config = ("导出 PDF", "square.and.arrow.up", #selector(export), "导出 PDF")
            item.isEnabled = model.canExport
            exportButton = item
        default: return nil
        }
        item.autovalidates = false
        item.label = config.label
        item.paletteLabel = config.label
        item.toolTip = config.tip
        item.image = NSImage(systemSymbolName: config.symbol, accessibilityDescription: config.label)
        item.target = self
        item.action = config.action
        return item
    }

    @objc private func outline() { model.showingOutline.toggle() }
    @objc private func preview() { model.showingPreview.toggle() }
    @objc private func academicAudit() { model.showingAcademicAudit.toggle() }
    @objc private func compile() { model.compile() }
    @objc private func export() { model.export() }
    @objc private func sync() { model.syncToPDF() }
    @objc private func chooseRecipe(_ sender: NSMenuItem) {
        model.recipe = TeXRecipe.options[sender.tag]
    }
}

extension ManuscriptWindow: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            item.state = TeXRecipe.options[item.tag] == model.recipe ? .on : .off
        }
    }
}
