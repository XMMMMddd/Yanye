import AppKit
import SwiftUI

enum WritingCommand: String, CaseIterable, Identifiable, Codable {
    case new, open, save, close, export, quickFile, commandPalette, shortcuts
    case find, replace, goToLine, suggest, syntaxHelp, comment, lowercase, format, pipe
    case newTableRow, nextLine, previousLine, selectLine, fold, unfold
    case typeset, chooseRecipe, locatePDF, showPDF, clearBuild, log, academicAudit
    case installAcademicSkill, installCLIBridge, aiWriting, aiDerive
    case outline, git, focusSource, zoomIn, zoomOut, fitWidth
    case promoteSection, demoteSection, item
    case bold, italic, underline, emphasis, roman, typewriter, slanted, smallCaps, normal
    case superscript, subscriptText, mathBold, mathItalic, mathRoman, mathTypewriter
    case mathSans, mathBlackboard, mathCalligraphic, surround

    var id: Self { self }

    var title: String {
        switch self {
        case .new: "新建文稿"
        case .open: "打开文稿"
        case .save: "保存"
        case .close: "关闭窗口"
        case .export: "导出 PDF"
        case .quickFile: "快速打开项目文件"
        case .commandPalette: "显示命令面板"
        case .shortcuts: "键盘快捷键"
        case .find: "查找"
        case .replace: "替换"
        case .goToLine: "跳转到行"
        case .suggest: "显示 LaTeX 补全"
        case .syntaxHelp: "显示语法提示"
        case .comment: "切换行注释"
        case .lowercase: "转为小写"
        case .format: "格式化源稿"
        case .pipe: "插入管道符文本"
        case .newTableRow: "插入 LaTeX 表格行"
        case .nextLine: "在下方插入新行"
        case .previousLine: "在上方插入新行"
        case .selectLine: "选中整行"
        case .fold: "折叠当前环境或章节"
        case .unfold: "展开当前环境或章节"
        case .typeset: "排版文稿"
        case .chooseRecipe: "选择排版方案"
        case .locatePDF: "在 PDF 中定位源稿"
        case .showPDF: "显示 PDF 预览"
        case .clearBuild: "清理排版中间文件"
        case .log: "显示排版日志"
        case .academicAudit: "学术写作检查"
        case .installAcademicSkill: "引入学术写作 Skill 到工作目录"
        case .installCLIBridge: "安装 yanye 命令行与 AI 桥接"
        case .aiWriting: "AI 写作或推导…"
        case .aiDerive: "AI 推导…"
        case .outline: "显示或隐藏文稿导航"
        case .git: "Git 版本控制"
        case .focusSource: "聚焦源稿"
        case .zoomIn: "放大 PDF"
        case .zoomOut: "缩小 PDF"
        case .fitWidth: "PDF 适合宽度"
        case .promoteSection: "提升章节层级"
        case .demoteSection: "降低章节层级"
        case .item: "插入列表项"
        case .bold: "粗体"
        case .italic: "斜体"
        case .underline: "下划线"
        case .emphasis: "强调"
        case .roman: "罗马字体"
        case .typewriter: "等宽字体"
        case .slanted: "倾斜字体"
        case .smallCaps: "小型大写字母"
        case .normal: "恢复默认字体"
        case .superscript: "上标文字"
        case .subscriptText: "下标文字"
        case .mathBold: "数学粗体"
        case .mathItalic: "数学斜体"
        case .mathRoman: "直立数学字体"
        case .mathTypewriter: "数学等宽字体"
        case .mathSans: "数学无衬线字体"
        case .mathBlackboard: "数学黑板粗体"
        case .mathCalligraphic: "数学花体"
        case .surround: "用 LaTeX 命令包裹选中内容"
        }
    }

    var group: String {
        switch self {
        case .new, .open, .save, .close, .export, .quickFile, .installAcademicSkill: "文件"
        case .typeset, .chooseRecipe, .locatePDF, .showPDF, .clearBuild, .log, .academicAudit, .zoomIn, .zoomOut, .fitWidth: "排版与预览"
        case .commandPalette, .shortcuts, .outline, .git, .focusSource, .installCLIBridge: "窗口"
        case .promoteSection, .demoteSection, .item, .bold, .italic, .underline, .emphasis, .roman, .typewriter,
             .slanted, .smallCaps, .normal, .superscript, .subscriptText, .mathBold, .mathItalic, .mathRoman,
             .mathTypewriter, .mathSans, .mathBlackboard, .mathCalligraphic, .surround: "LaTeX 写作"
        default: "源稿编辑"
        }
    }

