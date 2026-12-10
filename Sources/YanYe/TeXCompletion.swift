import Foundation

struct TeXSuggestion: Hashable {
    let name: String
    let detail: String
    let syntax: String
    let snippet: String
    let symbol: String
    let argumentCount: Int?

    init(_ name: String, _ detail: String, syntax: String? = nil, snippet: String? = nil, symbol: String = "function",
         argumentCount: Int? = nil) {
        self.name = name
        self.detail = detail
        self.syntax = syntax ?? name
        self.snippet = snippet ?? name
        self.symbol = symbol
        self.argumentCount = argumentCount
    }
}

struct TeXSnippet {
    private enum Piece {
        case literal(String)
        case stop(Int, String?)
    }

    let text: String
    let groups: [[NSRange]]

    private static let tokens = try! NSRegularExpression(
        pattern: #"\$([0-9]+)|\$\{([0-9]+)(?=[:}])|\[\[([0-9]+)\]\]|(\$\{VISUAL\})"#
    )

    init(_ template: String, suite: Bool = false, captures: [String] = [], visual: String? = nil) {
        let input = template as NSString
        var pieces: [Piece] = []
        var index = 0
        for match in Self.tokens.matches(in: template, range: NSRange(location: 0, length: input.length)) {
            guard match.range.location >= index else { continue }
            let bare = match.range(at: 1)
            let braced = match.range(at: 2)
            let capture = match.range(at: 3)
            let piece: Piece
            var end = NSMaxRange(match.range)
            if bare.location != NSNotFound, let number = Int(input.substring(with: bare)) {
                piece = .stop(number, nil)
            } else if braced.location != NSNotFound, let number = Int(input.substring(with: braced)),
                      let closing = Self.placeholderEnd(in: input, from: end) {
                let value = input.character(at: end) == 58
                    ? input.substring(with: NSRange(location: end + 1, length: closing - end - 1)) : nil
                piece = .stop(number, value)
                end = closing + 1
            } else if suite, capture.location != NSNotFound, let number = Int(input.substring(with: capture)) {
                piece = .literal(captures.indices.contains(number) ? captures[number] : "")
            } else if suite, match.range(at: 4).location != NSNotFound {
                piece = .literal(visual ?? "")
            } else {
                continue
            }
            pieces.append(.literal(input.substring(with: NSRange(location: index, length: match.range.location - index))))
            pieces.append(piece)
            index = end
        }
        pieces.append(.literal(input.substring(from: index)))

        var values: [Int: String] = [:]
        for case .stop(let number, let value?) in pieces where values[number] == nil { values[number] = value }
        var ranges: [Int: [NSRange]] = [:]
        var result = ""
        for piece in pieces {
            switch piece {
            case .literal(let value): result += value
            case .stop(let number, _):
                let value = values[number] ?? ""
                ranges[number, default: []].append(NSRange(location: (result as NSString).length, length: (value as NSString).length))
                result += value
            }
        }
        let order = ranges.keys.sorted { lhs, rhs in
            if !suite, lhs == 0 || rhs == 0 { return rhs == 0 && lhs != 0 }
            return lhs < rhs
        }
        let placeholders = order.compactMap { ranges[$0] }
        if suite, result == "$$", placeholders == [[NSRange(location: 1, length: 0)]] {
            // Adjacent dollar signs start display math in TeX. Select a space so typing replaces it.
            text = "$ $"
            groups = [[NSRange(location: 1, length: 1)]]
        } else {
            text = result
            groups = placeholders
        }
    }

    private static func placeholderEnd(in text: NSString, from start: Int) -> Int? {
        var depth = 0
        var index = start
        while index < text.length {
            switch text.character(at: index) {
            case 92: index += 1
            case 123: depth += 1
            case 125:
                if depth == 0 { return index }
                depth -= 1
            default: break
            }
            index += 1
        }
        return nil
    }
}

struct TeXIndex {
    var labels: [String: String] = [:]
    var citations: [String: String] = [:]
    var commands: [String: TeXSuggestion] = [:]
    var environments: Set<String> = []
    var paths: [String] = []
    var previewMacroSources: [String: PreviewMacroSource] = [:]

