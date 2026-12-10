import Foundation
import Combine

enum SnippetMode: String, Codable, CaseIterable, Identifiable {
    case text, inlineMath, displayMath
    var id: Self { self }
    var title: String {
        switch self {
        case .text: "正文"
        case .inlineMath: "行内公式"
        case .displayMath: "块公式"
        }
    }
}

enum SnippetActivation: String, Codable, CaseIterable, Identifiable {
    case automatic, tab
    var id: Self { self }
    var title: String { self == .automatic ? "自动展开" : "按 Tab 展开" }
}

struct MathSnippetRule: Codable, Equatable, Identifiable {
    enum Generation: String, Codable, CaseIterable, Identifiable {
        case template, identityMatrix
        var id: Self { self }
        var title: String { self == .template ? "LaTeX 模板" : "单位矩阵" }
    }

    var id = UUID().uuidString
    var trigger = ""
    var replacement = ""
    var note = ""
    var regex = false
    var activation = SnippetActivation.automatic
    var modes: Set<SnippetMode> = [.inlineMath, .displayMath]
    var environments = ""
    var wholeWord = false
    var enabled = true
    var priority = 0
    var generation = Generation.template

    var visual: Bool { generation == .template && replacement.contains("${VISUAL}") }
    var modeLabel: String {
        if modes == Set(SnippetMode.allCases) { return "所有模式" }
        if modes == [.inlineMath, .displayMath] { return "所有公式" }
        return SnippetMode.allCases.filter { modes.contains($0) }.map(\.title).joined(separator: "、")
    }

    var validationMessage: String? {
        if trigger.isEmpty || trigger.contains(where: \.isNewline) { return "请输入单行触发词。" }
        if modes.isEmpty { return "至少选择一个生效模式。" }
        if regex, CompiledMathSnippet.pattern(for: trigger) == nil { return "正则表达式无效。" }
        if visual, regex || trigger.count != 1 { return "选区规则需要一个字符作为触发键。" }
        if generation == .identityMatrix, !regex { return "单位矩阵规则需要捕获阶数的正则表达式。" }
        return nil
    }
}

struct CompiledMathSnippet {
    let rule: MathSnippetRule
    private let expression: NSRegularExpression?
    private let environments: Set<String>

    init?(_ rule: MathSnippetRule) {
        guard rule.validationMessage == nil else { return nil }
        self.rule = rule
        expression = rule.regex ? Self.pattern(for: rule.trigger) : nil
        environments = Set(rule.environments.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" }).map(String.init))
    }

    private static let variables = [
        "${GREEK}": "(?:alpha|beta|gamma|Gamma|delta|Delta|epsilon|varepsilon|zeta|eta|theta|vartheta|Theta|iota|kappa|lambda|Lambda|mu|nu|xi|Xi|omicron|pi|Pi|rho|varrho|sigma|Sigma|tau|upsilon|Upsilon|phi|varphi|Phi|chi|psi|Psi|omega|Omega)",
        "${SYMBOL}": "(?:parallel|perp|partial|nabla|hbar|ell|infty|oplus|ominus|otimes|oslash|square|star|dagger|vee|wedge|subseteq|subset|supseteq|supset|emptyset|exists|nexists|forall|implies|impliedby|iff|setminus|neg|lor|land|bigcup|bigcap|cdot|times|simeq|approx)",
        "${MORE_SYMBOLS}": "(?:leq|geq|neq|gg|ll|equiv|sim|propto|rightarrow|leftarrow|Rightarrow|Leftarrow|leftrightarrow|to|top|mapsto|cap|cup|in|sum|prod|exp|ln|log|det|dots|vdots|ddots|pm|mp|int|iint|iiint|oint)",
        "${ACCENT}": "(?:dot|ddot|hat|bar|tilde|vec|underline|overline|mathbf|mathcal|mathrm|mathbb)"
    ]
    private static let macroSuffix = try! NSRegularExpression(pattern: #"\\[A-Za-z@]+\z"#)

    static func pattern(for trigger: String) -> NSRegularExpression? {
        let expanded = variables.reduce(trigger) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return try? NSRegularExpression(pattern: "(?:\(expanded))\\z")
    }

    func permits(_ scope: SnippetScope) -> Bool {
        rule.modes.contains(scope.mode) && (environments.isEmpty || !environments.isDisjoint(with: scope.environments))
    }

    func match(in input: NSString, selection: NSRange, key: String?, scope: SnippetScope,
               commandAtCaret: String? = nil) -> SnippetExpansion? {
        guard rule.enabled, permits(scope) else { return nil }
        if let commandAtCaret, rule.trigger != commandAtCaret { return nil }
        if rule.visual {
            guard selection.length > 0, key == rule.trigger else { return nil }
            return SnippetExpansion(range: selection, snippet: TeXSnippet(rule.replacement, suite: true, visual: input.substring(with: selection)))
        }
        guard selection.length == 0, rule.activation == (key == nil ? .tab : .automatic) else { return nil }
        if !rule.regex, let key, !rule.trigger.hasSuffix(key) { return nil }
        let cursor = selection.location
        let line = input.lineRange(for: selection)
        let lookback = rule.regex ? 512 : max(512, (rule.trigger as NSString).length)
        let start = max(line.location, cursor - lookback)
        let prefix = input.substring(with: NSRange(location: start, length: cursor - start)) as NSString
        var captures: [String] = []
        let offset: Int
        if let expression {
            guard let match = expression.firstMatch(in: prefix as String, range: NSRange(location: 0, length: prefix.length)),
                  match.range.length > 0 else { return nil }
            offset = start + match.range.location
            captures = (1..<match.numberOfRanges).map {
                let range = match.range(at: $0)
                return range.location == NSNotFound ? "" : prefix.substring(with: range)
            }
        } else {
            guard (prefix as String).hasSuffix(rule.trigger) else { return nil }
            offset = cursor - (rule.trigger as NSString).length
            if !rule.trigger.hasPrefix("\\") {
                let before = prefix.substring(to: offset - start)
                guard !before.hasSuffix("\\"),
                      Self.macroSuffix.firstMatch(in: before, range: NSRange(before.startIndex..., in: before)) == nil
                        || rule.trigger.first?.isLetter != true else { return nil }
            }
        }

        if rule.wholeWord, Self.wordCharacter(input, at: offset - 1) || Self.wordCharacter(input, at: cursor) { return nil }
        let template: String
        switch rule.generation {
        case .template:
            template = rule.replacement
        case .identityMatrix:
            guard let capture = captures.first, let size = Int(capture), (0...32).contains(size) else { return nil }
            let rows = (0..<size).map { row in (0..<size).map { row == $0 ? "1" : "0" }.joined(separator: " & ") }
            template = "\\begin{pmatrix}\n" + rows.joined(separator: " \\\\\n") + "\n\\end{pmatrix}"
        }
        return SnippetExpansion(range: NSRange(location: offset, length: cursor - offset),
                                snippet: TeXSnippet(template, suite: true, captures: captures))
    }

    private static func wordCharacter(_ text: NSString, at index: Int) -> Bool {
        guard index >= 0, index < text.length else { return false }
        let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: index)).first
        return character.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
    }
}

