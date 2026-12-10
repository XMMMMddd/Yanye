import AppKit
import PDFKit

@main
struct PDFForwardSyncTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        if ProcessInfo.processInfo.environment["YANYE_TEST_PANE_MOTION"] == "1" {
            app.setActivationPolicy(.regular)
        }
        Task {
            do { try await run(); exit(0) }
            catch { print(error); exit(1) }
        }
        app.run()
    }

    @MainActor private static func run() async throws {
        if ProcessInfo.processInfo.environment["YANYE_TEST_PANE_MOTION"] == "1" {
            try await sourceScrollerFollowsSidebarTransition()
        }
        wrappedFormula()
        wordBeforeMarginLineNumber()
        crossPageWord()
        pageBreakInsideParagraph()
        ambiguousLocation()
        preservesHorizontalScroll()
        optionScrollZoomsAtPointer()
        outlineHeadingUsesPrintedTitle()
        reverseRepeatedWords()
        reverseTitleUsesDeclarations()
        reverseTextBetweenFormulas()
        reverseInlineMath()
        try await continuousScrollAndReloadUpdatesPageIndicator()
        try await externalBuildReplacesPreviewAndSyncTogether()
        print("PDF preview tests passed")
    }

    @MainActor private static func sourceScrollerFollowsSidebarTransition() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("YanYe-Scroller-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("main.tex")
        let paragraph = "Among these 81 single-SNP pairs, 8 pairs reached $P < 0.05$ in the sensitivity analysis. Five positive and three negative estimates were recorded. Cognitive performance explained several results with $P < 3.31 \\times 10^{-5}$."
        let prose = (1...200).map { row in
            "Paragraph \(row). " + String(repeating: paragraph + " ", count: row < 145 ? 1 : 2) + "\n\n"
        }.joined()
        let text = "\\documentclass{article}\n\\begin{document}\n\\section{Results}\n" + prose + "\\end{document}\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let controller = try ManuscriptWindow(file: file, example: false)
        defer { controller.close() }
        let model = controller.model
        model.showingOutline = false
        model.showingPreview = true
        model.showingAcademicAudit = false
        controller.showWindow(nil)
        let window = controller.window!
        window.setFrame(NSRect(x: 100, y: 100, width: 1400, height: 850), display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .seconds(1))
        for _ in 0..<20 where !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(window.isKeyWindow, "Scrollbar motion check requires a foreground window")

        let editor = model.editor!
        window.makeFirstResponder(nil)
        let scroll = editor.enclosingScrollView!
        scroll.scrollerStyle = .legacy
        let clip = scroll.contentView
        let bar = scroll.verticalScroller!
        scroll.layoutSubtreeIfNeeded()
        editor.layoutManager!.ensureLayout(for: editor.textContainer!)
        editor.sizeToFit()
        let focus = (text as NSString).range(of: "Paragraph 135.")
        editor.scrollRangeToCenter(NSRange(location: focus.location + 60, length: 0))
        try await Task.sleep(for: .seconds(1))
        precondition(bar.isEnabled && bar.doubleValue > 0.2 && bar.doubleValue < 0.8,
                     "Fixture needs a visible knob partway down the track, got \(bar.doubleValue)")

        for open in [true, false] {
            let initialWidth = clip.bounds.width
            let initialKnob = bar.rect(for: .knob)
            var samples = [(width: initialWidth, knob: initialKnob)]
            model.showingOutline = open
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(2)
            while clock.now < deadline {
                try await Task.sleep(for: .milliseconds(8))
                let sample = (width: clip.bounds.width, knob: bar.rect(for: .knob))
                if sample != samples.last! { samples.append(sample) }
            }
            let finalWidth = clip.bounds.width
            let intermediate = samples.filter { abs($0.width - initialWidth) > 1 && abs($0.width - finalWidth) > 1 }
            precondition(intermediate.count >= 4, "Sidebar must animate through intermediate source widths: \(samples.map(\.width))")
            precondition(intermediate.allSatisfy { $0.knob == initialKnob },
                         "Source knob changed while the sidebar was still moving: \(intermediate)")
            let positions = samples.map { $0.knob.midY }
            let direction: CGFloat = positions.last! >= positions.first! ? 1 : -1
            precondition(zip(positions, positions.dropFirst()).allSatisfy { ($1 - $0) * direction >= -1 },
                         "Source knob reversed during the transition: \(positions)")
            precondition(abs(bar.knobProportion - clip.bounds.height / editor.frame.height) < 0.002,
                         "Settled source knob must reflect the actual document height")
        }
        print("PASS source scrollbar remains steady through sidebar reflow and settles to the native position")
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

    @MainActor private static func wordBeforeMarginLineNumber() {
        let paper = makePreview([
            ["With the same test, the estimates were negative with IVW and dIVW",
             "(−0.129) reaching the threshold in the validation sample."]
        ], lineNumbers: true)
        let page = paper.document!.page(at: 0)!
        let source = #"With the same test, the estimates were negative with IVW and dIVW (\(-0.129\)) reaching the threshold in the validation sample."#
        let caret = (source as NSString).range(of: "dIVW").location + 2
        let query = PDFSyncText(source: source, caret: caret, math: TeXMathMap(source), macros: [:])
        let prefix = (page.string! as NSString).range(of: "dIV")
        let bounds = page.selection(for: prefix)!.bounds(for: page)
        precondition(paper.locate([hint(page, range: prefix)], text: query))
        let markers = page.annotations.filter { $0.type == "Square" }
        precondition(markers.count == 1)
        let marker = markers[0].bounds
        let advance = ("W" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width
        precondition(abs(marker.minX - (bounds.minX - 2)) < 2 &&
                     abs(marker.maxX - (bounds.maxX + advance + 2)) < 2 &&
                     marker.contains(CGPoint(x: bounds.midX, y: bounds.midY)),
                     "The highlight should cover all of dIVW without reaching into the preceding text: \(marker)")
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
        \documentclass{article}
        \makeatletter
        \renewcommand\subsubsection{\@startsection{subsubsection}{3}{\z@}%
          {-2.5ex}{1ex}{\normalfont\bfseries}}
        \makeatother
        \section{Preamble heading}
        % \begin{document}
        \begin {document}
        \begin{abstract}Summary\end{abstract}
        \section* [Short name]{
          \textbf{Extended heading spanning source lines}
        }
        This paragraph supplies context for the heading.
        \subsection{方法}
        \subsubsection*{分析}
        \paragraph{Details}
        \end{document}
        \section{Trailing heading}
        """#
        let outline = Manuscript(source).outline
        precondition(outline.rows.map(\.heading.title) == ["Extended heading spanning source lines", "方法", "分析"])
        precondition(outline.rows.map(\.depth) == [0, 1, 2])
        precondition(outline.visibleRows(collapsed: [outline.rows[0].id]).count == 1)

        let fragment = #"""
        \renewcommand\section{\@startsection{section}{1}{0pt}{1ex}{1ex}{\bfseries}}
        \newcommand{\sample}{\begin{document}\section{Macro heading}}
        \begin{verbatim}
        \section{Example heading}
        \end{verbatim}
        % \section{Commented heading}
        \section{子文件章节}
        """#
        let fragmentOutline = Manuscript(fragment, countWords: false).outline
        precondition(fragmentOutline.rows.map(\.heading.title) == ["子文件章节"])
        precondition(fragmentOutline.rows[0].heading.offset == (fragment as NSString).range(of: #"\section{子文件章节}"#).location)

        let paper = makePreview([
            ["Short name appears in running text.",
             "2  Extended heading spanning source lines",
             "This paragraph supplies context for the heading."]
        ])
        let page = paper.document!.page(at: 0)!
        let title = outline.rows[0].heading.contentRange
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

    @MainActor private static func reverseTextBetweenFormulas() {
        let source = #"""
        The primary estimate included dIVW \(0.298\). The test rejected that estimate (\(P\) value \(=7.08\times10^{-9}\)); IVW (\(-0.214\), 95\% CI \(-0.449\) to \(0.020\)) and dIVW (\(-0.219\), 95\% CI \(-0.465\) to \(0.026\)) attenuated with CIs crossing zero, and the weighted median estimator had fewer than three SNPs.
        """# as NSString
        let rendered = """
        The primary estimate included dIVW 0.298. The test rejected that estimate (P value = 7.08 × 10−9); IVW367
        (−0.214, 95% CI−0.449 to 0.020) and368
        dIVW (−0.219, 95% CI−0.465 to 0.026) attenuated369
        with CIs crossing zero, and the weighted median estimator had fewer than three370
        SNPs.371
        """ as NSString
        let page = PDFSyncText.PageText(rendered as String)
        let math = TeXMathMap(source as String)
        let line = NSRange(location: 0, length: source.length)
        let targets: [(String, NSString.CompareOptions)] = [("dIVW", []), ("dIVW", .backwards), ("0.026", [])]
        for (word, options) in targets {
            let clicked = rendered.range(of: word, options: options)
            let query = PDFSyncText.ReverseQuery(page: page, character: clicked.location)!
            let match = query.match(near: line, math: math, macros: [:])
            precondition(match?.range == source.range(of: word, options: options),
                         "Reverse sync should select \(word) at \(clicked) even when a nearby formula spans the click.")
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

    @MainActor private static func continuousScrollAndReloadUpdatesPageIndicator() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("YanYe-PageTest-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("main.tex")
        let pdf = folder.appendingPathComponent("main.pdf")
        let sourceText = Workspace.newSource.replacingOccurrences(of: "\\end{document}", with:
            String(repeating: "A sample paragraph that wraps as the source pane changes width.\n\n", count: 80) + "\\end{document}")
        try sourceText.write(to: source, atomically: true, encoding: .utf8)

        let controller = try ManuscriptWindow(file: source, example: false)
        controller.showWindow(nil)
        defer { controller.close() }
        let window = controller.window!
        window.setFrame(NSRect(x: 100, y: 100, width: 1200, height: 800), display: true)
        window.makeKeyAndOrderFront(nil)
        if ProcessInfo.processInfo.environment["YANYE_TEST_PANE_MOTION"] == "1" {
            NSApp.activate(ignoringOtherApps: true)
        }
        for _ in 0..<100 where controller.model.preview?.window == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let model = controller.model
        guard let preview = model.preview else {
            preconditionFailure("Expected PaperView preview")
        }

        func writePDF(_ pageCount: Int, tag: String) throws -> Data {
            let data = NSMutableData()
            var media = CGRect(x: 0, y: 0, width: 595, height: 842)
            let consumer = CGDataConsumer(data: data)!
            let context = CGContext(consumer: consumer, mediaBox: &media, nil)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for pageNumber in 1...pageCount {
                context.beginPDFPage(nil)
                ("Page \(pageNumber) (\(tag))" as NSString).draw(at: CGPoint(x: 80, y: 700),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 28)])
                context.endPDFPage()
            }
            NSGraphicsContext.restoreGraphicsState()
            context.closePDF()
            let result = data as Data
            try result.write(to: pdf, options: .atomic)
            return result
        }

        func waitForPreview(_ data: Data, pages: Int) async throws {
            for _ in 0..<120 {
                if model.pdfData == data, preview.loadedPreviewRevision == model.pdfRevision,
                   model.pageCount == pages, preview.document?.pageCount == pages { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            preconditionFailure("Expected the revised PDF and \(pages) pages in the indicator, got \(model.pageCount)")
        }

        try await waitForPreview(writePDF(32, tag: "v1"), pages: 32)
        precondition(model.page == 1 && model.pageCount == 32, "Expected 1/32, got \(model.page)/\(model.pageCount)")

        for _ in 0..<4 { preview.changeZoom(increase: true) }
        try await Task.sleep(for: .milliseconds(120))
        let docView = preview.documentView!
        let scroll = docView.enclosingScrollView!
        let clip = scroll.contentView

        for frac in [0.15, 0.45, 0.75, 0.98] {
            let y = (docView.frame.height - clip.bounds.height) * frac
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scroll.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(120))
            let expected = max(1, min(32, Int((frac * 31).rounded()) + 1))
            precondition(abs(model.page - expected) <= 2,
                         "Expected scrolled page near \(expected) at \(frac), got \(model.page)")
        }

        let targetY24 = (docView.frame.height - clip.bounds.height) * 0.74
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: targetY24))
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(120))
        let pageBeforeNext = model.page
        precondition(pageBeforeNext >= 20, "Expected scrolled page >= 20, got \(pageBeforeNext)")

        preview.goToNextPage(nil)
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.page == pageBeforeNext + 1, "goToNextPage must advance from \(pageBeforeNext), got \(model.page)")

        preview.goToPreviousPage(nil)
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.page == pageBeforeNext, "goToPreviousPage must return to \(pageBeforeNext), got \(model.page)")

        try await verifyPaneRoundTrips(controller, preview: preview, source: source)

        try await waitForPreview(writePDF(33, tag: "v2"), pages: 33)
        precondition(model.page == pageBeforeNext, "Reloading PDF must preserve page \(pageBeforeNext), got \(model.page)")

        try await waitForPreview(writePDF(2, tag: "shorter"), pages: 2)
        precondition(model.page == 2, "A shorter PDF must clamp the indicator to its last page")

        while preview.scaleFactor > 0.22 { preview.changeZoom(increase: false) }
        try await Task.sleep(for: .milliseconds(120))
        precondition(preview.visiblePages.count == 2, "Expected both pages to fit at low zoom")
        preview.goToPreviousPage(nil)
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.page == 1, "Previous page must select page 1 even when both pages are visible, got \(model.page)")
        preview.goToNextPage(nil)
        try await Task.sleep(for: .milliseconds(120))
        precondition(model.page == 2, "Next page must select page 2 even when both pages are visible, got \(model.page)")
    }

    @MainActor private static func verifyPaneRoundTrips(_ controller: ManuscriptWindow, preview: PaperView,
                                                       source: URL) async throws {
        let window = controller.window!
        let model = controller.model
        let clip = preview.documentView!.enclosingScrollView!.contentView
        let editor = model.editor!
        let selection = editor.selectedRange()
        let sourceScroll = editor.enclosingScrollView!
        let sourceClip = sourceScroll.contentView
        var sourceViewport = sourceClip.bounds
        sourceViewport.origin.y = 150
        sourceClip.scroll(to: sourceClip.constrainBoundsRect(sourceViewport).origin)
        sourceScroll.reflectScrolledClipView(sourceClip)

        func settle() async throws { try await Task.sleep(for: .milliseconds(950)) }

        func paperEdge() -> CGFloat {
            preview.convert(preview.bounds, to: nil).minX
        }

        func checkAuditMotion(open: Bool) async throws {
            let start = paperEdge()
            var samples = [start]
            model.showingAcademicAudit = open
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(1)
            while clock.now < deadline {
                try await Task.sleep(for: .milliseconds(12))
                samples.append(paperEdge())
            }
            let end = samples.last!
            precondition(abs(end - start) > 10, "Audit toggle must move the PDF divider in the test window")
            let direction: CGFloat = end > start ? 1 : -1
            let animatedSteps = zip(samples, samples.dropFirst()).map { ($1 - $0) * direction }
            precondition(animatedSteps.allSatisfy { $0 >= -0.5 }, "Audit divider reversed during one transition: \(samples)")
            if window.isKeyWindow && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                precondition(animatedSteps.filter { $0 > 0.5 }.count >= 4, "Audit divider did not animate through intermediate positions")
            }
        }

        struct Viewport {
            let frame: NSRect
            let width: CGFloat
            let scale: CGFloat
            let page: Int
            let scroll: NSPoint
            let sourceY: CGFloat
        }

        func capture() -> Viewport {
            Viewport(frame: window.frame, width: preview.frame.width, scale: preview.scaleFactor,
                     page: model.page, scroll: clip.bounds.origin, sourceY: sourceClip.bounds.minY)
        }

        func verify(_ expected: Viewport, after operation: String) {
            let actual = capture()
            precondition(abs(actual.frame.width - expected.frame.width) < 2, "\(operation) changed window width")
            precondition(abs(actual.width - expected.width) < 2,
                         "\(operation) changed PDF pane width from \(expected.width) to \(actual.width)")
            precondition(abs(actual.scale - expected.scale) < 0.005, "\(operation) changed PDF zoom")
            precondition(actual.page == expected.page, "\(operation) changed PDF page")
            precondition(abs(actual.scroll.x - expected.scroll.x) < 3 && abs(actual.scroll.y - expected.scroll.y) < 3,
                         "\(operation) moved PDF reading position from \(expected.scroll) to \(actual.scroll)")
            precondition(editor.selectedRange() == selection, "\(operation) changed source selection")
            precondition(abs(actual.sourceY - expected.sourceY) < 3,
                         "\(operation) moved source reading position from \(expected.sourceY) to \(actual.sourceY)")
        }

        func checkSourceWheelResize() async throws {
            let sourceSlot = sequence(first: editor as NSView, next: { $0.superview }).first {
                $0.identifier?.rawValue == "WorkspacePane.source"
            }!
            let panes = sourceSlot.superview!.nextResponder as! WorkspacePaneController
            let pointer = sourceSlot.convert(NSPoint(x: 100, y: sourceSlot.bounds.midY), to: nil)
            let paperPointer = preview.convert(NSPoint(x: 60, y: preview.bounds.midY), to: nil)

            func wheel(_ delta: Int32, flags: CGEventFlags = .maskShift, precise: Bool = false) -> NSEvent {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                    wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
                event.flags = flags
                return NSEvent(cgEvent: event)!
            }

            let original = capture()
            let sourceAnchor = editor.currentPresentation()!.topCharacter!
            precondition(!panes.resizeSourceForScroll(wheel(1, flags: []), at: pointer))
            precondition(!panes.resizeSourceForScroll(wheel(1, flags: [.maskShift, .maskCommand]), at: pointer))
            precondition(!panes.resizeSourceForScroll(wheel(1), at: paperPointer))
            verify(original, after: "Unclaimed source wheel events")

            precondition(panes.resizeSourceForScroll(wheel(1), at: pointer))
            try await settle()
            let resized = capture()
            precondition(resized.width < original.width - 10, "Shift-wheel must move the source/PDF divider")
            // Text wrapping may change the scroll offset while the same source text stays at the top.
            let layout = editor.layoutManager!
            let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: sourceAnchor), effectiveRange: nil)
            precondition(abs(resized.sourceY - editor.textContainerOrigin.y - line.minY) < line.height,
                         "Shift-wheel moved the top source text out of its anchored line")
            verify(Viewport(frame: original.frame, width: resized.width, scale: original.scale,
                            page: original.page, scroll: original.scroll, sourceY: resized.sourceY),
                   after: "Shift-wheel with manual PDF zoom")

            model.showingPreview = false
            try await settle()
            precondition(!panes.resizeSourceForScroll(wheel(1), at: pointer))
            model.showingPreview = true
            try await settle()
            verify(resized, after: "Restoring the Shift-wheel width")

            precondition(panes.resizeSourceForScroll(wheel(-8, precise: true), at: pointer))
            precondition(preview.bounds.width > resized.width && preview.bounds.width < original.width)
            precondition(panes.resizeSourceForScroll(wheel(150), at: pointer))
            precondition(abs(preview.bounds.width - WorkspacePaneController.Pane.paper.minimumWidth) < 1)
            precondition(panes.resizeSourceForScroll(wheel(-150), at: pointer))
            precondition(abs(sourceSlot.bounds.width - WorkspacePaneController.Pane.source.minimumWidth) < 1)
            let delta = preview.bounds.width - original.width
            precondition(panes.resizeSourceForScroll(wheel(Int32(delta.rounded()), precise: true), at: pointer))
            try await settle()
            sourceClip.scroll(to: NSPoint(x: sourceClip.bounds.minX, y: original.sourceY))
            sourceScroll.reflectScrolledClipView(sourceClip)
            verify(original, after: "Restoring the original divider position")
            print("PASS Shift-wheel resizes the source and PDF panes within their width limits")
        }

        try await settle()
        let original = capture()
        precondition(original.sourceY > 100, "Source fixture must be scrolled away from the beginning")
        try await checkSourceWheelResize()
        if ProcessInfo.processInfo.environment["YANYE_TEST_PANE_MOTION"] == "1" {
            precondition(window.isKeyWindow && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                         "Foreground motion check requires a key window with Reduce Motion off")
        }
        try await checkAuditMotion(open: true)
        try await checkAuditMotion(open: false)
        verify(original, after: "Audit round trip")
        for visibility in [\Workspace.showingOutline, \Workspace.showingPreview] {
            model[keyPath: visibility].toggle()
            try await settle()
            model[keyPath: visibility].toggle()
            try await settle()
            verify(original, after: "Pane round trip (\(visibility))")
        }

        model.gitDiffPresentation = GitDiffPresentation(id: "test", title: "main.tex", badge: "M",
            source: .workingFile(.init(id: "test", path: "main.tex", originalPath: nil, url: source,
                                       status: .modified, isStaged: false)),
            oldTitle: "Before", newTitle: "After", sideBySide: .empty, note: nil, commitFiles: [], selectedCommitFileIndex: 0)
        try await settle()
        model.dismissGitDiff()
        try await settle()
        verify(original, after: "Git diff round trip")

        model.showingAcademicAudit = true
        try await Task.sleep(for: .milliseconds(45))
        model.showingAcademicAudit = false
        try await Task.sleep(for: .milliseconds(45))
        model.showingOutline = false
        try await Task.sleep(for: .milliseconds(45))
        model.showingOutline = true
        try await settle()
        verify(original, after: "Rapid pane reversals")

        window.setFrame(NSRect(x: original.frame.minX, y: original.frame.minY, width: 980, height: original.frame.height), display: true)
        try await settle()
        let narrow = capture()
        model.showingAcademicAudit = true
        try await settle()
        precondition(window.frame.width > narrow.frame.width, "Narrow window must make space for the inspector")
        model.showingAcademicAudit = false
        try await settle()
        verify(narrow, after: "Narrow window round trip")
        window.setFrame(original.frame, display: true)
        try await settle()

        preview.fitWidth()
        try await settle()
        let fitted = capture()
        model.showingAcademicAudit = true
        try await settle()
        model.showingAcademicAudit = false
        try await settle()
        verify(fitted, after: "Fit-width round trip")
        // Keep the surrounding reload test at its original reading position and scale.
        preview.changeZoom(increase: true)
        preview.scaleFactor = original.scale
        preview.layoutSubtreeIfNeeded()
        clip.scroll(to: original.scroll)
        preview.documentView?.enclosingScrollView?.reflectScrolledClipView(clip)
        try await settle()
        print("PASS workspace pane round trips preserve PDF geometry, zoom and reading position")
    }

    @MainActor private static func makePreview(_ pages: [[String]], lineNumbers: Bool = false) -> PaperView {
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data)!
        var media = CGRect(x: 0, y: 0, width: 520, height: 420)
        let context = CGContext(consumer: consumer, mediaBox: &media, nil)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for lines in pages {
            context.beginPDFPage(nil)
            for (index, line) in lines.enumerated() {
                let y = 370 - index * 26
                (line as NSString).draw(at: CGPoint(x: 30, y: y),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 14)])
                if lineNumbers {
                    (String(405 + index) as NSString).draw(at: CGPoint(x: 6, y: y + 2),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 6)])
                }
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
