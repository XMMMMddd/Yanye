import AppKit

@main struct AIWritingTests {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        do { try await run() }
        catch { print(error); exit(1) }
    }

    @MainActor private static func run() async throws {
        let defaults = UserDefaults.standard
        defaults.set("test/model", forKey: MagpieClient.modelPreferenceKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("YanYe-AIWriting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let main = directory.appendingPathComponent("main.tex")
        let chapter = directory.appendingPathComponent("chapter.tex")
        let longEquation = #"\(f(x)=\frac{1}{\sqrt{2\pi\sigma^{2}}}\exp\!\left(\frac{(\mu-x)^{2}}{\sigma^{2}}\right)=\frac{1}{\sqrt{2\pi\sigma^{2}}}\sum_{n=0}^{\infty}\frac{1}{n!}\left(\frac{(\mu-x)^{2}}{\sigma^{2}}\right)^{n}=\frac{1}{\sqrt{2\pi\sigma^{2}}}\sum_{n=0}^{\infty}\frac{(\mu-x)^{2n}}{n!\,\sigma^{2n}}\)，其中 \(\sigma\ne0\)，且该级数对一切 \(x\in\mathbb R\) 收敛。"#
        let source = #"""
        \documentclass{article}
        \usepackage{amsmath}
        \begin{document}
        \section{模型估计}
        我们使用了一个参数 $\lambda>0$，见\cite{poisson}。

        \[
        \frac{n}{\lambda}-\sum_i x_i=0
        \]
        解上式得

        后续讨论。
        \end{document}
        """#
        try source.write(to: main, atomically: true, encoding: .utf8)
        try "另一章。\n".write(to: chapter, atomically: true, encoding: .utf8)
        let controller = try ManuscriptWindow(file: main, example: false)
        let model = controller.model
        var prompts: [String] = []
        model.aiWriting = AIWriting(workspace: model) { prompt, modelID, _ in
            try require(modelID == "test/model", "the configured model must be selected")
            prompts.append(prompt)
            try await Task.sleep(for: .milliseconds(330))
            guard let json = prompt.split(separator: "\n").last,
                  let payload = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String] else { throw Failure("request payload") }
            let result: [String: String]
            if let text = payload["source"], text.contains("YANYETEX") {
                result = ["latex": text.replacingOccurrences(of: "使用了一个参数", with: "采用参数")]
            } else if payload["instruction"]?.contains("展开成级数") == true {
                result = ["latex": longEquation]
            } else if payload["instruction"]?.contains("四阶") == true {
                result = ["latex": #"\[\log(1+x)=x-\frac{x^2}{2}+\frac{x^3}{3}-\frac{x^4}{4}+O(x^5),\qquad x\to0.\]"#,
                          "fullLatex": #"对导数逐项积分，得 \[\log(1+x)=x-\frac{x^2}{2}+\frac{x^3}{3}-\frac{x^4}{4}+O(x^5).\]"#]
            } else {
                result = ["latex": #"，若 \(\sum_i x_i>0\)，则 \(\lambda=n/\sum_i x_i\)。"#]
            }
            return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        }
        model.showingOutline = false
        model.showingPreview = false
        controller.showWindow(nil)
        let window = controller.window!
        window.setContentSize(NSSize(width: 850, height: 600))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await wait("editor") { model.editor?.window != nil }
        let editor = model.editor!
        window.makeFirstResponder(editor)
        let ai = model.aiWriting
        editor.aiWriting = ai
        try verifyPopoverPlacement()
        try verifySavedDerivationShortcut()
        let full = { NSRange(location: 0, length: editor.string.utf16.count) }
        func range(_ text: String) -> NSRange { (editor.string as NSString).range(of: text) }
        func response() -> (AIWriting.Job, AIWritingReply)? {
            guard let job = ai.jobs.last, case .result(let reply) = job.phase else { return nil }
            return (job, reply)
        }

        let paragraph = range(#"我们使用了一个参数 $\lambda>0$，见\cite{poisson}。"#)
        editor.setSelectedRange(paragraph)
        let paragraphStart = window.convertFromScreen(editor.firstRect(forCharacterRange: NSRange(location: paragraph.location + 2, length: 0), actualRange: nil))
        let menuEvent = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: paragraphStart.midX, y: paragraphStart.midY),
                                          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let menu = editor.menu(for: menuEvent)
        let polish = menu?.item(withTitle: "AI 写作")?.submenu?.item(withTitle: "学术润色")
        try require(polish != nil, "right-click polish entry: \(menu?.items.map(\.title) ?? []), selection \(editor.selectedRange())")
        try require(NSApp.sendAction(polish!.action!, to: polish!.target, from: polish), "invoke polish menu entry")
        try require(ai.jobs.last?.target.range == paragraph, "right-click preserves selection")
        editor.setSelectedRange(range("后续讨论。"))
        let movedSelection = editor.selectedRange()
        try await wait("polish reply") { response() != nil }
        try require(editor.selectedRange() == movedSelection, "reply must not move the caret")
        let (polishJob, polishReply) = response()!
        try require(!prompts[0].contains("poisson"), "protected citation should not be exposed to prose rewrite")
        try require(polishReply.latex?.contains(#"$\lambda>0$，见\cite{poisson}"#) == true, "formula and citation preserved exactly")
        ai.apply(polishJob, latex: polishReply.latex!)
        try require(editor.string.contains("我们采用参数"), "polish writes back at original selection")
        model.undoManager.undo()
        try require(editor.string == source, "one undo restores changed paragraph")
        print("PASS right-click polish, protected TeX, anchored replacement and undo")

        let continuation = NSMaxRange(range("解上式得"))
        editor.setSelectedRange(NSRange(location: continuation, length: 0))
        ai.start(.continueWriting, in: editor)
        let continuationID = ai.jobs.last!.id
        ai.send(continuationID, instruction: "解上式，求 λ", formulaIndex: 0)
        let prefix = "新增的中文段落 🧮。\n"
        try require(editor.replace(NSRange(location: 0, length: 0), with: prefix), "edit before anchor")
        try require(model.openBuffer(chapter), "switch to another file during request")
        editor.synchronizeBuffer()
        try await wait("continuation reply") { response() != nil }
        try require(model.active == chapter && editor.string == "另一章。\n", "reply preserves current file")
        try require(prompts[1].contains("sum_i"), "preceding formula sent with continuation")
        ai.show(continuationID)
        let (continueJob, continueReply) = response()!
        try require(continueJob.target.range.location == continuation + prefix.utf16.count, "UTF-16 anchor should follow edits above")
        ai.apply(continueJob, latex: continueReply.latex!)
        try require(editor.string.contains("解上式得，若"), "answer returns to original continuation point")
        model.undoManager.undo()
        try require(editor.string == prefix + source, "continuation undo preserves other edits")
        print("PASS equation context, moving anchor, file switch, insertion and undo")

        let tex = #"设函数为 \(\log(1+x)\)。"# + "\n\n下文。"
        try require(editor.replace(full(), with: tex), "load Taylor fixture")
        editor.setSelectedRange(range(#"\log(1+x)"#))
        try require(ai.preferredAction(in: editor) == .derive, "math selection uses derivation")
        ai.start(.derive, in: editor)
        try require(ai.jobs.last?.presentationAnchor.range == range(#"\log(1+x)"#), "derive preview is anchored to the selected expression")
        try require(ai.jobs.last?.target.range.location == NSMaxRange(range(#"设函数为 \(\log(1+x)\)。"#)), "insertion remains after the source line")
        let deriveID = ai.jobs.last!.id
        ai.send(deriveID, instruction: "在零点展开到四阶", formulaIndex: 0)
        try await wait("Taylor reply") { response() != nil }
        let (deriveJob, deriveReply) = response()!
        try require(deriveReply.latex?.contains("O(x^5)") == true && deriveReply.fullLatex != nil, "Taylor result includes remainder and full derivation")
        try require(editor.replace(NSRange(location: editor.string.utf16.count, length: 0), with: " 继续。"), "type immediately before adopting suggestion")
        try await Task.sleep(for: .milliseconds(75)) // The button press arrives as its own event.
        ai.apply(deriveJob, latex: deriveReply.latex!)
        try require(editor.string.hasPrefix(#"设函数为 \(\log(1+x)\)。"# + "\n\\["), "display result placed after source line")
        model.undoManager.undo()
        try require(editor.string == tex + " 继续。", "one undo restores Taylor source and preserves typing: \(editor.string.debugDescription)")
        let bareMath = AIWritingRequest(action: .derive, instruction: "求导", input: "x^2", formula: nil, inMath: false, preserved: nil)
        let decoded = try AIWritingReply.parse(#"{"latex":"\\frac{d}{dx}x^{2}=2x"}"#, request: bareMath)
        try require(decoded.latex?.hasPrefix("\\[\n") == true, "bare mathematical reply must be delimited before insertion")
        try verifyMathLayout(longEquation)

        editor.setSelectedRange(range(#"\log(1+x)"#))
        ai.start(.derive, in: editor)
        let staleID = ai.jobs.last!.id
        ai.send(staleID, instruction: "在零点展开到四阶", formulaIndex: 0)
        try require(editor.replace(range("1+x"), with: "1-x"), "mutate formula during request")
        try await wait("stale reply") { response() != nil }
        let (staleJob, staleReply) = response()!
        try require(staleJob.isStale, "edited formula must stale the result")
        let modified = editor.string
        ai.apply(staleJob, latex: staleReply.latex!)
        try require(editor.string == modified, "stale result must not write")
        ai.discard(staleID)
        print("PASS Taylor conclusion, full derivation, and stale result protection")

        try await verifyFoldedFormulaMarker(in: window, editor: editor, ai: ai)
        if let capture = ProcessInfo.processInfo.environment["YANYE_AI_SCREENSHOTS"] {
            try await capturePreviews(in: window, editor: editor, ai: ai, directory: capture)
        }
        model.cleanup()
        try await verifyBuildDiagnostic(in: directory)
        try await verifyDerivationKey(in: directory)
    }

    @MainActor private static func verifyBuildDiagnostic(in directory: URL) async throws {
        guard Typesetter.executable("latexmk") != nil, Typesetter.executable("xelatex") != nil else { return }
        let source = #"""
        \documentclass{article}
        \usepackage{amsmath}
        \begin{document}
        \[
        e^x=\sum_{n=0}^{\infty}\frac{x^n}{n!},\qquad x\in\mathbb{R}.
        \]
        \end{document}
        """#
        let request = AIWritingRequest(action: .derive, instruction: "展开", input: "e^x", formula: nil, inMath: false, preserved: nil)
        let fragment = #"\[e^x=\sum_{n=0}^{\infty}\frac{x^n}{n!},\qquad x\in\mathbb{R}.\]"#
        let data = try JSONEncoder().encode(["latex": fragment, "fullLatex": fragment])
        let reply = try AIWritingReply.parse(String(decoding: data, as: UTF8.self), request: request)
        try require(reply.latex?.contains(#"\mathbf{R}"#) == true && reply.fullLatex?.contains(#"\mathbf{R}"#) == true,
                    "AI result uses native notation when the preamble lacks amsfonts")
        var withPackage = request
        withPackage.supportsBlackboard = true
        let blackboardReply = try AIWritingReply.parse(String(decoding: data, as: UTF8.self), request: withPackage)
        try require(blackboardReply.latex?.contains(#"\mathbb{R}"#) == true, "preserve notation supported by the preamble")
        let fixed = source.replacingOccurrences(of: #"\mathbb"#, with: #"\mathbf"#)
        let fixedBuild = await Task.detached { Typesetter.compile(source: fixed, file: nil, recipe: .latexmk(.xeLaTeX)) }.value
        try require(fixedBuild.product != nil, "compatible LaTeX should compile")

        let file = directory.appendingPathComponent("build-error.tex")
        try source.write(to: file, atomically: true, encoding: .utf8)
        let controller = try ManuscriptWindow(file: file, example: false)
        let model = controller.model
        controller.showWindow(nil)
        guard let window = controller.window else { throw Failure("missing build error window") }
        window.makeKeyAndOrderFront(nil)
        try await wait("build diagnostic editor") { model.editor?.window != nil }
        guard let editor = model.editor else { throw Failure("missing build diagnostic editor") }
        window.makeFirstResponder(editor)
        model.compile()
        for _ in 0..<200 where model.buildState == .running { try await Task.sleep(for: .milliseconds(50)) }
        try require(model.buildState == .failed && model.buildDiagnostic?.line == 5 &&
                    model.buildDiagnostic?.message.contains("Undefined control sequence") == true, "compiler diagnostic with file, message, and line")
        try require(!model.showingLog, "a located error is displayed in the editor")
        func marker() -> NSButton? {
            editor.lineNumbers?.displayIfNeeded()
            return editor.lineNumbers?.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "TeXBuildError" }
        }
        try await wait("red compiler marker") { marker()?.isHidden == false }
        guard let button = marker(), let action = button.action else { throw Failure("missing clickable diagnostic") }
        try require(NSApp.sendAction(action, to: button.target, from: button), "click error marker to locate line")
        try require(model.cursor.line == 5, "jump to the actual failing line")
        if let capture = ProcessInfo.processInfo.environment["YANYE_AI_SCREENSHOTS"] {
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                window.appearance = NSAppearance(named: appearance)
                try await Task.sleep(for: .milliseconds(350))
                try captureWindows(in: window, to: capture, label: "\(name)-build-diagnostic")
            }
        }
        editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: fixed)
        try await wait("edited source clears stale line marker") { marker() == nil }
        model.compile()
        for _ in 0..<200 where model.buildState == .running { try await Task.sleep(for: .milliseconds(50)) }
        try require(model.buildState == .success && model.buildDiagnostic == nil, "successful rebuild clears diagnostics")
        let untitled = await Task.detached { Typesetter.compile(source: source, file: nil, recipe: .latexmk(.xeLaTeX)) }.value
        try require(untitled.diagnostic?.file == nil && untitled.diagnostic?.line == 5, "temporary manuscript maps to unsaved source")
        model.cleanup()
        print("PASS original XeLaTeX error, compatible AI notation, clickable error line, and clean rebuild")
    }

    @MainActor private static func verifyFoldedFormulaMarker(in window: NSWindow, editor: ManuscriptTextView, ai: AIWriting) async throws {
        let equation = #"f(x)=e^{x}x^{2}\log_{2}x"#
        let source = "前文。\n\n$$\n\(equation)\n$$\n\n后续正文。\n"
        let capture = ProcessInfo.processInfo.environment["YANYE_AI_SCREENSHOTS"]
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            window.appearance = NSAppearance(named: appearance)
            editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: source)
            let range = (source as NSString).range(of: equation)
            editor.setSelectedRange(range)
            try await wait("unfolded formula") { editor.folding.formulas.first?.showsSource == true }
            ai.start(.derive, in: editor)
            guard let job = ai.jobs.last, let ruler = editor.lineNumbers else { throw Failure("missing formula request or ruler") }
            ai.send(job.id, instruction: "求导", formulaIndex: 0)
            func marker() -> NSButton? {
                ruler.displayIfNeeded()
                return ruler.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == job.id.uuidString }
            }
            func markerIsOn(_ number: Int) -> Bool {
                guard let baseline = ruler.visibleLabels(in: editor).first(where: { $0.number == number })?.baseline,
                      let button = marker() else { return false }
                let y = ruler.convert(NSPoint(x: 0, y: baseline), from: editor).y
                return abs(button.frame.midY - y) < 9
            }
            try await wait("AI marker on expanded formula body") { markerIsOn(4) }
            editor.setSelectedRange(NSRange(location: (source as NSString).range(of: "后续正文").location, length: 0))
            try await wait("formula collapsed and marker moved to its visible row") {
                editor.folding.formulas.first?.showsSource == false && markerIsOn(3)
            }
            try await wait("model result still marked on folded formula") {
                guard let current = ai.jobs.first(where: { $0.id == job.id }), case .result = current.phase else { return false }
                return markerIsOn(3)
            }
            if let capture {
                try await Task.sleep(for: .milliseconds(350))
                try captureWindows(in: window, to: capture, label: "\(name)-folded-ai-marker")
            }
            guard let button = marker(), let action = button.action else { throw Failure("missing AI marker action") }
            try require(NSApp.sendAction(action, to: button.target, from: button), "folded marker opens suggestion")
            try require(editor.folding.formulas.first?.showsSource == false, "opening suggestion leaves the formula folded")
            ai.dismissPreview()
            editor.setSelectedRange(range)
            try await wait("formula expanded and marker returned to its original line") {
                editor.folding.formulas.first?.showsSource == true && markerIsOn(4)
            }
            ai.discard(job.id)
        }
        print("PASS AI marker follows collapsed formula and returns to the source row")
    }

    @MainActor private static func verifySavedDerivationShortcut() throws {
        let suite = "app.yanye.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = KeySequence(binding: "cmd+shift+d")!
        let custom = KeySequence(binding: "cmd+shift+d cmd+s")!
        let cases: [(ShortcutStore.Bindings, [KeySequence]?)] = [
            ([.save: [KeySequence(binding: "cmd+s")!]], [key]),
            ([.save: [custom]], nil),
            ([.aiDerive: []], []),
            ([.aiDerive: [custom]], [custom])
        ]
        for (saved, expected) in cases {
            defaults.set(try JSONEncoder().encode(saved), forKey: "WritingShortcuts.v2")
            let bindings = ShortcutStore(preferences: defaults, loadVSCode: false).bindings
            try require(bindings[.aiDerive] == expected && bindings[.save] == saved[.save], "preserve existing shortcut preferences")
        }
    }

    @MainActor private static func verifyDerivationKey(in directory: URL) async throws {
        let project = directory.appendingPathComponent("shortcut")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("main.tex")
        let text = #"\documentclass{article}\begin{document}式 \(x^2=4\)。\end{document}"#
        try text.write(to: file, atomically: true, encoding: .utf8)
        setenv("YANYE_SOCKET", "/tmp/yanye-shortcut-\(UUID().uuidString).sock", 1)
        let application = ApplicationController()
        application.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        guard let manuscript = application.openDocumentForBridge(file), let window = manuscript.bridgeNSWindow else {
            throw Failure("could not open the shortcut fixture")
        }
        window.makeKeyAndOrderFront(nil)
        try await wait("shortcut editor") { manuscript.model.editor?.window != nil }
        guard let editor = manuscript.model.editor else { throw Failure("missing shortcut editor") }
        window.makeFirstResponder(editor)
        let math = (text as NSString).range(of: "x^2=4")
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "D",
                                           charactersIgnoringModifiers: "D", isARepeat: false, keyCode: 2) else {
            throw Failure("could not create the derivation key event")
        }
        for selection in [math, NSRange(location: math.location + 1, length: 0)] {
            let appearance = NSAppearance(named: selection.length == 0 ? .darkAqua : .aqua)
            NSApp.appearance = appearance
            window.appearance = appearance
            try await Task.sleep(for: .milliseconds(100))
            editor.setSelectedRange(selection)
            NSApp.sendEvent(event)
            try await wait("derivation shortcut") { manuscript.model.aiWriting.jobs.last?.action == .derive }
            guard let job = manuscript.model.aiWriting.jobs.last else { throw Failure("missing derivation request") }
            try require(job.context.original.contains("x^2=4"), "shortcut submits the selected or enclosing formula")
            if let directory = ProcessInfo.processInfo.environment["YANYE_AI_SCREENSHOTS"] {
                let label = selection.length == 0 ? "dark" : "light"
                try await Task.sleep(for: .milliseconds(250))
                try captureWindows(in: window, to: directory, label: "\(label)-shortcut")
            }
            manuscript.model.aiWriting.discard(job.id)
        }
        _ = application.applicationShouldTerminate(NSApp)
        print("PASS Shift-Command-D opens derivation for a selection and a caret inside math")
    }

    private static func verifyMathLayout(_ equation: String) throws {
        let formatted = try AIWritingMathLayout.format(equation, supportsAligned: true)
        try require(formatted.hasPrefix("\\[\n  \\begin{aligned}\n"), "long inline chain becomes a display")
        try require(formatted.components(separatedBy: "&=").count == 4, "three equals signs share an alignment column")
        try require(formatted.contains(#"\sum_{n=0}"#) && formatted.contains(#"\left(\frac{(\mu-x)^{2}}{\sigma^{2}}\right)"#),
                    "sum indices and nested delimiters are untouched")
        try require(formatted.contains("\\]\n其中 " + #"\(\sigma\ne0\)"#), "conditions remain prose with inline symbols")
        try require(tryFormat(formatted) == formatted, "formatting a normalized fragment is idempotent")
        let fallback = try AIWritingMathLayout.format(equation, supportsAligned: false)
        try require(fallback.hasPrefix("\\[\n  \\begin{array}{rl}"), "core LaTeX fallback without amsmath")
        let original = #"\[f(x)=\frac{1}{\sqrt{2\pi\sigma^{2}}}\exp\!\left(\frac{(\mu-x)^{2}}{\sigma^{2}}\right)\]"#
        let adjacent = try AIWritingMathLayout.format(equation, supportsAligned: true, adjacentFormula: original)
        try require(!adjacent.contains("\\exp") && adjacent.components(separatedBy: "&=").count == 3,
                    "omit the repeated first equality when the adjacent source already displays it")
        let mixed = #"在 \(x=0\) 附近，\[g(x)=1+x\]。其中 \(x\to0\)。"#
        try require(tryFormat(mixed) == "在 \\(x=0\\) 附近，\n\\[\ng(x)=1+x.\n\\]\n其中 \\(x\\to0\\)。", "short prose formulas stay inline")
        print("PASS long mathematical replies use aligned display equations with conditions outside")
    }

    private static func tryFormat(_ input: String) -> String? {
        try? AIWritingMathLayout.format(input, supportsAligned: true)
    }

    private static func verifyPopoverPlacement() throws {
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let viewport = NSRect(x: 120, y: 80, width: 840, height: 620)
        let size = NSSize(width: 374, height: 160)
        for (rect, expected) in [
            (NSRect(x: 190, y: 420, width: 150, height: 24), AIWritingPopoverPlacement.right),
            (NSRect(x: 760, y: 420, width: 150, height: 24), .left),
            (NSRect(x: 160, y: 640, width: 150, height: 24), .below),
            (NSRect(x: 160, y: 110, width: 150, height: 24), .above),
            (NSRect(x: 160, y: 440, width: 660, height: 80), .below)
        ] {
            try require(AIWritingPopoverPlacement.edge(anchor: rect, viewport: viewport, screen: screen, size: size) == expected,
                        "popover should open toward the unobstructed \(expected) edge")
        }
        try require(AIWritingPopoverPlacement.above.inView(flipped: true) == .minY, "above in flipped coordinates")
        try require(AIWritingPopoverPlacement.below.inView(flipped: false) == .minY, "below in window coordinates")
        print("PASS popover adapts to available space on all four sides")
    }

    @MainActor private static func capturePreviews(in window: NSWindow, editor: ManuscriptTextView, ai: AIWriting, directory: String) async throws {
        let source = #"研究使用了一个参数 $\lambda>0$，见\cite{poisson}。"# + "\n\n" + #"设 \(\log(1+x)\)。"# + "\n\n解上式得\n"
        editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: source)
        let cases: [(mode: NSAppearance.Name, name: String)] = [(.aqua, "light"), (.darkAqua, "dark")]
        for (mode, name) in cases {
            NSApp.appearance = NSAppearance(named: mode)
            window.appearance = NSAppearance(named: mode)
            let polish = (source as NSString).range(of: #"研究使用了一个参数 $\lambda>0$，见\cite{poisson}。"#)
            editor.setSelectedRange(polish)
            ai.start(.polish, in: editor)
            let polishID = ai.jobs.last!.id
            try await wait("visual polish") { ai.pendingJobs.contains { if case .result = $0.phase { return true }; return false } }
            ai.show(polishID, reveal: false)
            try await Task.sleep(for: .milliseconds(400))
            try captureWindows(in: window, to: directory, label: "\(name)-polish")
            ai.discard(polishID)

            editor.setSelectedRange((source as NSString).range(of: #"\log(1+x)"#))
            ai.start(.derive, in: editor)
            let deriveID = ai.jobs.last!.id
            try await Task.sleep(for: .milliseconds(400))
            try captureWindows(in: window, to: directory, label: "\(name)-compose")
            ai.send(deriveID, instruction: "在零点展开到四阶", formulaIndex: 0)
            try await wait("visual derivation") { ai.pendingJobs.contains { if case .result = $0.phase { return true }; return false } }
            ai.show(deriveID, reveal: false)
            try await Task.sleep(for: .milliseconds(850))
            try captureWindows(in: window, to: directory, label: "\(name)-derive")
            ai.discard(deriveID)

            let example = "\\usepackage{amsmath}\n\\begin{document}\n\\[\n" + #"f(x)=\frac{1}{\sqrt{2\pi\sigma^{2}}}\exp\!\left(\frac{(\mu-x)^{2}}{\sigma^{2}}\right)"#
                + "\n\\]\n\n后续正文。\n\\end{document}\n"
            editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: example)
            editor.setSelectedRange((example as NSString).range(of: "f(x)="))
            ai.start(.derive, in: editor)
            let equationID = ai.jobs.last!.id
            ai.send(equationID, instruction: "展开成级数", formulaIndex: 0)
            try await wait("long equation") { ai.pendingJobs.contains { if case .result = $0.phase { return true }; return false } }
            ai.show(equationID, reveal: false)
            try await Task.sleep(for: .milliseconds(700))
            try captureWindows(in: window, to: directory, label: "\(name)-series-preview")
            let job = ai.jobs.last!
            if case .result(let reply) = job.phase, let latex = reply.latex { ai.apply(job, latex: latex) }
            try require(editor.string.contains("\\begin{aligned}") && editor.string.contains("\\]\n其中"), "the adopted result uses the previewed layout")
            try await wait("inserted aligned projection") { editor.folding.formulas.contains { !$0.showsSource && $0.range.location > 100 } }
            try await Task.sleep(for: .milliseconds(500))
            try captureWindows(in: window, to: directory, label: "\(name)-series-inserted")
            editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: source)

            let padding = String(repeating: "这一行用来检查靠近视口边缘时的浮层位置。\n", count: 72)
            let block = #"\["# + "\n    " + #"\frac{a}{b}=c."# + "\n" + #"\]"#
            let testSource = block + "\n" + padding + "\n" + block
            editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: testSource)
            for (location, label) in [(NSString.CompareOptions(), "top"), (.backwards, "bottom")] {
                let selection = (testSource as NSString).range(of: #"\frac{a}{b}=c."#, options: location)
                editor.setSelectedRange(selection)
                editor.scrollRangeToVisible(selection)
                try await Task.sleep(for: .milliseconds(260))
                ai.start(.derive, in: editor)
                let id = ai.jobs.last!.id
                try await Task.sleep(for: .milliseconds(400))
                try captureWindows(in: window, to: directory, label: "\(name)-block-\(label)")
                ai.discard(id)
            }
            editor.replace(NSRange(location: 0, length: editor.string.utf16.count), with: source)
        }
    }

    @MainActor private static func captureWindows(in window: NSWindow, to directory: String, label: String) throws {
        let target = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for (index, visible) in NSApp.windows.filter({ $0.isVisible && ($0 === window || $0 is NSPanel || $0.parent === window) }).enumerated() {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(visible.windowNumber), target.appendingPathComponent("\(label)-\(index).png").path]
            try process.run()
            process.waitUntilExit()
            try require(process.terminationStatus == 0, "window capture")
        }
    }

    @MainActor private static func wait(_ label: String, until condition: () -> Bool) async throws {
        for _ in 0..<120 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure("Timed out: \(label)")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