struct SnippetExpansion {
    let range: NSRange
    let snippet: TeXSnippet
}

struct SnippetScope {
    let mode: SnippetMode
    var environments: Set<String> = []
}

enum SnippetInput {
    static func isLiteral(in source: NSString, selection: NSRange, key: String?) -> Bool {
        guard let key else { return false }
        let position = selection.length > 0 ? selection.location : selection.location - key.utf16.count
        return position < 0 || TeXStructure.protectsLiteralInput(key, in: source, at: position)
    }

    static func tabCommand(in source: NSString, at cursor: Int, key: String?) -> String? {
        guard key == nil, let start = TeXStructure.controlWordStart(in: source, endingAt: cursor) else { return nil }
        return source.substring(with: NSRange(location: start, length: cursor - start))
    }
}

@MainActor
final class MathSnippetStore: ObservableObject {
    static let shared = MathSnippetStore()
    static let defaults: [MathSnippetRule] = {
        guard let url = Bundle.main.url(forResource: "LaTeXSuiteSnippets", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MathSnippetRule].self, from: data)) ?? []
    }()

    @Published private(set) var rules: [MathSnippetRule]
    private(set) var compiled: [CompiledMathSnippet] = []
    private let preferences: UserDefaults
    private let preference = "MathSnippets.v1"

    init(preferences: UserDefaults = .standard, defaults: [MathSnippetRule]? = nil) {
        self.preferences = preferences
        rules = preferences.data(forKey: preference)
            .flatMap { try? JSONDecoder().decode([MathSnippetRule].self, from: $0) } ?? defaults ?? Self.defaults
        compile()
    }

    func save(_ rule: MathSnippetRule) {
        guard rule.validationMessage == nil else { return }
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        persist()
    }

    func remove(_ id: String) {
        rules.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        compile()
        if let data = try? JSONEncoder().encode(rules) { preferences.set(data, forKey: preference) }
    }

    private func compile() {
        compiled = rules.filter(\.enabled).compactMap(CompiledMathSnippet.init)
            .enumerated().sorted { lhs, rhs in
                lhs.element.rule.priority == rhs.element.rule.priority
                    ? lhs.offset < rhs.offset : lhs.element.rule.priority > rhs.element.rule.priority
            }.map(\.element)
    }

    func expansion(in input: NSString, selection: NSRange, key: String?, scope: SnippetScope,
                   longerThan minimum: Int = 0) -> (expansion: SnippetExpansion, rule: MathSnippetRule)? {
        guard !SnippetInput.isLiteral(in: input, selection: selection, key: key) else { return nil }
        // A complete, explicit Tab trigger such as \sum can match a command. A suffix cannot.
        let command = SnippetInput.tabCommand(in: input, at: selection.location, key: key)
        var best: (expansion: SnippetExpansion, rule: MathSnippetRule)?
        for candidate in compiled {
            if let best, candidate.rule.priority < best.rule.priority { break }
            guard let next = candidate.match(in: input, selection: selection, key: key, scope: scope, commandAtCaret: command),
                  next.range.length > minimum,
                  next.range.length > (best?.expansion.range.length ?? 0) else { continue }
            best = (next, candidate.rule)
        }
        return best
    }
}