    var sourceOnly: Bool { ["源稿编辑", "LaTeX 写作"].contains(group) && self != .find && self != .replace && self != .goToLine }

    var wrapper: String? {
        switch self {
        case .bold: "textbf"
        case .italic: "textit"
        case .underline: "underline"
        case .emphasis: "emph"
        case .roman: "textrm"
        case .typewriter: "texttt"
        case .slanted: "textsl"
        case .smallCaps: "textsc"
        case .normal: "textnormal"
        case .superscript: "textsuperscript"
        case .subscriptText: "textsubscript"
        case .mathBold: "mathbf"
        case .mathItalic: "mathit"
        case .mathRoman: "mathrm"
        case .mathTypewriter: "mathtt"
        case .mathSans: "mathsf"
        case .mathBlackboard: "mathbb"
        case .mathCalligraphic: "mathcal"
        default: nil
        }
    }

    static let vscode: [String: WritingCommand] = [
        "workbench.action.files.newUntitledFile": .new, "workbench.action.files.openFile": .open,
        "workbench.action.files.save": .save, "workbench.action.closeActiveEditor": .close,
        "workbench.action.quickOpen": .quickFile, "workbench.action.showCommands": .commandPalette,
        "workbench.action.openGlobalKeybindings": .shortcuts, "actions.find": .find,
        "editor.action.startFindReplaceAction": .replace, "workbench.action.gotoLine": .goToLine,
        "editor.action.triggerSuggest": .suggest, "editor.action.triggerParameterHints": .syntaxHelp,
        "editor.action.showHover": .syntaxHelp, "editor.action.commentLine": .comment,
        "editor.action.transformToLowercase": .lowercase, "editor.action.formatDocument": .format,
        "editor.action.insertLineAfter": .nextLine, "editor.action.insertLineBefore": .previousLine,
        "expandLineSelection": .selectLine, "editor.fold": .fold, "editor.unfold": .unfold,
        "workbench.action.toggleSidebarVisibility": .outline, "workbench.action.focusFirstEditorGroup": .focusSource,
        "latex-workshop.build": .typeset, "latex-workshop.recipes": .chooseRecipe, "latex-workshop.synctex": .locatePDF,
        "latex-workshop.view": .showPDF, "latex-workshop.clean": .clearBuild, "latex-workshop.log": .log,
        "latex-workshop.promote-sectioning": .promoteSection, "latex-workshop.demote-sectioning": .demoteSection,
        "latex-workshop.shortcut.item": .item, "latex-workshop.surround": .surround,
        "latex-workshop.shortcut.textbf": .bold, "latex-workshop.shortcut.textit": .italic,
        "latex-workshop.shortcut.underline": .underline, "latex-workshop.shortcut.emph": .emphasis,
        "latex-workshop.shortcut.textrm": .roman, "latex-workshop.shortcut.texttt": .typewriter,
        "latex-workshop.shortcut.textsl": .slanted, "latex-workshop.shortcut.textsc": .smallCaps,
        "latex-workshop.shortcut.textnormal": .normal, "latex-workshop.shortcut.textsuperscript": .superscript,
        "latex-workshop.shortcut.textsubscript": .subscriptText, "latex-workshop.shortcut.mathbf": .mathBold,
        "latex-workshop.shortcut.mathit": .mathItalic, "latex-workshop.shortcut.mathrm": .mathRoman,
        "latex-workshop.shortcut.mathtt": .mathTypewriter, "latex-workshop.shortcut.mathsf": .mathSans,
        "latex-workshop.shortcut.mathbb": .mathBlackboard, "latex-workshop.shortcut.mathcal": .mathCalligraphic
    ]
}

struct KeyStroke: Codable, Hashable {
    let key: String
    let modifiers: Int

    private static let cmd = 1
    private static let shift = 2
    private static let alt = 4
    private static let ctrl = 8