    static func project(in folder: URL, sources: [URL]) -> TeXIndex {
        var result = TeXIndex()
        func relative(_ file: URL) -> String {
            let prefix = folder.path + "/"
            return file.path.hasPrefix(prefix) ? String(file.path.dropFirst(prefix.count)) : file.lastPathComponent
        }
        for file in sources {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
            guard size <= 2_000_000, let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            result.read(source, name: relative(file), bibliography: file.pathExtension.lowercased() == "bib")
        }
        let extensions = Set(["tex", "bib", "pdf", "png", "jpg", "jpeg", "eps", "svg"])
        if let listing = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let (index, file as URL) in listing.enumerated() {
                if index >= 2500 { break }
                if listing.level >= 5 || ["node_modules", "build", "out"].contains(file.lastPathComponent) {
                    listing.skipDescendants()
                }
                if extensions.contains(file.pathExtension.lowercased()) {
                    result.paths.append(relative(file))
                }
            }
        }
        return result
    }

    private static let labels = try! NSRegularExpression(pattern: #"\\label\s*\{([^}\r\n]+)\}"#)
    private static let bibItems = try! NSRegularExpression(pattern: #"\\bibitem(?:\[[^\]\r\n]*\])?\s*\{([^}\r\n]+)\}"#)
    private static let bibKeys = try! NSRegularExpression(
        pattern: #"(?mi)^\s*@(?!comment\b|string\b|preamble\b)[a-z]+\s*[{(]\s*([^,\s]+)\s*,"#
    )
    private static let macro = try! NSRegularExpression(
        pattern: #"\\(newcommand|renewcommand|providecommand|DeclareRobustCommand|NewDocumentCommand|RenewDocumentCommand|ProvideDocumentCommand|DeclareMathOperator|newenvironment|renewenvironment|newtheorem)\*?\s*\{?\s*(\\[a-zA-Z@]+|[a-zA-Z][\w*-]*)\s*\}?\s*(?:\[(\d+)\]|\{([omsO]+)\})?"#
    )
    private static let definition = try! NSRegularExpression(pattern: #"\\[egx]?def\s*(\\[a-zA-Z@]+)((?:#\d)*)"#)

    mutating func read(_ text: String, name: String, bibliography: Bool = false) {
        let input = TeXStructure.code(in: text)
        let source = input as NSString
        let range = NSRange(location: 0, length: source.length)
        if bibliography {
            for match in Self.bibKeys.matches(in: input, range: range) {
                let key = source.substring(with: match.range(at: 1))
                citations[key] = name
            }
            return
        }
        previewMacroSources[name] = PreviewMacroSource(in: input)
        for match in Self.labels.matches(in: input, range: range) {
            labels[source.substring(with: match.range(at: 1))] = name
        }
        for match in Self.bibItems.matches(in: input, range: range) {
            citations[source.substring(with: match.range(at: 1))] = name
        }
        for match in Self.macro.matches(in: input, range: range) {
            let kind = source.substring(with: match.range(at: 1))
            let identifier = source.substring(with: match.range(at: 2))
            let count = match.range(at: 3).location == NSNotFound ? 0 : Int(source.substring(with: match.range(at: 3))) ?? 0
            let mandatory = match.range(at: 4).location == NSNotFound ? 0 : source.substring(with: match.range(at: 4)).filter { $0 == "m" }.count
            if identifier.hasPrefix("\\") {
                addCommand(identifier, arguments: max(count, mandatory), file: name)
            } else if kind.hasSuffix("environment") || kind == "newtheorem" {
                environments.insert(identifier)
            }
        }
        for match in Self.definition.matches(in: input, range: range) {
            let identifier = source.substring(with: match.range(at: 1))
            addCommand(identifier, arguments: match.range(at: 2).length / 2, file: name)
        }
    }

    private mutating func addCommand(_ name: String, arguments: Int, file: String) {
        let slots = (0..<min(arguments, 9)).map { "{$\($0 + 1)}" }.joined()
        let syntax = name + (0..<min(arguments, 9)).map { "{参数 \($0 + 1)}" }.joined()
        commands[name] = TeXSuggestion(name, "项目命令 · \(file)", syntax: syntax, snippet: name + slots,
                                      argumentCount: min(arguments, 9))
    }
}

enum TeXCompletion {
    struct Result {
        let range: NSRange
        let suggestions: [TeXSuggestion]
    }

    private static let commandPattern = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*?(\\[A-Za-z@]*\*?)$"#)
    private static let argumentPattern = try! NSRegularExpression(
        pattern: #"(\\[A-Za-z@]+\*?)(?:\s*\[[^]\r\n]*\])*\s*\{([^{}\\\r\n]*)$"#
    )
    private static let fieldSuffix = CharacterSet(charactersIn: ",{}[] \t\r\n")
    private static let verbatim = Set(["verbatim", "Verbatim", "lstlisting", "minted", "comment"])

    static func suggestions(in text: String, cursor: Int, index: TeXIndex) -> Result? {
        let source = text as NSString
        let caret = min(cursor, source.length)
        let lineStart = source.lineRange(for: NSRange(location: caret, length: 0)).location
        let before = source.substring(with: NSRange(location: lineStart, length: caret - lineStart))
        guard !TeXStructure.hasComment(before) else { return nil }
        let range = NSRange(location: 0, length: (before as NSString).length)
        if let match = argumentPattern.firstMatch(in: before, range: range) {
            let command = (before as NSString).substring(with: match.range(at: 1))
            let argument = (before as NSString).substring(with: match.range(at: 2))
            if let values = argumentSuggestions(command, index: index) {
                let last = argument.split(separator: ",", omittingEmptySubsequences: false).last ?? ""
                let fragment = last.drop(while: { $0.isWhitespace })
                let start = caret - (String(fragment) as NSString).length
                let prefix = String(fragment).trimmingCharacters(in: .whitespaces)
                let path = ["\\input", "\\include", "\\subfile", "\\includegraphics", "\\includegraphics*", "\\bibliography", "\\addbibresource"].contains(command)
                let stops = path ? CharacterSet(charactersIn: ",{}[]\r\n") : fieldSuffix
                let suffix = suffixLength(source, from: caret) { !$0.isDisjoint(with: stops) }
                let replacement = NSRange(location: start, length: caret - start + suffix)
                var following = NSMaxRange(replacement)
                while following < source.length && [9, 32].contains(source.character(at: following)) { following += 1 }
                let hasClosing = following < source.length && [44, 125].contains(source.character(at: following))
                var ordered = ranked(values, prefix: prefix)
                if command == "\\end", let environment = TeXStructure.unclosedEnvironment(in: source.substring(to: start)),
                   environment.localizedCaseInsensitiveContains(prefix) || prefix.isEmpty {
                    if let position = ordered.firstIndex(where: { $0.name == environment }) {
                        let matching = ordered.remove(at: position)
                        ordered.insert(matching, at: 0)
                    } else {
                        ordered.insert(makeEnvironment(environment, detail: "结束当前环境"), at: 0)
                    }
                }
                let suggestions = ordered.map { suggestion in
                    if command == "\\begin" {
                        let template = suggestion.snippet
                        if hasClosing {
                            return TeXSuggestion(suggestion.name, suggestion.detail, syntax: suggestion.syntax,
                                                 snippet: suggestion.name, symbol: suggestion.symbol)
                        }
                        return TeXSuggestion(suggestion.name, suggestion.detail, syntax: suggestion.syntax,
                                             snippet: template, symbol: suggestion.symbol)
                    }
                    return TeXSuggestion(suggestion.name, suggestion.detail, syntax: suggestion.syntax,
                                         snippet: suggestion.name + (hasClosing ? "" : "}"), symbol: suggestion.symbol)
                }
                return Result(range: replacement, suggestions: suggestions)
            }
        }
        guard let match = commandPattern.firstMatch(in: before, range: range) else { return nil }
        let token = match.range(at: 1)
        let prefix = (before as NSString).substring(with: token)
        let commandCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ@*")
        let suffix = suffixLength(source, from: caret) { !$0.isSubset(of: commandCharacters) }
        let replacement = NSRange(location: lineStart + token.location, length: token.length + suffix)
        let after = NSMaxRange(replacement)
        let hasArguments = after < source.length && [91, 123].contains(source.character(at: after))
        var candidates = commands
        for (name, command) in index.commands { candidates[name] = command }
        let values = ranked(candidates.values, prefix: prefix).map {
            hasArguments ? TeXSuggestion($0.name, $0.detail, syntax: $0.syntax) : $0
        }
        return Result(range: replacement, suggestions: values)
    }

    static func signature(in text: String, cursor: Int, index: TeXIndex) -> TeXSuggestion? {
        let source = text as NSString
        let caret = min(cursor, source.length)
        let lineStart = source.lineRange(for: NSRange(location: caret, length: 0)).location
        let before = source.substring(with: NSRange(location: lineStart, length: caret - lineStart))
        guard !TeXStructure.hasComment(before) else { return nil }
        let pattern = try! NSRegularExpression(pattern: #"(\\[A-Za-z@]+\*?)(?:\s*(?:\[[^\]\r\n]*\]|\{[^{}\r\n]*\}))*\s*(?:\{|\[)[^{}\[\]\r\n]*$"#)
        let range = NSRange(location: 0, length: (before as NSString).length)
        guard let match = pattern.firstMatch(in: before, range: range) else { return nil }
        let name = (before as NSString).substring(with: match.range(at: 1))
        return index.commands[name] ?? commands[name]
    }

    static func help(for token: String, index: TeXIndex) -> TeXSuggestion? {
        if let command = index.commands[token] ?? commands[token] { return command }
        return environments[token]
    }

    static func argumentCount(for token: String) -> Int? {
        commands[token]?.argumentCount
    }

    private static func suffixLength(_ source: NSString, from start: Int, stop: (CharacterSet) -> Bool) -> Int {
        var index = start
        while index < source.length {
            let range = source.rangeOfComposedCharacterSequence(at: index)
            let scalars = CharacterSet(charactersIn: source.substring(with: range))
            if stop(scalars) { break }
            index = NSMaxRange(range)
        }
        return index - start
    }

    private static func ranked<S: Sequence>(_ values: S, prefix: String) -> [TeXSuggestion] where S.Element == TeXSuggestion {
        let query = prefix.lowercased()
        return Array(values.compactMap { item -> (Int, TeXSuggestion)? in
            let name = item.name.lowercased()
            if name == query { return (0, item) }
            if name.hasPrefix(query) { return (1, item) }
            let fragment = query.trimmingCharacters(in: CharacterSet(charactersIn: "\\"))
            if fragment.count > 1, name.contains(fragment) { return (2, item) }
            return nil
        }.sorted {
            if $0.0 != $1.0 { return $0.0 < $1.0 }
            if $0.1.name.count != $1.1.name.count { return $0.1.name.count < $1.1.name.count }
            return $0.1.name.localizedStandardCompare($1.1.name) == .orderedAscending
        }.prefix(100).map(\.1))
    }

    private static func argumentSuggestions(_ name: String, index: TeXIndex) -> [TeXSuggestion]? {
        if ["\\begin", "\\end"].contains(name) {
            var candidates = environments
            for environment in index.environments where candidates[environment] == nil {
                candidates[environment] = makeEnvironment(environment, detail: "项目环境")
            }
            return Array(candidates.values)
        }
        if ["\\ref", "\\eqref", "\\pageref", "\\autoref", "\\cref", "\\Cref", "\\nameref", "\\vref", "\\ref*"].contains(name) {
            return index.labels.map { TeXSuggestion($0.key, "交叉引用 · \($0.value)", symbol: "link") }
        }
        if name.lowercased().contains("cite") || name == "\\nocite" {
            return index.citations.map { TeXSuggestion($0.key, "文献 · \($0.value)", symbol: "books.vertical") }
        }
        if ["\\input", "\\include", "\\subfile", "\\includegraphics", "\\bibliography", "\\addbibresource", "\\includegraphics*"].contains(name) {
            let extensions: Set<String> = name.hasPrefix("\\includegraphics") ? ["pdf", "png", "jpg", "jpeg", "eps", "svg"] :
                (name == "\\bibliography" || name == "\\addbibresource" ? ["bib"] : ["tex"])
            return index.paths.compactMap { path in
                guard extensions.contains((path as NSString).pathExtension.lowercased()) else { return nil }
                let needExtension = name == "\\addbibresource" || name.hasPrefix("\\includegraphics")
                return TeXSuggestion(needExtension ? path : (path as NSString).deletingPathExtension, "项目文件", symbol: "doc")
            }
        }
        if ["\\usepackage", "\\RequirePackage"].contains(name) {
            return packages.map { TeXSuggestion($0.key, $0.value, symbol: "shippingbox") }
        }
        if name == "\\documentclass" {
            return classes.map { TeXSuggestion($0.key, $0.value, symbol: "doc.richtext") }
        }
        return nil
    }

    private static func makeEnvironment(_ name: String, detail: String, argument: String = "", body: String = "$1") -> TeXSuggestion {
        let tail = verbatim.contains(name) ? "\n\(body)\n" : "\n    \(body)\n"
        let syntax = "\\begin{\(name)}\(argument.replacingOccurrences(of: "$1", with: "参数")) … \\end{\(name)}"
        return TeXSuggestion(name, detail, syntax: syntax, snippet: "\(name)}\(argument)\(tail)\\end{\(name)}$0",
                             symbol: "curlybraces")
    }

    private static let environments: [String: TeXSuggestion] = {
        let common = [
            "document": "文档正文", "abstract": "摘要", "itemize": "无序列表", "enumerate": "有序列表",
            "description": "术语列表", "equation": "编号公式", "equation*": "无编号公式 · amsmath",
            "align": "对齐多行公式 · amsmath", "align*": "无编号对齐公式 · amsmath", "aligned": "公式内对齐 · amsmath",
            "gather": "居中排列多行公式 · amsmath", "split": "公式内分行 · amsmath", "multline": "长公式换行 · amsmath",
            "cases": "分段函数 · amsmath", "matrix": "矩阵 · amsmath", "pmatrix": "圆括号矩阵 · amsmath",
            "bmatrix": "方括号矩阵 · amsmath", "vmatrix": "行列式 · amsmath",
            "figure": "插图浮动体", "figure*": "跨栏插图", "table": "表格浮动体", "table*": "跨栏表格",
            "tabular": "表格列对齐", "tabularx": "可伸缩宽度表格 · tabularx", "longtable": "跨页表格 · longtable",
            "center": "居中排版", "flushleft": "左对齐", "flushright": "右对齐", "quote": "短引文",
            "quotation": "长引文", "minipage": "小页面", "theorem": "定理", "proof": "证明 · amsthm",
            "verbatim": "原样显示文本", "lstlisting": "代码块 · listings", "minted": "代码块 · minted",
            "tikzpicture": "TikZ 图形", "axis": "坐标轴 · pgfplots", "frame": "幻灯片 · beamer",
            "columns": "分栏 · beamer", "column": "单栏 · beamer", "appendices": "附录 · appendix"
        ]
        return Dictionary(uniqueKeysWithValues: common.map { name, detail in
            switch name {
            case "itemize", "enumerate": return (name, makeEnvironment(name, detail: detail, body: "\\item $1"))
            case "tabular", "longtable", "minipage", "column", "minted":
                return (name, makeEnvironment(name, detail: detail, argument: "{$1}", body: "$2"))
            case "tabularx": return (name, makeEnvironment(name, detail: detail, argument: "{$1}{$2}", body: "$3"))
            default: return (name, makeEnvironment(name, detail: detail))
            }
        })
    }()

    private static let packages = [
        "amsmath": "数学公式与对齐环境", "amssymb": "附加数学符号", "amsthm": "定理与证明",
        "booktabs": "三线表", "ctex": "中文排版", "xeCJK": "XeLaTeX 中日韩文字",
        "fontspec": "系统字体", "unicode-math": "Unicode 数学字体", "graphicx": "插图",
        "geometry": "页面尺寸与边距", "hyperref": "超链接与书签", "cleveref": "自动识别交叉引用类型",
        "natbib": "作者年份或数字引文", "biblatex": "文献管理与引文格式", "xcolor": "颜色",
        "microtype": "微观排版", "caption": "题注样式", "subcaption": "子图与子表题注",
        "siunitx": "单位与数字", "mathtools": "扩展 amsmath", "bm": "粗体数学符号",
        "tikz": "矢量图形", "pgfplots": "绘图与坐标轴", "enumitem": "列表布局",
        "tabularx": "自适应宽度表格", "longtable": "跨页表格", "array": "表格列格式",
        "multirow": "跨行单元格", "algorithm": "浮动算法", "algpseudocode": "伪代码",
        "appendix": "附录", "float": "浮动体控制", "placeins": "浮动体屏障",
        "fancyhdr": "页眉与页脚", "setspace": "行距", "csquotes": "引号与引文",
        "listings": "代码清单", "minted": "代码高亮", "xparse": "文档级命令定义", "inputenc": "输入编码",
        "fontenc": "字体编码", "lmodern": "Latin Modern 字体", "parskip": "段落间距"
    ]

    private static let classes = [
        "article": "文章", "report": "报告", "book": "书籍", "letter": "信件", "beamer": "幻灯片",
        "ctexart": "中文文章", "ctexrep": "中文报告", "ctexbook": "中文书籍", "ctexbeamer": "中文幻灯片",
        "scrartcl": "KOMA-Script 文章", "amsart": "AMS 文章", "memoir": "长文档与书籍"
    ]

    private static let commands: [String: TeXSuggestion] = {
        let definitions: [(String, String, [String])] = [
            ("documentclass", "选择文档类", ["文档类"]), ("usepackage", "加载宏包", ["宏包"]),
            ("RequirePackage", "在类或样式文件中加载宏包", ["宏包"]), ("begin", "开始环境", []),
            ("end", "结束环境", []), ("title", "文档标题", ["标题"]), ("author", "作者", ["姓名"]),
            ("date", "日期", ["日期"]), ("maketitle", "生成标题", []), ("tableofcontents", "生成目录", []),
            ("part", "篇标题", ["标题"]), ("chapter", "章标题", ["标题"]), ("section", "节标题", ["标题"]),
            ("section*", "无编号节标题", ["标题"]), ("subsection", "小节标题", ["标题"]),
            ("subsubsection", "三级小节标题", ["标题"]), ("paragraph", "段落标题", ["标题"]),
            ("label", "定义交叉引用标签", ["标签"]), ("ref", "引用编号", ["标签"]),
            ("eqref", "引用公式编号 · amsmath", ["标签"]), ("pageref", "引用所在页码", ["标签"]),
            ("autoref", "带类型名称的引用 · hyperref", ["标签"]), ("cref", "自动识别类型的交叉引用 · cleveref", ["标签"]),
            ("Cref", "句首交叉引用 · cleveref", ["标签"]), ("nameref", "引用标题 · hyperref", ["标签"]),
            ("cite", "插入引文", ["文献键"]), ("parencite", "括号引文 · biblatex", ["文献键"]),
            ("textcite", "叙述式引文 · biblatex", ["文献键"]), ("citep", "括号引文 · natbib", ["文献键"]),
            ("citet", "叙述式引文 · natbib", ["文献键"]), ("nocite", "将未引用文献加入文献表", ["文献键"]),
            ("bibliography", "声明 BibTeX 文献库", ["文献库"]), ("addbibresource", "添加文献库 · biblatex", ["文件.bib"]),
            ("bibliographystyle", "设置 BibTeX 样式", ["样式"]), ("printbibliography", "生成文献表 · biblatex", []),
            ("input", "插入子文件内容", ["文件"]), ("include", "引入独立章节", ["文件"]), ("subfile", "引入子文稿 · subfiles", ["文件"]),
            ("includegraphics", "插入图片 · graphicx", ["文件"]), ("caption", "图表题注", ["题注"]),
            ("centering", "居中", []), ("toprule", "三线表顶线 · booktabs", []),
            ("midrule", "三线表中线 · booktabs", []), ("bottomrule", "三线表底线 · booktabs", []),
            ("cmidrule", "部分表格横线 · booktabs", ["起始列-结束列"]), ("multicolumn", "合并多列", ["列数", "对齐", "内容"]),
            ("multirow", "合并多行 · multirow", ["行数", "宽度", "内容"]), ("hline", "表格横线", []),
            ("item", "列表项", []), ("appendix", "开始附录", []), ("newpage", "开始新页", []),
            ("clearpage", "输出积压浮动体并换页", []), ("footnote", "脚注", ["内容"]),
            ("textbf", "粗体", ["文本"]), ("textit", "斜体", ["文本"]), ("emph", "强调", ["文本"]),
            ("underline", "下划线", ["文本"]), ("texttt", "等宽字体", ["文本"]), ("textrm", "罗马字体", ["文本"]),
            ("textsf", "无衬线字体", ["文本"]), ("textcolor", "设置文字颜色 · xcolor", ["颜色", "文本"]),
            ("href", "超链接 · hyperref", ["网址", "文字"]), ("url", "显示网址", ["网址"]),
            ("frac", "分数", ["分子", "分母"]), ("dfrac", "行间样式分数 · amsmath", ["分子", "分母"]),
            ("tfrac", "行内样式分数 · amsmath", ["分子", "分母"]), ("sqrt", "根号", ["被开方数"]),
            ("binom", "二项式系数 · amsmath", ["上项", "下项"]), ("sum", "求和符号", []),
            ("prod", "连乘符号", []), ("int", "积分符号", []), ("lim", "极限", []), ("log", "对数", []),
            ("sin", "正弦", []), ("exp", "指数函数", []), ("operatorname", "自定义运算符 · amsmath", ["名称"]),
            ("text", "公式中的正文 · amsmath", ["文本"]), ("mathrm", "直立数学字体", ["符号"]),
            ("mathbf", "粗体数学字体", ["符号"]), ("mathit", "数学斜体", ["符号"]), ("mathbb", "黑板粗体 · amssymb", ["符号"]),
            ("mathcal", "数学花体", ["符号"]), ("boldsymbol", "粗体数学符号 · amsmath", ["符号"]),
            ("hat", "帽形重音", ["符号"]), ("bar", "上横线", ["符号"]), ("overline", "较长的上横线", ["内容"]),
            ("left", "自动调整左定界符", []), ("right", "自动调整右定界符", []), ("quad", "一个全角空白", []),
            ("newcommand", "定义命令", ["\\命令", "定义"]), ("renewcommand", "重新定义命令", ["\\命令", "定义"]),
            ("newenvironment", "定义环境", ["环境名", "开始定义", "结束定义"]),
            ("newtheorem", "定义定理环境", ["环境名", "显示名"]), ("DeclareMathOperator", "声明数学运算符 · amsmath", ["\\命令", "名称"]),
            ("vspace", "垂直间距", ["长度"]), ("hspace", "水平间距", ["长度"]),
            ("setlength", "设置长度参数", ["\\长度", "值"]), ("SI", "数字和单位 · siunitx", ["数字", "单位"]),
            ("num", "格式化数字 · siunitx", ["数字"]), ("qty", "数字和单位 · siunitx", ["数字", "单位"])
        ]
        var result = Dictionary(uniqueKeysWithValues: definitions.map { name, detail, arguments in
            let command = "\\" + name
            let syntax = command + arguments.map { "{\($0)}" }.joined()
            let insertion = command + arguments.indices.map { "{$\($0 + 1)}" }.joined()
            return (command, TeXSuggestion(command, detail, syntax: syntax, snippet: insertion, argumentCount: arguments.count))
        })
        for name in ["begin", "end"] {
            let command = "\\" + name
            result[command] = TeXSuggestion(command, result[command]!.detail,
                                            syntax: command + "{环境名}", snippet: command + "{")
        }
        let symbols = "alpha beta gamma delta epsilon varepsilon zeta eta theta vartheta iota kappa lambda mu nu xi pi varpi rho sigma tau upsilon phi varphi chi psi omega Gamma Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega pm mp times cdot div leq geq neq approx sim equiv in notin subset subseteq supset cap cup forall exists emptyset nabla partial infty ldots cdots to mapsto rightarrow leftarrow Rightarrow leftrightarrow otimes oplus"
        for symbol in symbols.split(separator: " ") {
            let name = "\\" + symbol
            result[name] = TeXSuggestion(name, "数学符号")
        }
        return result
    }()
}
