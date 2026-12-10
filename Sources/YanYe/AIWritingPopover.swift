import AppKit
import SwiftUI
import WebKit

struct AIWritingPopover: View {
    static let width: CGFloat = 374
    @ObservedObject var controller: AIWriting
    let job: AIWriting.Job
    @StateObject private var state = Draft()
    @FocusState private var promptFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private final class Draft: ObservableObject {
        @Published var answer = ""
        @Published var formulaIndex = 0
        @Published var expanded = false
    }

    private var current: AIWriting.Job { controller.jobs.first { $0.id == job.id } ?? job }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label(current.status, systemImage: current.symbol).font(.headline)
                Spacer()
                Button { controller.discard(job.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("关闭 AI 建议")
            }
            if current.isStale {
                Label("原位置或推导依据已变化，请用新内容重新发起。", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch current.phase {
            case .composing: compose(question: nil)
            case .waiting:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在等待 Magpie 回复…").foregroundStyle(.secondary)
                    Spacer()
                    Button("取消请求") { controller.discard(job.id) }
                }
            case .failed(let error):
                Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                if !current.isStale, !current.instruction.isEmpty {
                    Button("重试") { controller.send(job.id, instruction: current.instruction, formulaIndex: current.formulaIndex) }
                }
            case .result(let reply):
                if let question = reply.question { compose(question: question) }
                else if let latex = reply.latex { result(latex, full: reply.fullLatex) }
            }
        }
        .padding(15)
        .frame(width: Self.width)
        .background(Color(nsColor: PaperPalette.floating))
        .tint(Color(nsColor: PaperPalette.accent))
        .defaultFocus($promptFocused, true)
        .onAppear { state.formulaIndex = job.formulaIndex }
    }