    init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let key = parts.last, !key.isEmpty else { return nil }
        let names = ["cmd": Self.cmd, "shift": Self.shift, "alt": Self.alt, "ctrl": Self.ctrl]
        var flags = 0
        for part in parts.dropLast() {
            guard let modifier = names[part] else { return nil }
            flags |= modifier
        }
        let aliases = ["oem_minus": "-", "esc": "escape", "left": "left", "right": "right", "return": "enter"]
        self.key = aliases[key] ?? key
        modifiers = flags
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        modifiers = (flags.contains(.command) ? Self.cmd : 0) |
            (flags.contains(.shift) ? Self.shift : 0) |
            (flags.contains(.option) ? Self.alt : 0) |
            (flags.contains(.control) ? Self.ctrl : 0)
        let specials: [UInt16: String] = [
            36: "enter", 76: "enter", 48: "tab", 49: "space", 51: "backspace", 53: "escape",
            117: "delete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
            123: "left", 124: "right", 125: "down", 126: "up",
            122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
            98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12"
        ]
        if let special = specials[event.keyCode] {
            key = special
        } else {
            let base = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
            guard !base.isEmpty else { return nil }
            key = base.lowercased()
        }
    }

    var display: String {
        let symbols = ["enter": "↩", "space": "空格", "tab": "⇥", "escape": "⎋", "left": "←",
                       "right": "→", "up": "↑", "down": "↓", "backspace": "⌫", "delete": "⌦"]
        return (modifiers & Self.ctrl != 0 ? "⌃" : "") + (modifiers & Self.alt != 0 ? "⌥" : "") +
            (modifiers & Self.shift != 0 ? "⇧" : "") + (modifiers & Self.cmd != 0 ? "⌘" : "") +
            (symbols[key] ?? key.uppercased())
    }

    var canStartBinding: Bool {
        modifiers & (Self.cmd | Self.alt | Self.ctrl) != 0 ||
            (key.hasPrefix("f") && Int(key.dropFirst()) != nil)
    }

    var lineBookmark: (number: Int, setting: Bool)? {
        guard key.utf8.count == 1, let number = Int(key),
              modifiers == Self.cmd || modifiers == (Self.cmd | Self.alt) else { return nil }
        return (number, modifiers == (Self.cmd | Self.alt))
    }

    var equivalent: (String, NSEvent.ModifierFlags)? {
        let special = ["enter": "\r", "space": " ", "tab": "\t", "escape": "\u{1B}"]
        let character = special[key] ?? key
        guard character.count == 1 else { return nil }
        var flags: NSEvent.ModifierFlags = []
        if modifiers & Self.cmd != 0 { flags.insert(.command) }
        if modifiers & Self.shift != 0 { flags.insert(.shift) }
        if modifiers & Self.alt != 0 { flags.insert(.option) }
        if modifiers & Self.ctrl != 0 { flags.insert(.control) }
        return (character, flags)
    }
}

typealias KeySequence = [KeyStroke]

extension Array where Element == KeyStroke {
    init?(binding text: String) {
        let parts = text.split(whereSeparator: \.isWhitespace)
        self = parts.compactMap { KeyStroke(String($0)) }
        if isEmpty || count != parts.count { return nil }
    }

    var display: String { map(\.display).joined(separator: "  ") }

    func conflicts(with other: KeySequence) -> Bool {
        !isEmpty && !other.isEmpty && (starts(with: other) || other.starts(with: self))
    }
}

@MainActor
final class ShortcutStore: ObservableObject {
    typealias Bindings = [WritingCommand: [KeySequence]]

    private static let buildKey = [KeyStroke("cmd+shift+enter")!]
    private static let deriveKey = [KeyStroke("cmd+shift+d")!]

    static let starter: Bindings = {
        let settings: [WritingCommand: String] = [
            .new: "cmd+n", .open: "cmd+o", .save: "cmd+s", .close: "cmd+w", .export: "cmd+e",
            .quickFile: "cmd+p", .commandPalette: "cmd+shift+p", .shortcuts: "cmd+k cmd+s",
            .find: "cmd+f", .replace: "cmd+alt+f", .goToLine: "ctrl+g", .suggest: "ctrl+space",
            .syntaxHelp: "cmd+shift+space", .comment: "alt+c", .lowercase: "cmd+h", .format: "shift+alt+f",
            .pipe: "alt+.", .newTableRow: "cmd+enter",
            .selectLine: "cmd+l cmd+l", .fold: "cmd+k cmd+[", .unfold: "cmd+1",
            .typeset: "cmd+shift+l", .chooseRecipe: "cmd+shift+alt+l", .locatePDF: "cmd+alt+w",
            .showPDF: "cmd+alt+v", .clearBuild: "cmd+alt+c", .log: "cmd+shift+alt+o", .academicAudit: "cmd+shift+a",
            .outline: "cmd+b", .git: "ctrl+shift+g", .zoomIn: "cmd+=", .zoomOut: "cmd+-", .fitWidth: "cmd+0",
            .promoteSection: "cmd+alt+[", .demoteSection: "cmd+alt+]", .item: "cmd+l cmd+enter",
            .bold: "cmd+l cmd+b", .italic: "cmd+l cmd+i", .underline: "cmd+l cmd+u", .emphasis: "cmd+l cmd+e",
            .roman: "cmd+l cmd+r", .typewriter: "cmd+l cmd+t", .slanted: "cmd+l cmd+s", .smallCaps: "cmd+l cmd+c",
            .normal: "cmd+l cmd+n", .superscript: "cmd+l cmd+6", .subscriptText: "cmd+l cmd+-",
            .mathBold: "ctrl+shift+m cmd+b", .mathItalic: "ctrl+shift+m cmd+i",
            .mathRoman: "ctrl+shift+m cmd+r", .mathTypewriter: "ctrl+shift+m cmd+t",
            .mathSans: "ctrl+shift+m cmd+s", .mathBlackboard: "ctrl+shift+m cmd+shift+b",
            .mathCalligraphic: "ctrl+shift+m cmd+c", .surround: "cmd+l cmd+w"
        ]
        var result = settings.compactMapValues { KeySequence(binding: $0).map { [$0] } }
        func alias(_ command: WritingCommand, _ key: String) {
            if let sequence = KeySequence(binding: key) { result[command, default: []].append(sequence) }
        }
        result[.typeset, default: []].insert(buildKey, at: 0)
        result[.aiDerive] = [deriveKey]
        alias(.typeset, "cmd+alt+b")
        alias(.locatePDF, "cmd+alt+j")
        alias(.syntaxHelp, "cmd+k cmd+i")
        alias(.outline, "cmd+alt+x")
        return result
    }()

