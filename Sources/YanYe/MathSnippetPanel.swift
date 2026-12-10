import AppKit
import SwiftUI

@MainActor
final class MathSnippetPanel: NSWindowController {
    init(store: MathSnippetStore) {
        let host = NSHostingController(rootView: MathSnippetPreferences(store: store))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 690),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "LaTeX 输入规则"
        window.contentViewController = host
        window.minSize = NSSize(width: 690, height: 460)
        window.isReleasedWhenClosed = false
        if let screen = NSScreen.main?.visibleFrame {
            window.setContentSize(NSSize(width: min(940, screen.width - 64), height: min(690, screen.height - 64)))
        }
        super.init(window: window)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("Use init(store:)") }
}

@MainActor
private final class MathSnippetSettingsState: ObservableObject {
    @Published var query = ""
    @Published var filter: SnippetMode?
    @Published var selection: String?
    @Published var draft: MathSnippetRule?
    @Published var testText = ""
    @Published var testMode = SnippetMode.inlineMath
    @Published var testEnvironment = ""
    @Published var confirmingRemoval = false
    @Published var drafts: [String: MathSnippetRule] = [:]

    init(first: MathSnippetRule?) {
        selection = first?.id
        draft = first
        if let first { testMode = SnippetMode.allCases.first { first.modes.contains($0) } ?? .inlineMath }
    }
}