    @ViewBuilder private func compose(question: String?) -> some View {
        if let question {
            Text(question).fixedSize(horizontal: false, vertical: true)
        } else if !current.context.original.isEmpty {
            Text(current.context.original)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        if current.action == .continueWriting, !current.formulas.isEmpty {
            Picker("参考公式", selection: $state.formulaIndex) {
                ForEach(Array(current.formulas.enumerated()), id: \.offset) { index, anchor in
                    Text(anchor.original.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(47))
                        .tag(index)
                }
                Text("仅使用光标前的文字").tag(current.formulas.count)
            }
            .pickerStyle(.menu)
        }
        TextField(question == nil ? current.action.promptPlaceholder : "补充变量、条件或取值范围", text: $state.answer)
            .textFieldStyle(.roundedBorder)
            .focused($promptFocused)
            .disabled(current.isStale)
            .onSubmit { submit(question: question) }
        HStack {
            Text("将此处的内容和指令发给 Magpie")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(question == nil ? "发送" : "继续") { submit(question: question) }
                .yanyeProminentGlassButton()
                .keyboardShortcut(.defaultAction)
                .disabled(current.isStale || state.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submit(question: String?) {
        let answer = state.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, !current.isStale else { return }
        if let question { controller.clarify(current, question: question, answer: answer, formulaIndex: state.formulaIndex) }
        else { controller.send(job.id, instruction: answer, formulaIndex: state.formulaIndex) }
    }

    @ViewBuilder private func result(_ latex: String, full: String?) -> some View {
        let original = current.action.replacesSelection ? current.context.original : ""
        let showingFull = state.expanded && full != nil
        let displayed = showingFull ? full ?? latex : latex
        let primary = current.action.replacesSelection ? "替换选区" : current.action == .derive
            ? (showingFull ? "插入完整推导" : "插入结论") : "插入接写"
        let isMath = current.action == .derive || current.inMath ||
            (current.action == .continueWriting && !TeXMathMap(latex).regions.isEmpty)
        if isMath {
            Text("AI 推导 · 未经计算核验").font(.caption).foregroundStyle(.secondary)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                if !original.isEmpty {
                    sourceBlock("原文", text: difference(original, against: latex, removed: true))
                    sourceBlock("建议", text: difference(latex, against: original, removed: false))
                } else if isMath {
                    mathResult(displayed)
                } else {
                    Text(displayed)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(9)
            .background(Color(nsColor: PaperPalette.source), in: RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxHeight: isMath ? (state.expanded ? 310 : 220) : state.expanded ? 235 : original.isEmpty ? 86 : 159)
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            if full != nil || latex.count > 220 || original.count > 220 {
                Button(state.expanded ? "收起" : full == nil ? "展开" : "展开推导") {
                    withAnimation(reduceMotion ? nil : .smooth) { state.expanded.toggle() }
                }
            }
            Spacer()
            Menu {
                if current.action.replacesSelection {
                    Button("插在下方") { controller.apply(current, latex: latex, below: true) }
                        .disabled(current.isStale)
                }
                if let full {
                    Button(showingFull ? "插入结论" : "插入完整推导") {
                        controller.apply(current, latex: showingFull ? latex : full)
                    }.disabled(current.isStale)
                }
                Button("复制 LaTeX") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayed, forType: .string)
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("更多建议操作")
            Button(primary) { controller.apply(current, latex: displayed) }
                .yanyeProminentGlassButton()
                .keyboardShortcut(.defaultAction)
                .disabled(current.isStale)
        }
    }

    @ViewBuilder private func mathResult(_ latex: String) -> some View {
        if current.inMath {
            formula(latex)
        } else {
            let parts = mathParts(latex)
            ForEach(parts.indices, id: \.self) { index in
                let part = parts[index]
                if part.display { formula(part.text) }
                else {
                    Text(part.text).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func formula(_ expression: String) -> some View {
        let rows = expression.components(separatedBy: "\n").filter { $0.hasSuffix("\\\\") }.count + 1
        return AIWritingFormulaPreview(formula: expression).frame(height: min(160, 61 + CGFloat(rows - 1) * 32))
            .accessibilityLabel("推导结论公式预览")
    }

    private func mathParts(_ latex: String) -> [(text: String, display: Bool)] {
        let source = latex as NSString
        var offset = 0
        var parts: [(String, Bool)] = []
        for region in TeXMathMap(latex).regions {
            guard let closing = region.closing, region.isDisplay else { continue }
            let prose = source.substring(with: NSRange(location: offset, length: region.opening.location - offset))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !prose.isEmpty { parts.append((prose, false)) }
            parts.append((region.expression(in: source), true))
            offset = NSMaxRange(closing)
        }
        let remaining = source.substring(from: offset).trimmingCharacters(in: .whitespacesAndNewlines)
        if !remaining.isEmpty { parts.append((remaining, false)) }
        return parts
    }

    private func sourceBlock(_ title: String, text: AttributedString) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func difference(_ value: String, against other: String, removed: Bool) -> AttributedString {
        guard value.count <= 1_200, other.count <= 1_200 else { return AttributedString(value) }
        let changes = value.difference(from: other)
        let offsets = Set(changes.insertions.compactMap { change -> Int? in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        var result = AttributedString()
        for (offset, character) in value.enumerated() {
            var piece = AttributedString(String(character))
            if offsets.contains(offset) {
                piece.foregroundColor = removed ? Color(nsColor: .systemRed) : Color(nsColor: PaperPalette.accent)
                if removed { piece.strikethroughStyle = .single }
                else { piece.inlinePresentationIntent = .stronglyEmphasized }
            }
            result += piece
        }
        return result
    }

}

enum AIWritingPopoverPlacement: CaseIterable {
    case right, below, above, left

    func inView(flipped: Bool) -> NSRectEdge {
        switch self {
        case .right: .maxX
        case .left: .minX
        case .above: flipped ? .minY : .maxY
        case .below: flipped ? .maxY : .minY
        }
    }

    static func edge(anchor: NSRect, viewport: NSRect, screen: NSRect, size: NSSize) -> Self {
        // Allow space for AppKit's attachment arrow and screen-edge margin.
        let margin: CGFloat = 20
        let horizontal = size.width + margin
        let vertical = size.height + margin
        func clearance(on edge: Self, in bounds: NSRect) -> CGFloat {
            switch edge {
            case .right: bounds.maxX - anchor.maxX - horizontal
            case .left: anchor.minX - bounds.minX - horizontal
            case .above: bounds.maxY - anchor.maxY - vertical
            case .below: anchor.minY - bounds.minY - vertical
            }
        }
        func fits(_ edge: Self, in bounds: NSRect) -> Bool {
            guard clearance(on: edge, in: bounds) >= 0 else { return false }
            if edge == .right || edge == .left {
                // AppKit centers a side popover on its anchor. Leave the header
                // and the status bar clear if it can instead open above or below.
                return anchor.midY - size.height / 2 >= bounds.minY && anchor.midY + size.height / 2 <= bounds.maxY
            }
            return size.width <= bounds.width
        }

        // Favor the open side of a short selection. Use the larger vertical area
        // when a whole paragraph is selected or the editor is narrow.
        let verticalEdges: [Self] = clearance(on: .below, in: viewport) >= clearance(on: .above, in: viewport)
            ? [.below, .above] : [.above, .below]
        let sideEdges: [Self] = clearance(on: .right, in: viewport) >= clearance(on: .left, in: viewport)
            ? [.right, .left] : [.left, .right]
        let preferSide = anchor.height < 60 && anchor.width < viewport.width / 2
        let candidates = preferSide ? sideEdges + verticalEdges : verticalEdges + sideEdges
        if let fit = candidates.first(where: { fits($0, in: viewport) }) { return fit }
        if let fit = (verticalEdges + sideEdges).first(where: { fits($0, in: screen) }) { return fit }
        return candidates.max { clearance(on: $0, in: screen) < clearance(on: $1, in: screen) } ?? .below
    }
}

struct AIWritingStatusMenu: View {
    @ObservedObject var controller: AIWriting

    var body: some View {
        let jobs = controller.pendingJobs
        if !jobs.isEmpty {
            Menu {
                ForEach(jobs) { job in
                    Button { controller.show(job.id) } label: {
                        Label("\(job.status) · \(job.file?.lastPathComponent ?? "未命名文稿")", systemImage: job.symbol)
                    }
                }
            } label: {
                Label("AI \(jobs.count)", systemImage: "sparkle").fixedSize()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("AI 请求，\(jobs.count) 项")
        }
    }
}

private struct AIWritingFormulaPreview: NSViewRepresentable {
    let formula: String
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Renderer { Renderer() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.underPageBackgroundColor = .clear
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        if let url = Bundle.main.url(forResource: "preview", withExtension: "html", subdirectory: "MathPreview") {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.update(formula: formula, dark: colorScheme == .dark, view: view)
    }

    @MainActor final class Renderer: NSObject, WKNavigationDelegate {
        private var loaded = false
        private var formula = ""
        private var dark = false
        private var rendering: Task<Void, Never>?

        func update(formula: String, dark: Bool, view: WKWebView) {
            guard self.formula != formula || self.dark != dark else { return }
            self.formula = formula
            self.dark = dark
            render(in: view)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            render(in: webView)
        }

        private func render(in view: WKWebView) {
            guard loaded else { return }
            rendering?.cancel()
            rendering = Task { [weak view, formula, dark] in
                guard !Task.isCancelled, let view else { return }
                _ = try? await view.callAsyncJavaScript("return await renderInSource(formula, dark, 17, true)",
                                                         arguments: ["formula": ["expression": formula, "macros": [String: String]()], "dark": dark],
                                                         in: nil, contentWorld: .page)
            }
        }
    }
}