    static let shared = ShortcutStore()
    @Published private(set) var bindings: Bindings
    @Published var recording: WritingCommand?
    @Published var captured: KeySequence = []
    @Published var message: String?
    let discovered: String?
    private let defaults: Bindings
    private let preferences: UserDefaults
    private let preference = "WritingShortcuts.v2"

    init(preferences: UserDefaults = .standard, loadVSCode: Bool = true) {
        self.preferences = preferences
        var initial = Self.starter
        let imports = loadVSCode ? VSCodeBindings.localProfiles() : []
        for data in imports { _ = VSCodeBindings.apply(data, to: &initial) }
        if let index = initial[.typeset]?.firstIndex(of: Self.buildKey) {
            initial[.typeset]?.remove(at: index)
            initial[.typeset]?.insert(Self.buildKey, at: 0)
        }
        discovered = imports.isEmpty ? nil : (imports.count > 1 ? "VS Code · LaTeX 配置档" : "VS Code · 用户键位")
        defaults = initial
        if let data = preferences.data(forKey: preference),
           let stored = try? JSONDecoder().decode(Bindings.self, from: data) {
            bindings = Self.addDeriveDefault(to: stored)
        } else if let data = preferences.data(forKey: "WritingShortcuts.v1"),
                  var stored = try? JSONDecoder().decode(Bindings.self, from: data) {
            let oldBuildKeys = initial[.typeset]?.filter { $0 != Self.buildKey }
            if initial[.typeset]?.first == Self.buildKey, stored[.typeset] == oldBuildKeys {
                if stored[.previousLine] == [Self.buildKey] { stored.removeValue(forKey: .previousLine) }
                if !stored.values.joined().contains(where: { $0.conflicts(with: Self.buildKey) }) {
                    stored[.typeset]?.insert(Self.buildKey, at: 0)
                }
            }
            bindings = Self.addDeriveDefault(to: stored)
            persist()
        } else {
            bindings = initial
        }
    }

    private static func addDeriveDefault(to stored: Bindings) -> Bindings {
        guard stored[.aiDerive] == nil,
              !stored.values.joined().contains(where: { $0.conflicts(with: deriveKey) }) else { return stored }
        var result = stored
        result[.aiDerive] = [deriveKey]
        return result
    }

    func set(_ command: WritingCommand, sequence: KeySequence) {
        if let first = sequence.first, !first.canStartBinding {
            message = "第一键请使用 ⌘、⌥ 或 ⌃ 组合键，也可以使用 F1 到 F12。"
            return
        }
        if let conflict = WritingCommand.allCases.first(where: { other in
            other != command && (bindings[other] ?? []).contains { $0.conflicts(with: sequence) }
        }) {
            message = "\(sequence.display) 已用于「\(conflict.title)」。先修改或清除该命令的键位。"
            return
        }
        bindings[command] = sequence.isEmpty ? [] : [sequence]
        recording = nil
        captured = []
        message = nil
        persist()
    }

    func reset() {
        bindings = defaults
        recording = nil
        captured = []
        message = nil
        persist()
    }

