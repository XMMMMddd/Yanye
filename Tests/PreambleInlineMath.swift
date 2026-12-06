import AppKit
import WebKit

@main
struct PreambleInlineMathTests {
    @MainActor static func main() async {
        _ = NSApplication.shared
        testMacroExtractionAndResolution()
        testProseScanningAndExclusions()
        testTrailingControlSpaceAndLineBreaks()
        await testKaTeXRendering()
        print("Preamble inline math tests passed")
    }

    private static func testMacroExtractionAndResolution() {
        let main = #"""
        \documentclass{article}
        \input{macros}
        \newcommand{\etal}{\textit{et al.}}
        \newcommand{\R}{\mathbb{R}}
        \DeclareMathOperator{\Var}{Var}
        \newcommand{\price}{\$100}
        \def\defcutoff{$p < 10^{-5}$}
        \NewDocumentCommand{\xparsecutoff}{}{\ensuremath{\chi^2 > 3.84}}
        \begin{document}
        Hello \widecutoff.
        \end{document}
        """#
        let macrosTex = #"""
        \newcommand{\pcut}{5 \times 10^{-8}}
        \newcommand{\widecutoff}{\ensuremath{P < \pcut}\xspace}
        \newcommand{\strictcutoff}{$p < 0.05$\xspace}
        \newcommand{\aliascutoff}{\widecutoff}
        \newcommand{\mixedcutoff}{two-sided $p < 5 \times 10^{-8}$\xspace}
        \newcommand{\pval}[1]{\ensuremath{p = #1}}
        """#
        let chapter = #"""
        We applied \widecutoff\ and \defcutoff\ and \xparsecutoff\ and \pval{0.01}.
        """#

        let sources: [String: PreviewMacroSource] = [
            "main.tex": PreviewMacroSource(in: TeXStructure.code(in: main)),
            "macros.tex": PreviewMacroSource(in: TeXStructure.code(in: macrosTex)),
            "chapter.tex": PreviewMacroSource(in: TeXStructure.code(in: chapter)),
        ]

        // Include from main.tex when editing main.tex
        let resolvedMain = PreviewMacroSource.resolveDefinitions(in: sources, root: "main.tex", active: "main.tex")
        precondition(resolvedMain["\\widecutoff"]?.replacement == #"\ensuremath{P < \pcut}\xspace"#)
        precondition(resolvedMain["\\defcutoff"]?.replacement == #"$p < 10^{-5}$"#)
        precondition(resolvedMain["\\xparsecutoff"]?.replacement == #"\ensuremath{\chi^2 > 3.84}"#)
        precondition(resolvedMain["\\pval"]?.arguments == 1)

        // Infer parent main.tex -> macros.tex even if chapter.tex lacks %!TEX root
        let chapterWithInclude = [
            "main.tex": PreviewMacroSource(in: TeXStructure.code(in: "\\input{macros}\n\\input{chapter}")),
            "macros.tex": PreviewMacroSource(in: TeXStructure.code(in: macrosTex)),
            "chapter.tex": PreviewMacroSource(in: TeXStructure.code(in: chapter)),
        ]
        let resolvedChapter = PreviewMacroSource.resolveDefinitions(in: chapterWithInclude, root: "chapter.tex", active: "chapter.tex")
        precondition(resolvedChapter["\\widecutoff"] != nil, "Should resolve macros from parent main.tex")

        let (specs, mathDefs) = PreviewMacroInline.resolvedInlineSpecs(from: resolvedMain)
        precondition(specs["\\widecutoff"] == 0)
        precondition(specs["\\strictcutoff"] == 0)
        precondition(specs["\\aliascutoff"] == 0)
        precondition(specs["\\mixedcutoff"] == 0)
        precondition(specs["\\defcutoff"] == 0)
        precondition(specs["\\xparsecutoff"] == 0)
        precondition(specs["\\pval"] == 1)

        // Non-prose-formula macros must NOT be treated as inline prose formulas
        precondition(specs["\\etal"] == nil)
        precondition(specs["\\R"] == nil)
        precondition(specs["\\Var"] == nil)
        precondition(specs["\\price"] == nil)
        precondition(specs["\\pcut"] == nil)

        precondition(mathDefs["\\widecutoff"] == #"P < \pcut"#)
        precondition(mathDefs["\\strictcutoff"] == #"p < 0.05"#)
        precondition(mathDefs["\\aliascutoff"] == #"P < \pcut"#)
        precondition(mathDefs["\\mixedcutoff"] == #"\text{two-sided }p < 5 \times 10^{-8}"#)
        precondition(mathDefs["\\pval"] == #"p = #1"#)
    }

    private static func testProseScanningAndExclusions() {
        let source = #"""
        \newcommand{\widecutoff}{\ensuremath{P < 5 \times 10^{-8}}}
        \newcommand{\strictcutoff}{$p < 0.05$}
        \newcommand{\alias}{\widecutoff}
        \newcommand{\pval}[1]{\ensuremath{p = #1}}
        \newcommand{\E}{\ensuremath{\mathbb{E}}}
        \begin{document}
        % \widecutoff in comment should be ignored
        We first applied the two-sided \widecutoff\
        threshold. Prioritizing larger $|Z|$ and $r^2 \le 0.01$ among SNPs.\supercite{chang2015plink}
        We applied the stricter screen (nominal two-sided \strictcutoff) and \widecutoff{} and \pval{0.01} and \E.
        Inside math: $\widecutoff + 1$.
        Escaped line break: \\widecutoff.
        Inside label: \label{eq:\widecutoff}.
        \end{document}
        """#
        let map = TeXMathMap(source)
        let definitions = PreviewMacroSource.resolveDefinitions(
            in: ["doc.tex": PreviewMacroSource(in: TeXStructure.code(in: source))],
            root: "doc.tex", active: "doc.tex"
        )
        let items = PreviewMacroInline.inlineItems(in: map, definitions: definitions)
        let ns = source as NSString
        let substrings = items.map { ns.substring(with: $0.range) }

        let expected = [
            #"$p < 0.05$"#,        // inside \newcommand{\strictcutoff}{...}
            #"\widecutoff\"#,      // prose usage with trailing control space
            #"$|Z|$"#,             // inline math
            #"$r^2 \le 0.01$"#,    // inline math
            #"\strictcutoff"#,     // prose usage inside parens
            #"\widecutoff{}"#,     // prose usage with empty brace spacer
            #"\pval{0.01}"#,       // 1-arg macro usage
            #"\E"#,                // 1-letter macro usage
            #"$\widecutoff + 1$"#, // math region containing macro
        ]
        precondition(substrings == expected, "Got \(substrings), expected \(expected)")

        // Verify sorting, non-overlap, and strict interior body invariant for all items
        for index in items.indices {
            let item = items[index]
            precondition(item.range.location < item.body.location, "Body must start strictly inside range: \(ns.substring(with: item.range))")
            precondition(NSMaxRange(item.body) < NSMaxRange(item.range), "Body must end strictly inside range: \(ns.substring(with: item.range))")
            if index + 1 < items.count {
                precondition(NSMaxRange(item.range) <= items[index + 1].range.location, "Items must be sorted and non-overlapping")
            }
        }
    }

    private static func testTrailingControlSpaceAndLineBreaks() {
        let source = #"""
        \newcommand{\widecutoff}{\ensuremath{p < 10^{-5}}}
        \begin{document}
        Line break right after macro: \widecutoff\\
        Next line and \widecutoff\ threshold and \widecutoffValue.
        \end{document}
        """#
        let map = TeXMathMap(source)
        let definitions = PreviewMacroSource.resolveDefinitions(
            in: ["doc.tex": PreviewMacroSource(in: TeXStructure.code(in: source))],
            root: "doc.tex", active: "doc.tex"
        )
        let items = PreviewMacroInline.inlineItems(in: map, definitions: definitions)
        let ns = source as NSString
        let substrings = items.map { ns.substring(with: $0.range) }
        precondition(substrings == [#"\widecutoff"#, #"\widecutoff\"#], "Got \(substrings)")
    }

    @MainActor private static func testKaTeXRendering() async {
        final class Loader: NSObject, WKNavigationDelegate {
            var continuation: CheckedContinuation<Void, Never>?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                continuation?.resume()
                continuation = nil
            }
        }
        let htmlURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/YanYe/Resources/MathPreview/preview.html")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 768, height: 512), configuration: config)
        let loader = Loader()
        web.navigationDelegate = loader
        await withCheckedContinuation { cont in
            loader.continuation = cont
            web.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        }

        let source = #"""
        \newcommand{\pcut}{5 \times 10^{-8}}
        \newcommand{\widecutoff}{\ensuremath{P < \pcut}\xspace}
        \newcommand{\strictcutoff}{$p < 0.05$\xspace}
        \newcommand{\mixed}{two-sided $p < 5 \times 10^{-8}$\xspace}
        \newcommand{\pval}[1]{\ensuremath{p = #1}}
        \begin{document}
        \widecutoff\ \strictcutoff\ \mixed\ \pval{0.01} $\widecutoff$
        \end{document}
        """#
        let map = TeXMathMap(source)
        let definitions = PreviewMacroSource.resolveDefinitions(
            in: ["doc.tex": PreviewMacroSource(in: TeXStructure.code(in: source))],
            root: "doc.tex", active: "doc.tex"
        )
        let items = PreviewMacroInline.inlineItems(in: map, definitions: definitions)
        let formulas = items.map(\.formula)
        precondition(formulas.count == 7) // 2 inside preamble $...$ + 5 in document body

        let result = try! await web.callAsyncJavaScript(
            "return await renderFormulaAtlas(formulas, size)",
            arguments: ["formulas": formulas.map(\.scriptArguments), "size": 24],
            in: nil, contentWorld: .page
        )
        let boxes = result as! [Any]
        precondition(boxes.count == formulas.count)
        for (index, box) in boxes.enumerated() {
            guard let metrics = box as? [Double], metrics.count == 5, metrics[2] > 0, metrics[3] > 0 else {
                preconditionFailure("KaTeX failed to render formula \(index): \(formulas[index].expression) with \(formulas[index].macros)")
            }
        }
    }
}
