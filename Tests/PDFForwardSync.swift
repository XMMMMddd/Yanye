import AppKit
import PDFKit

@main
struct PDFForwardSyncTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        wrappedFormula()
        crossPageWord()
        pageBreakInsideParagraph()
        ambiguousLocation()
        preservesHorizontalScroll()
        optionScrollZoomsAtPointer()
        outlineHeadingUsesPrintedTitle()
        reverseRepeatedWords()
        reverseTitleUsesDeclarations()
        reverseInlineMath()
        try await externalBuildReplacesPreviewAndSyncTogether()
        print("PDF preview tests passed")
    }

    @MainActor private static func externalBuildReplacesPreviewAndSyncTogether() async throws {
        guard let engine = Typesetter.executable("pdflatex"), Typesetter.executable("synctex") != nil else {
            print("Skipping external build test: pdflatex and synctex are required")
            return
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("YanYe-PDFTest-\(UUID())").resolvingSymlinksInPath()
        let staging = folder.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let source = folder.appendingPathComponent("main.tex")
        let pdf = folder.appendingPathComponent("main.pdf")
        let map = folder.appendingPathComponent("main.synctex.gz")

        func compile(_ text: String, to output: URL) async throws {
            try text.write(to: source, atomically: true, encoding: .utf8)
            try await Task.detached {
                let process = Process()
                process.executableURL = engine
                process.currentDirectoryURL = folder
                process.arguments = ["-synctex=1", "-interaction=batchmode", "-halt-on-error",
                                     "-output-directory=\(output.path)", "./main.tex"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                precondition(process.terminationStatus == 0, "External TeX build failed")
            }.value
        }

        func waitFor(_ description: String, _ condition: @MainActor () -> Bool) async throws {
            for _ in 0..<120 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            preconditionFailure("Timed out waiting for \(description)")
        }

        let preamble = "\\documentclass{article}\n\\begin{document}\n"
        let first = preamble + "Original text.\n\\end{document}\n"
        let second = preamble + "% Move the destination.\n\nReplacement text.\n\\end{document}\n"
        try await compile(first, to: folder)
        let model = try Workspace(file: source)
        defer { model.cleanup() }
        try await waitFor("initial synchronized preview") { model.syncDocument != nil }
        let initial = model.documentPreview!
        let initialSync = initial.syncDocument!
        precondition(initialSync.pdf != pdf, "SyncTeX must use the displayed PDF snapshot")
        let firstLocation = Typesetter.forward(initialSync, file: source, line: 3)!

        try await compile(second, to: staging)
        let nextPDF = try Data(contentsOf: staging.appendingPathComponent("main.pdf"))
        try nextPDF.write(to: pdf, options: .atomic)
        try await waitFor("replacement PDF") { model.pdfData == nextPDF }
        precondition(model.syncDocument == nil, "Replacement PDF must not use the previous sidecar")
        precondition(Typesetter.reverse(initialSync, location: firstLocation)?.line == 3,
                     "Replacing disk outputs must not invalidate a retained snapshot")

        try fm.removeItem(at: map)
        try fm.copyItem(at: staging.appendingPathComponent("main.synctex.gz"), to: map)
        try await waitFor("late sidecar and refreshed source") { model.syncDocument != nil && model.text == second }
        let location = Typesetter.forward(model.syncDocument!, file: source, line: 5)!
        model.syncToSource(location)
        try await waitFor("reverse jump to replacement source") { model.cursor.line == 5 }

        model.edit(second + "% Unsaved edits\n")
        try await compile(first, to: folder)
        try await waitFor("second external rebuild") { model.syncDocument != nil && model.pdfData != nextPDF }
        model.syncToSource(Typesetter.forward(model.syncDocument!, file: source, line: 3)!)
        try await waitFor("warning for uncompiled edits") { model.statusMessage?.contains("未排版") == true }
        precondition(model.text == second + "% Unsaved edits\n", "External builds must preserve unsaved edits")

        let landscape = #"""
        \documentclass{article}
        \usepackage{pdflscape}
        \begin{document}
        Portrait text on a separate page.
        \begin{landscape}
        \begin{table}[htbp]
        \centering
        \caption{Rotated estimates for the examples}
        \begin{tabular}{lll}
        Exposure & Outcome & Decision \\
        Alpha & Alpine birth & Not rejected \\
        Beta & Bright daylight & Unavailable \\
        Gamma & Gentle breeze & Not rejected \\
        Delta & Cool evening & Rejected \\
        Epsilon & Quiet river & Unavailable \\
        Zeta & Open ocean & Rejected \\
        Eta & Morning frost & Unavailable \\
        Theta & Rolling hills & Not rejected \\
        Iota & Fallen leaves & Rejected \\
        Kappa & Silver moon & Unavailable \\
        \end{tabular}
        \end{table}
        \end{landscape}
        \end{document}
        """#
        try await compile(landscape, to: folder)
        let rotated = try Workspace(file: source)
        defer { rotated.cleanup() }
        try await waitFor("landscape preview") { rotated.syncDocument != nil }
        let paper = PaperView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        paper.workspace = rotated
        paper.load(rotated.pdfData)
        paper.loadedPreviewRevision = rotated.pdfRevision
        let page = paper.document!.page(at: 1)!
        precondition(page.rotation == 90)
        let rendered = page.string! as NSString
        let caption = rendered.range(of: "Rotated estimates")
        let firstUnavailable = rendered.range(of: "Unavailable")
        let lastUnavailable = rendered.range(of: "Unavailable", options: .backwards)
        for (range, line, word) in [(caption, 8, "Rotated"), (firstUnavailable, 12, "Unavailable"), (lastUnavailable, 20, "Unavailable")] {
            let glyph = page.selection(for: NSRange(location: range.location + 1, length: 1))!.bounds(for: page)
            paper.syncToSource(at: CGPoint(x: glyph.midX, y: glyph.midY), on: page)
            try await waitFor("landscape reverse jump to line \(line)") { rotated.cursor.line == line }
            precondition(rotated.revealIndicator.map { (landscape as NSString).substring(with: $0) } == word)
        }
    }

    @MainActor private static func wrappedFormula() {
        let paper = makePreview([
            ["An unrelated line with exp(x).",
             "The model uses weights proportional to exp(−Δ",
             "BIC/2) among the eligible fitted candidates.",
             "With a stricter cutoff P < 0.05 we repeated the analysis."]
        ])
        let source = #"""
        The model uses weights proportional to \(\exp(-\Delta\mathrm{BIC}/2)\)
        among the eligible fitted candidates.

        With a stricter cutoff \threshold\ we repeated the analysis.
        """#
        let page = paper.document!.page(at: 0)!
        let wrongLine = hint(page, "An unrelated line with exp(x).")
        let otherLine = hint(page, "With a stricter cutoff")
        let expression = (source as NSString).range(of: #"\(\exp(-\Delta\mathrm{BIC}/2)\)"#)
        for offset in [0, 4, 13, expression.length - 1] {
            let query = PDFSyncText(source: source, caret: expression.location + offset,
                                    math: TeXMathMap(source), macros: [:])
            precondition(paper.locate([wrongLine, otherLine], text: query))
            let markers = page.annotations.filter { $0.type == "Square" }
            precondition(markers.count == 2)
            verify(markers, contain: ["exp(−Δ", "BIC/2)"], on: page)
        }

        let macro = (source as NSString).range(of: #"\threshold"#)
        let query = PDFSyncText(source: source, caret: macro.location + 3, math: TeXMathMap(source),
                                macros: [#"\threshold"#: #"\ensuremath{P < 0.05}"#])
        precondition(paper.locate([wrongLine, otherLine], text: query))
        let markers = page.annotations.filter { $0.type == "Square" }
        precondition(markers.count == 1)
        verify(markers, contain: ["P < 0.05"], on: page)
    }

    @MainActor private static func crossPageWord() {
        let paper = makePreview([
            ["That value was excluded from the final model."],
            ["With independent validation in another cohort, that value was",
             "retained as the final sensitivity estimate."]
        ])
        let source = "With independent validation in another cohort, that value was\nretained as the final sensitivity estimate."
        let caret = (source as NSString).range(of: "value").location + 2
        let query = PDFSyncText(source: source, caret: caret, math: TeXMathMap(source), macros: [:])
        let first = paper.document!.page(at: 0)!
        let second = paper.document!.page(at: 1)!
        precondition(paper.locate([hint(first, "That value was excluded")], text: query))
        precondition(first.annotations.isEmpty)
        verify(second.annotations, contain: ["value"], on: second)
    }

    @MainActor private static func ambiguousLocation() {
        let paper = makePreview([["Same repeated text twice.", "Same repeated text twice."]])
        let page = paper.document!.page(at: 0)!
        let source = "Same repeated text twice."
        let query = PDFSyncText(source: source, caret: 8, math: TeXMathMap(source), macros: [:])
        let range = (page.string! as NSString).range(of: source, options: .backwards)
        let first = hint(page, source)
        let second = hint(page, range: range)
        precondition(paper.locate([first], text: query))
        precondition(!paper.locate([first, second], text: query))
        precondition(page.annotations.isEmpty)
    }

    @MainActor private static func pageBreakInsideParagraph() {
        let opening = "With independent validation and strong agreement, the value"
        let paper = makePreview([
            ["That prior study found the value 0.025 remained significant.", opening],
            ["0.025 remained significant."]
        ])
        let source = opening + #" \(0.025\) remained significant."#
        let caret = (source as NSString).range(of: "0.025").location + 2
        let query = PDFSyncText(source: source, caret: caret, math: TeXMathMap(source), macros: [:])
        let first = paper.document!.page(at: 0)!
        let second = paper.document!.page(at: 1)!
        precondition(paper.locate([hint(first, opening), hint(second, "0.025 remained significant.")], text: query))
        precondition(first.annotations.isEmpty)
        verify(second.annotations, contain: ["0.025"], on: second)
    }

    @MainActor private static func preservesHorizontalScroll() {
        let text = "Forward sync destination."
        let lines = ["Start of the page."] + Array(repeating: "Content above the destination.", count: 11) + [text]
        let paper = makePreview([lines, lines])
        paper.displayMode = .singlePageContinuous
        paper.changeZoom(increase: true)
        paper.scaleFactor = 2
        paper.layoutSubtreeIfNeeded()
        let scroll = paper.documentView!.enclosingScrollView!
        let clip = scroll.contentView
        let viewport = clip.bounds
        var panned = viewport
        panned.origin.x += 300
        clip.scroll(to: clip.constrainBoundsRect(panned).origin)
        scroll.reflectScrolledClipView(clip)
        let horizontal = clip.bounds.minX
        precondition(horizontal > viewport.minX + 100, "The preview must be zoomed and panned for this test.")

        for index in [0, 1, 0] {
            let page = paper.document!.page(at: index)!
            let destination = hint(page, text)
            let box = destination.rect(on: page, displayBox: paper.displayBox)
            let previousY = clip.bounds.minY
            precondition(paper.locate([destination], text: nil))
            precondition(abs(clip.bounds.minX - horizontal) < 1,
                         "Forward sync changed the horizontal scroll from \(horizontal) to \(clip.bounds.minX).")
            precondition(abs(clip.bounds.minY - previousY) > 50)
            let center = paper.convert(CGPoint(x: box.midX, y: box.midY), from: page)
            let y = clip.convert(center, from: paper).y
            precondition((clip.bounds.minY...clip.bounds.maxY).contains(y))
        }
    }

    @MainActor private static func optionScrollZoomsAtPointer() {
        let paper = makePreview([["Page one"], ["Page two"]])
        paper.displayMode = .singlePageContinuous
        paper.minScaleFactor = 0.2
        paper.maxScaleFactor = 4
        paper.changeZoom(increase: true)
        paper.scaleFactor = 1.6
        paper.layoutSubtreeIfNeeded()
        let clip = paper.documentView!.enclosingScrollView!.contentView
        var viewport = clip.bounds
        viewport.origin = NSPoint(x: 140, y: 100)
        clip.scroll(to: clip.constrainBoundsRect(viewport).origin)
        let point = NSPoint(x: 200, y: 180)
        let page = paper.page(for: point, nearest: false)!
        let anchor = paper.convert(point, to: page)
        let original = paper.scaleFactor

        func wheel(_ delta: Int32, flags: CGEventFlags = .maskAlternate, precise: Bool = false) -> NSEvent {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
            event.flags = flags
            return NSEvent(cgEvent: event)!
        }

        precondition(!paper.handleScrollZoom(wheel(1, flags: []), at: point))
        precondition(!paper.handleScrollZoom(wheel(1, flags: [.maskAlternate, .maskCommand]), at: point))
        precondition(paper.scaleFactor == original)
        precondition(paper.handleScrollZoom(wheel(1), at: point))
        precondition(paper.scaleFactor > original)
        let relocated = paper.convert(anchor, from: page)
        precondition(hypot(relocated.x - point.x, relocated.y - point.y) < 2,
                     "The PDF point moved away from the pointer during zoom.")
        precondition(paper.handleScrollZoom(wheel(-1), at: point))
        precondition(abs(paper.scaleFactor - original) < 0.01)
        precondition(paper.handleScrollZoom(wheel(4, precise: true), at: point))
        precondition(paper.scaleFactor > original && paper.scaleFactor < original * 1.15)
        precondition(paper.handleScrollZoom(wheel(150), at: point))
        precondition(paper.scaleFactor == paper.maxScaleFactor)
        precondition(paper.handleScrollZoom(wheel(-150), at: point))
        precondition(paper.scaleFactor == paper.minScaleFactor)
    }

    @MainActor private static func reverseRepeatedWords() {
        let source = #"""
        The first sample qualified for the study. The second sample was excluded from the estimate.
        A second analysis used a common estimator.
        """#
        let paper = makePreview([
            ["The first sample qualified for the study.",
             "The second sample was excluded from the estimate.",
             "A second analysis used a common estimator."]
        ])
        let page = paper.document!.page(at: 0)!
        let rendered = page.string! as NSString
        let fullSource = source as NSString
        let hint = fullSource.lineRange(for: fullSource.range(of: "first"))
        for (phrase, word) in [("first sample", "sample"), ("second sample", "sample"), ("common estimator", "estimator")] {
            let ink = rendered.range(of: phrase)
            let tex = fullSource.range(of: phrase)
            let offset = (phrase as NSString).range(of: word).location
            precondition(ink.location != NSNotFound && tex.location != NSNotFound, "Missing fixture phrase \(phrase).")
            let target = NSRange(location: ink.location + offset, length: word.utf16.count)
            let glyph = NSRange(location: target.location + 1, length: 1)
            let clicked = page.selection(for: glyph)!.bounds(for: page)
            guard let query = PDFSyncText.ReverseQuery(page: .init(rendered as String),
                    clickedAt: CGPoint(x: clicked.midX, y: clicked.midY), on: page) else {
                fatalError("Missing clicked text for \(phrase), target \(target), glyph bounds \(clicked)")
            }
            let match = query.match(near: hint, math: TeXMathMap(source), macros: [:])
            precondition(match?.caret == tex.location + offset && match?.range.length == target.length,
                         "Reverse sync selected the wrong word for \(phrase).")
        }
        let stale = "An unrelated new paragraph replaced the earlier results."
        let at = rendered.range(of: "excluded").location
        let query = PDFSyncText.ReverseQuery(page: .init(rendered as String), character: at)!
        precondition(query.match(near: NSRange(location: 0, length: stale.utf16.count),
                                 math: TeXMathMap(stale), macros: [:]) == nil)
    }

    @MainActor private static func outlineHeadingUsesPrintedTitle() {
        let source = #"""
        \section[Short name]{
          \textbf{Extended heading spanning source lines}
        }
        This paragraph supplies context for the heading.
        """#
        let paper = makePreview([
            ["Short name appears in running text.",
             "2  Extended heading spanning source lines",
             "This paragraph supplies context for the heading."]
        ])
        let page = paper.document!.page(at: 0)!
        let title = Manuscript(source).headings[0].contentRange
        let query = PDFSyncText(source: source, caret: title.location, math: TeXMathMap(source), macros: [:], title: title)
        precondition(paper.locate([hint(page, "Extended heading spanning source lines")], text: query))
        verify(page.annotations, contain: ["Extended heading spanning source lines"], on: page)
    }

    @MainActor private static func reverseTitleUsesDeclarations() {
        let source = #"""
        \documentclass{article}
        \title[Running title]{A \textbf{Reliable} Estimate}
        \author{Ada Analytical}
        \date{}
        """# + String(repeating: "\n% Preamble settings", count: 18) + "\n" + #"""
        \begin{document}
        \maketitle
        A reliable estimate depends on the sampling method.
        \end{document}
        """#
        let original = source as NSString
        let rendered = "A Reliable Estimate\nAda Analytical\nA reliable estimate depends on the sampling method." as NSString
        let page = PDFSyncText.PageText(rendered as String)
        let hint = original.range(of: #"\maketitle"#)
        for word in ["Reliable", "Analytical"] {
            let clicked = rendered.range(of: word)
            let query = PDFSyncText.ReverseQuery(page: page, character: clicked.location)!
            let match = query.match(near: hint, math: TeXMathMap(source), macros: [:])
            precondition(match?.range == original.range(of: word), "Reverse sync should find \(word) in the title metadata.")
        }
    }

    @MainActor private static func reverseInlineMath() {
        let source = #"The first estimate was \(-0.210\) in the validation sample. Model weights are proportional to \(\exp(-\Delta\mathrm{BIC}/2)\) among eligible fits."#
        let rendered = "The first estimate was −0.210 in the validation sample. Model weights are proportional to exp(−∆BIC/2) among eligible fits." as NSString
        let fullSource = source as NSString
        let hint = NSRange(location: 0, length: fullSource.length)
        for (pdf, tex) in [("−0.210", "-0.210"), ("exp", #"\exp"#), ("∆", #"\(\exp(-\Delta\mathrm{BIC}/2)\)"#)] {
            let query = PDFSyncText.ReverseQuery(page: .init(rendered as String), character: rendered.range(of: pdf).location)!
            let match = query.match(near: hint, math: TeXMathMap(source), macros: [:])
            precondition(match?.range == fullSource.range(of: tex), "Reverse sync missed the source for \(pdf).")
        }
    }

    @MainActor private static func makePreview(_ pages: [[String]]) -> PaperView {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var media = CGRect(x: 0, y: 0, width: 520, height: 420)
        let context = CGContext(consumer: consumer, mediaBox: &media, nil)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for lines in pages {
            context.beginPDFPage(nil)
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 30, y: 370 - index * 26),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
            }
            context.endPDFPage()
        }
        NSGraphicsContext.restoreGraphicsState()
        context.closePDF()
        let paper = PaperView(frame: CGRect(x: 0, y: 0, width: 540, height: 440))
        paper.load(data as Data)
        return paper
    }

    @MainActor private static func hint(_ page: PDFPage, _ text: String) -> Typesetter.ForwardMatch {
        hint(page, range: (page.string! as NSString).range(of: text))
    }

    @MainActor private static func hint(_ page: PDFPage, range: NSRange) -> Typesetter.ForwardMatch {
        let pdf = page.bounds(for: .mediaBox)
        let line = page.selection(for: range)!.bounds(for: page)
        let rect = CGRect(x: pdf.minX, y: pdf.maxY - line.maxY, width: pdf.width, height: line.height)
        let number = page.document!.index(for: page) + 1
        return Typesetter.ForwardMatch(location: .init(page: number, x: rect.midX, y: rect.midY), bounds: rect)
    }

    @MainActor private static func verify(_ markers: [PDFAnnotation], contain texts: [String], on page: PDFPage) {
        for text in texts {
            let range = (page.string! as NSString).range(of: text, options: .backwards)
            let bounds = page.selection(for: range)!.bounds(for: page)
            precondition(markers.contains {
                $0.bounds.contains(CGPoint(x: bounds.midX, y: bounds.midY)) && $0.bounds.width < bounds.width + 8
            }, "Expected a narrow highlight for \(text), got \(markers.map(\.bounds))")
        }
    }
}
