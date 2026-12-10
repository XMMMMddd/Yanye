import AppKit
import SwiftUI

enum ManuscriptTemplate: String, CaseIterable, Identifiable {
    case blank, chinese, latexCustom, article, notes

    var id: Self { self }

    var title: String {
        switch self {
        case .blank: "空白文稿"
        case .chinese: "中文基础文稿"
        case .latexCustom: "中文论文模板"
        case .article: "学术论文"
        case .notes: "数学笔记"
        }
    }

    var detail: String {
        switch self {
        case .blank: "基础 LaTeX 结构"
        case .chinese: "中文排版 · 单文件"
        case .latexCustom: "医学与生物统计"
        case .article: "摘要、方法和结果"
        case .notes: "定义、定理和证明"
        }
    }

    var source: String? {
        switch self {
        case .blank, .latexCustom: nil
        case .chinese:
            #"""
            % !TEX program = xelatex
            \documentclass[UTF8,a4paper,fontset=fandol]{ctexart}
            \usepackage{amsmath}

            \title{中文文稿}
            \author{}
            \date{}

            \begin{document}
            \maketitle

            \section{正文}
            在这里写下正文。可以在同一段中混排中文、English 和行内公式 \(a+b=c\)。

            这是一个独立的公式：
            \[
                \frac{a}{b} = c.
            \]

            \end{document}
            """#
        case .article:
            #"""
            \documentclass[11pt,a4paper]{article}
            \usepackage{amsmath,amssymb,graphicx,booktabs}
            \usepackage[margin=29mm]{geometry}
            \usepackage[hidelinks]{hyperref}

            \title{Research Article}
            \author{}
            \date{}

            \begin{document}
            \maketitle

            \begin{abstract}
            State the research question, approach, and main finding.
            \end{abstract}

            \section{Introduction}

            \section{Methods}

            \section{Results}

            \section{Discussion}

            \end{document}
            """#
        case .notes:
            #"""
            \documentclass[11pt,a4paper]{article}
            \usepackage{amsmath,amssymb,amsthm}
            \usepackage[margin=29mm]{geometry}
            \usepackage[hidelinks]{hyperref}

            \newtheorem{theorem}{Theorem}[section]
            \theoremstyle{definition}
            \newtheorem{definition}[theorem]{Definition}

            \title{Mathematical Notes}
            \author{}
            \date{}

            \begin{document}
            \maketitle

            \section{Definitions}
            \begin{definition}
            A set \(S\) is closed under an operation \(\star\) if \(a\star b\in S\) for every \(a,b\in S\).
            \end{definition}

            \section{Results}
            \begin{theorem}
            The integers are closed under addition.
            \end{theorem}

            \begin{proof}
            For any \(a,b\in\mathbb{Z}\), their sum \(a+b\) is an integer.
            \end{proof}

            \end{document}
            """#
        }
    }

    var projectResource: String? { self == .latexCustom ? "latexcustom" : nil }

    func createProject(at destination: URL, bundle: Bundle = .main) throws -> URL {
        guard let projectResource,
              let template = bundle.url(forResource: projectResource, withExtension: nil, subdirectory: "Templates") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "找不到内置的项目模板。"])
        }
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".yanye-template-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        let project = staging.appendingPathComponent(projectResource, isDirectory: true)
        try files.copyItem(at: template, to: project)
        // Move the complete copy into place without merging into an existing project.
        try files.moveItem(at: project, to: destination)
        return destination.appendingPathComponent("main.tex", isDirectory: false)
    }
}

@MainActor
final class DocumentLibrary: ObservableObject {
    struct Entry: Codable, Identifiable {
        let url: URL
        var lastOpened: Date?
        var isFavorite = false

        var id: URL { url }
        var name: String { url.lastPathComponent }
        var location: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
    }

    private static let key = "DocumentLibrary"
    private static let recentLimit = 50
    private let defaults: UserDefaults
    @Published private(set) var entries: [Entry]

    init(defaults: UserDefaults = .standard, existingURLs: [URL] = []) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? PropertyListDecoder().decode([Entry].self, from: data) {
            entries = saved
        } else {
            var known = Set<URL>()
            entries = existingURLs.map(\.standardizedFileURL)
                .filter { $0.pathExtension.lowercased() == "tex" && known.insert($0).inserted }
                .prefix(Self.recentLimit).map { Entry(url: $0) }
        }
    }

    func noteOpened(_ url: URL) {
        let url = url.standardizedFileURL
        var updated = entries
        let matches = updated.filter { entry in
            entry.url == url || (url.hasDirectoryPath && WorkspaceProject.containing(entry.url)?.directory == url)
        }
        let matchingURLs = Set(matches.map(\.url))
        updated.removeAll { matchingURLs.contains($0.url) }
        updated.insert(Entry(url: url, lastOpened: Date(), isFavorite: matches.contains(where: \.isFavorite)), at: 0)
        entries = Array(updated.prefix(Self.recentLimit)) + updated.dropFirst(Self.recentLimit).filter(\.isFavorite)
        persist()
    }

    func toggleFavorite(_ url: URL) {
        guard let index = entries.firstIndex(where: { $0.url == url }) else { return }
        if index >= Self.recentLimit, entries[index].isFavorite {
            entries.remove(at: index)
        } else {
            entries[index].isFavorite.toggle()
        }
        persist()
    }

    func documents(favoritesOnly: Bool, search: String) -> [Entry] {
        let collection = favoritesOnly ? entries.filter(\.isFavorite) : Array(entries.prefix(Self.recentLimit))
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return collection }
        return collection.filter {
            $0.name.localizedStandardContains(query) || $0.location.localizedStandardContains(query)
        }
    }

    private func persist() {
        if let data = try? PropertyListEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }
}