private struct MathSnippetPreferences: View {
    @ObservedObject var store: MathSnippetStore
    @StateObject private var state: MathSnippetSettingsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: MathSnippetStore) {
        self.store = store
        _state = StateObject(wrappedValue: MathSnippetSettingsState(first: store.rules.first))
    }

    private var visibleRules: [MathSnippetRule] {
        let search = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.rules.filter { rule in
            (state.filter.map { rule.modes.contains($0) } ?? true) &&
                (search.isEmpty || [rule.trigger, rule.replacement, rule.note, rule.environments].contains {
                    $0.localizedCaseInsensitiveContains(search)
                })
        }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 9) {
                    PanelSearchField(prompt: "搜索规则", text: $state.query)
                    HStack {
                        Picker("模式", selection: $state.filter) {
                            Text("所有模式").tag(nil as SnippetMode?)
                            ForEach(SnippetMode.allCases) { mode in Text(mode.title).tag(Optional(mode)) }
                        }
                        .labelsHidden()
                        .accessibilityLabel("筛选生效模式")
                        Spacer()
                        Button(action: newRule) {
                            Label("新建规则", systemImage: "plus")
                        }
                        .labelStyle(.iconOnly)
                        .help("新建规则")
                    }
                }
                .padding(12)
                .background(Color(nsColor: PaperPalette.chrome))
                Divider()
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visibleRules) { rule in
                            Button {
                                state.selection = rule.id
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.trigger)
                                        .font(.system(.body, design: .monospaced))
                                        .lineLimit(1)
                                    Text(rule.note.isEmpty ? rule.modeLabel : rule.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background {
                                    if state.selection == rule.id {
                                        RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: PaperPalette.activeRow))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .opacity(rule.enabled ? 1 : 0.54)
                            .accessibilityAddTraits(state.selection == rule.id ? .isSelected : [])
                        }
                    }
                    .padding(8)
                }
                .background(Color(nsColor: PaperPalette.sidebar))
                .yanyeSoftTopScrollEdge()
                .overlay {
                    if visibleRules.isEmpty {
                        ContentUnavailableView("没有匹配的规则", systemImage: "magnifyingglass")
                    }
                }
                PaneStatusBar {
                    Text("\(visibleRules.count) 条规则")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .animation(reduceMotion ? nil : .smooth, value: visibleRules.count)
            }
            .frame(minWidth: 220, idealWidth: 270, maxWidth: 330)

            if let draft = Binding($state.draft) {
                editor(draft)
                    .frame(minWidth: 450)
            } else {
                ContentUnavailableView("选择或新建一条规则", systemImage: "text.badge.plus")
                    .frame(minWidth: 450, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .tint(Color(nsColor: PaperPalette.accent))
        .onChange(of: state.selection) { _, _ in loadSelection() }
    }

    private func editor(_ rule: Binding<MathSnippetRule>) -> some View {
        let value = rule.wrappedValue
        let saved = store.rules.first { $0.id == value.id }
        return VStack(spacing: 0) {
            Form {
                Section("触发") {
                    TextField("触发词", text: rule.trigger, prompt: Text("例如 @theta"))
                        .font(.system(.body, design: .monospaced))
                    if value.visual {
                        LabeledContent("展开方式", value: "选中文字后输入触发键")
                    } else {
                        Picker("展开方式", selection: rule.activation) {
                            ForEach(SnippetActivation.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    DisclosureGroup("匹配选项") {
                        Toggle("使用正则表达式", isOn: rule.regex)
                        Toggle("只匹配完整词", isOn: rule.wholeWord)
                        TextField("优先级", value: rule.priority, format: .number)
                            .help("优先级高的规则先匹配。同级优先匹配较长的触发词。")
                    }
                }

                Section("替换") {
                    Picker("类型", selection: rule.generation) {
                        ForEach(MathSnippetRule.Generation.allCases) { Text($0.title).tag($0) }
                    }
                    if value.generation == .template {
                        TextEditor(text: rule.replacement)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 84)
                            .accessibilityLabel("替换后的 LaTeX")
                        Text("$0、$1 是 Tab 停靠位。使用 ${0:x} 预填内容、[[0]] 引用正则分组、${VISUAL} 包裹选区。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("第一个正则分组指定矩阵阶数。")
                            .foregroundStyle(.secondary)
                    }
                    TextField("说明", text: rule.note, prompt: Text("可选"))
                }

                Section("生效环境") {
                    HStack(spacing: 18) {
                        ForEach(SnippetMode.allCases) { mode in
                            Toggle(mode.title, isOn: Binding(
                                get: { rule.wrappedValue.modes.contains(mode) },
                                set: { enabled in
                                    if enabled { rule.wrappedValue.modes.insert(mode) }
                                    else { rule.wrappedValue.modes.remove(mode) }
                                }
                            ))
                        }
                    }
                    .toggleStyle(.checkbox)
                    HStack {
                        TextField("仅在这些环境中生效", text: rule.environments, prompt: Text("留空表示不限"))
                        Menu {
                            ForEach(["align", "align*", "equation", "equation*", "gather", "pmatrix", "bmatrix",
                                     "cases", "array", "proof", "theorem", "itemize", "enumerate", "tabular"], id: \.self) { name in
                                Button(name) {
                                    let current = rule.wrappedValue.environments
                                    rule.wrappedValue.environments = current.isEmpty ? name : current + ", " + name
                                }
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .fixedSize()
                        .help("添加 LaTeX 环境")
                    }
                }

                Section("试运行") {
                    Picker("测试模式", selection: $state.testMode) {
                        ForEach(SnippetMode.allCases) { Text($0.title).tag($0) }
                    }
                    if !value.environments.isEmpty {
                        TextField("测试环境", text: $state.testEnvironment, prompt: Text("例如 align"))
                    }
                    TextField(value.visual ? "测试选区" : "测试输入", text: $state.testText,
                              prompt: Text(value.visual ? "输入要包裹的文字" : "输入以触发词结尾的文字"))
                        .font(.system(.body, design: .monospaced))
                    if let output = test(value) {
                        Text(output)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityLabel("试运行结果")
                    } else if !state.testText.isEmpty {
                        Text("当前输入或环境未匹配").foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            PaneStatusBar {
                Toggle("启用", isOn: rule.enabled)
                    .toggleStyle(.switch)
                if saved != nil {
                    Button(role: .destructive) { state.confirmingRemoval = true } label: {
                        Label("删除规则", systemImage: "trash")
                    }
                    .labelStyle(.iconOnly)
                    .help("删除规则")
                }
                Spacer()
                if let error = value.validationMessage, saved != nil || !value.trigger.isEmpty {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Button("保存规则") {
                    store.save(value)
                    state.drafts.removeValue(forKey: value.id)
                    state.selection = value.id
                }
                .yanyeProminentGlassButton()
                .keyboardShortcut(.defaultAction)
                .disabled(value.validationMessage != nil || saved == value)
            }
        }
        .alert("删除这条规则？", isPresented: $state.confirmingRemoval) {
            Button("删除", role: .destructive) {
                store.remove(value.id)
                state.drafts.removeValue(forKey: value.id)
                state.draft = nil
                state.selection = visibleRules.first?.id
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: value) { _, updated in
            if store.rules.first(where: { $0.id == updated.id }) != updated { state.drafts[updated.id] = updated }
        }
    }

    private func newRule() {
        state.selection = nil
        let rule = MathSnippetRule(modes: state.filter.map { [$0] } ?? [.inlineMath, .displayMath])
        state.draft = rule
        state.testText = ""
        state.testMode = state.filter ?? .inlineMath
        state.testEnvironment = ""
    }

    private func loadSelection() {
        guard let selection = state.selection, let rule = state.drafts[selection] ?? store.rules.first(where: { $0.id == selection }) else { return }
        state.draft = rule
        state.testText = ""
        state.testMode = SnippetMode.allCases.first { rule.modes.contains($0) } ?? .inlineMath
        state.testEnvironment = ""
    }

    private func test(_ rule: MathSnippetRule) -> String? {
        guard !state.testText.isEmpty, let compiled = CompiledMathSnippet(rule) else { return nil }
        let input = state.testText as NSString
        let scope = SnippetScope(mode: state.testMode, environments: Set(state.testEnvironment.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)))
        let selection = rule.visual ? NSRange(location: 0, length: input.length) : NSRange(location: input.length, length: 0)
        let key = rule.visual ? rule.trigger : (rule.activation == .automatic ? state.testText.last.map(String.init) : nil)
        let command = SnippetInput.tabCommand(in: input, at: selection.location, key: key)
        guard !SnippetInput.isLiteral(in: input, selection: selection, key: key),
              let match = compiled.match(in: input, selection: selection, key: key, scope: scope, commandAtCaret: command) else { return nil }
        return input.replacingCharacters(in: match.range, with: match.snippet.text)
    }
}