    func importBindings(from url: URL) {
        guard let data = try? Data(contentsOf: url), VSCodeBindings.parse(data) != nil else {
            message = "这个文件不是有效的 VS Code keybindings.json。"
            return
        }
        var result = bindings
        let count = VSCodeBindings.apply(data, to: &result)
        bindings = result
        message = "应用了 \(count) 条适用于砚页的规则。"
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(bindings) { preferences.set(data, forKey: preference) }
    }
}

enum VSCodeBindings {
    struct Entry: Decodable {
        let key: String
        let command: String
        let when: String?
        let args: Arguments?

        private enum CodingKeys: CodingKey { case key, command, when, args }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            key = try fields.decode(String.self, forKey: .key)
            command = try fields.decode(String.self, forKey: .command)
            when = try? fields.decode(String.self, forKey: .when)
            args = try? fields.decode(Arguments.self, forKey: .args)
        }
    }

    struct Arguments: Decodable {
        var text: String?
        var snippet: String?
        var commands: [String]?
    }

    static func localProfiles() -> [Data] {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Code/User", isDirectory: true)
        let state = root.appendingPathComponent("globalStorage/storage.json")
        var files = [root.appendingPathComponent("keybindings.json")]
        if let data = try? Data(contentsOf: state),
           let storage = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let profiles = storage["userDataProfiles"] as? [[String: Any]],
           let profile = profiles.first(where: { ($0["name"] as? String)?.localizedCaseInsensitiveCompare("LaTeX") == .orderedSame }),
           let location = profile["location"] as? String,
           !location.isEmpty, !location.contains("/"), location != ".", location != ".." {
            files.append(root.appendingPathComponent("profiles/\(location)/keybindings.json"))
        }
        return files.compactMap { try? Data(contentsOf: $0) }.filter { parse($0) != nil }
    }

    static func parse(_ data: Data) -> [Entry]? {
        guard let input = String(data: data, encoding: .utf8) else { return nil }
        // JSONC comments and trailing commas are legal in VS Code keybinding files.
        let tokens = try! NSRegularExpression(pattern: #"(?s)"(?:\\.|[^"\\])*"|//[^\r\n]*|/\*.*?\*/"#)
        let stripped = NSMutableString(string: input)
        for match in tokens.matches(in: input, range: NSRange(location: 0, length: stripped.length)).reversed()
            where stripped.substring(with: match.range).hasPrefix("/") {
            stripped.replaceCharacters(in: match.range, with: " ")
        }
        let unfinished = stripped as String
        let commas = try! NSRegularExpression(pattern: #"(?s)"(?:\\.|[^"\\])*"|(,)(?=\s*[\]}])"#)
        for match in commas.matches(in: unfinished, range: NSRange(location: 0, length: stripped.length)).reversed()
            where match.range(at: 1).location != NSNotFound {
            stripped.deleteCharacters(in: match.range(at: 1))
        }
        return try? JSONDecoder().decode([Entry].self, from: Data((stripped as String).utf8))
    }

    @discardableResult
    static func apply(_ data: Data, to bindings: inout [WritingCommand: [KeySequence]]) -> Int {
        var applied = 0
        for entry in parse(data) ?? [] {
            let when = entry.when ?? ""
            if when.range(of: #"(?i)\b(python|markdown|rmd|jupyter|notebookEditorFocused|notebookCellType|searchInputBoxFocus|compositeNotebook)\b"#, options: .regularExpression) != nil {
                continue
            }
            if when.range(of: #"editorLangId\s*==\s*['"]?r['"]?(?:\s|$)"#, options: .regularExpression) != nil { continue }
            let removing = entry.command.hasPrefix("-")
            let name = removing ? String(entry.command.dropFirst()) : entry.command
            var command = WritingCommand.vscode[name]
            if name == "runCommands", entry.args?.commands?.contains("editor.action.formatDocument") == true { command = .format }
            if name == "type", when.contains("latex"), entry.args?.text == "\\\\\n    & " { command = .newTableRow }
            if name == "editor.action.insertSnippet", entry.args?.snippet == " %>% " { command = .pipe }
            guard let command, let sequence = KeySequence(binding: entry.key), sequence.count <= 2,
                  removing || sequence.first?.canStartBinding == true else { continue }
            if removing {
                bindings[command]?.removeAll { $0 == sequence }
            } else {
                for other in WritingCommand.allCases where other != command {
                    bindings[other]?.removeAll { $0.conflicts(with: sequence) }
                }
                bindings[command]?.removeAll { $0.conflicts(with: sequence) }
                bindings[command, default: []].insert(sequence, at: 0)
            }
            applied += 1
        }
        return applied
    }
}
