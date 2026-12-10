import AppKit
import SwiftUI

@MainActor
final class AIWriting: NSObject, ObservableObject, NSPopoverDelegate {
    enum Phase {
        case composing, waiting, result(AIWritingReply), failed(String)
    }

    struct Job: Identifiable {
        let id = UUID()
        var file: URL?
        let action: AIWritingAction
        var target: AIWritingAnchor
        var context: AIWritingAnchor
        var presentationAnchor: AIWritingAnchor
        var formulas: [AIWritingAnchor]
        let inMath: Bool
        let protectedTeX: ProtectedTeX?
        var formulaIndex = 0
        var instruction = ""
        var clarification: String?
        var phase = Phase.composing
        var fileRemoved = false

        var isStale: Bool {
            fileRemoved || target.changed || context.changed || formulas[safe: formulaIndex]?.changed == true
        }

        var status: String {
            switch phase {
            case .composing: action.title
            case .waiting: "\(action.title)进行中"
            case .result(let reply): reply.question == nil ? "\(action.title)建议" : "\(action.title)需要补充"
            case .failed: "\(action.title)失败"
            }
        }

        var symbol: String {
            if isStale { return "exclamationmark.circle" }
            switch phase {
            case .composing: return "sparkle"
            case .waiting: return "ellipsis.circle"
            case .result(let reply): return reply.question == nil ? "sparkle" : "questionmark.circle"
            case .failed: return "exclamationmark.circle"
            }
        }

        func matches(_ source: NSString) -> Bool {
            !isStale && target.matches(source) && context.matches(source) &&
                formulas[safe: formulaIndex]?.matches(source) != false
        }
    }

    @Published private(set) var jobs: [Job] = []
    private weak var workspace: Workspace?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var popover: NSPopover?
    private var visibleJob: UUID?

    typealias Responder = (String, String, Int) async throws -> String
    private let respond: Responder

    init(workspace: Workspace, respond: @escaping Responder = { prompt, modelID, port in
        try await MagpieClient.shared.respond(to: prompt, modelID: modelID, port: port)
    }) {
        self.workspace = workspace
        self.respond = respond
    }

    var activeMarkers: [Job] {
        guard let workspace, workspace.gitDiffPresentation == nil else { return [] }
        return jobs.filter {
            guard !$0.fileRemoved, $0.file == workspace.active else { return false }
            if case .composing = $0.phase { return false }
            return true
        }
    }

    var pendingJobs: [Job] { jobs.filter { if case .composing = $0.phase { return false }; return true } }

    func tracks(_ file: URL?) -> Bool { jobs.contains { $0.file == file && !$0.fileRemoved } }

    func dismissPreview() { closePopover(removeDraft: true) }

    func start(_ action: AIWritingAction, in editor: ManuscriptTextView) {
        guard let workspace, workspace.gitDiffPresentation == nil, editor.isEditable,
              !editor.hasMarkedText(), editor.selectedRanges.count == 1 else { return }
        editor.synchronizeBuffer()
        let source = editor.string as NSString
        let selection = editor.selectedRange()
        guard NSMaxRange(selection) <= source.length else { return }
        let map = editor.math?.currentMap(for: editor) ?? TeXMathMap(editor.string)
        let inlineRegion = map.region(at: selection.location, includingOpener: true)
        let candidates = map.regions.compactMap { region in region.closing.map { NSUnionRange(region.opening, $0) } }
        let formulaRange = candidates.first {
            $0.location <= selection.location && NSMaxRange(selection) <= NSMaxRange($0) && selection.location < NSMaxRange($0)
        }
        let hasSelection = selection.length > 0
        var target = selection
        var context = selection
        var formulas: [AIWritingAnchor] = []
        var inMath = false
        var preserved: ProtectedTeX?
        switch action {
        case .derive:
            guard let basis = hasSelection ? selection : formulaRange else {
                workspace.statusMessage = "请选择要推导的公式，或把光标放入完整公式。"
                return
            }
            context = basis
            guard !map.overlapsIgnoredSource(basis) else {
                workspace.statusMessage = "请选择不含注释或逐字内容的公式。"
                return
            }
            let end = NSMaxRange(formulaRange ?? basis)
            var lineEnd = end
            source.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: max(0, end - 1), length: 0))
            target = NSRange(location: max(end, lineEnd), length: 0)
            if let formulaRange, basis != formulaRange { formulas = [AIWritingAnchor(formulaRange, in: source)] }
        case .continueWriting:
            let point = NSMaxRange(selection)
            target = NSRange(location: point, length: 0)
            guard !map.isIgnored(at: point) else {
                workspace.statusMessage = "请在正文或公式中发起 AI 接写。"
                return
            }
            let line = source.lineRange(for: target)
            let start = max(line.location, point - 1_600)
            let safeStart = start < point ? source.rangeOfComposedCharacterSequence(at: start).location : start
            context = hasSelection ? selection : NSRange(location: safeStart, length: point - safeStart)
            inMath = inlineRegion.map { $0.body.location <= point && point <= NSMaxRange($0.body) } ?? false
            let preceding = candidates.reversed().filter { range in
                NSMaxRange(range) <= point && point - NSMaxRange(range) <= 1_600 && range.length <= 6_000
            }
            if inMath, let region = inlineRegion {
                let before = NSRange(location: region.body.location, length: point - region.body.location)
                if before.length > 0 { context = before }
            } else {
                formulas = Array(preceding.prefix(3)).map { AIWritingAnchor($0, in: source) }
            }
        default:
            guard hasSelection else { workspace.statusMessage = "请先选中要修改的文字。"; return }
            if formulaRange != nil {
                workspace.statusMessage = "所选内容是公式，可使用「AI 推导」。"
                return
            }
            do { preserved = try ProtectedTeX(selection: selection, in: editor.string, map: map) }
            catch { workspace.statusMessage = error.localizedDescription; return }
        }
        guard context.length <= 24_000 else { workspace.statusMessage = "选区过长，请缩小到 24,000 个 UTF-16 单位以内。"; return }
        editor.assistance?.dismiss()
        editor.math?.hidePreview()
        let job = Job(file: workspace.active, action: action, target: AIWritingAnchor(target, in: source),
                      context: AIWritingAnchor(context, in: source), presentationAnchor: AIWritingAnchor(selection, in: source),
                      formulas: formulas, inMath: inMath, protectedTeX: preserved)
        jobs.append(job)
        if let instruction = action.quickInstruction {
            send(job.id, instruction: instruction, formulaIndex: 0)
        } else {
            show(job.id, reveal: false)
        }
    }

    func preferredAction(in editor: ManuscriptTextView) -> AIWritingAction {
        let selection = editor.selectedRange()
        if let map = editor.math?.syncContext(for: editor.string), map.regions.contains(where: { region in
            guard let closing = region.closing else { return false }
            let range = NSUnionRange(region.opening, closing)
            return range.location <= selection.location && selection.location < NSMaxRange(range) && NSMaxRange(selection) <= NSMaxRange(range)
        }) { return .derive }
        return selection.length > 0 ? .rewrite : .continueWriting
    }

    func send(_ id: UUID, instruction: String, formulaIndex: Int) {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, let index = jobs.firstIndex(where: { $0.id == id }), tasks[id] == nil else { return }
        jobs[index].instruction = instruction
        jobs[index].formulaIndex = formulaIndex
        let job = jobs[index]
        guard let source = workspace?.bufferText(for: job.file), job.matches(source as NSString) else {
            jobs[index].phase = .failed("原位置或依据已变化。请回到源稿重新发起。")
            refreshMarkers()
            return
        }
        var promptInstruction = instruction
        if let clarification = job.clarification { promptInstruction += "\n模型追问：\(clarification)" }
        let mainSource = workspace?.mainFile.flatMap { workspace?.bufferText(for: $0) } ?? source
        let mainCode = TeXStructure.code(in: mainSource)
        let supportsAligned = job.action == .derive && mainCode.range(
            of: #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\]\s*)?\{[^}]*\b(?:amsmath|mathtools)\b[^}]*\}"#,
            options: .regularExpression) != nil
        let supportsBlackboard = mainCode.range(
            of: #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\]\s*)?\{[^}]*\b(?:amsfonts|amssymb|unicode-math|mathdesign|newtxmath|newpxmath)\b[^}]*\}|\\(?:newcommand|renewcommand|providecommand|DeclareRobustCommand)\*?\s*\{?\\mathbb\b|\\(?:def|let)\s*\\mathbb\b"#,
            options: .regularExpression) != nil
        let request = AIWritingRequest(action: job.action, instruction: promptInstruction, input: job.context.original,
                                       formula: job.formulas[safe: formulaIndex]?.original, inMath: job.inMath,
                                       preserved: job.protectedTeX, supportsAligned: supportsAligned, supportsBlackboard: supportsBlackboard)
        let defaults = UserDefaults.standard
        let port = defaults.string(forKey: MagpieClient.portPreferenceKey).map { Int($0) ?? 0 } ?? MagpieClient.defaultPort
        let configuredModel = defaults.string(forKey: MagpieClient.modelPreferenceKey) ?? ""
        jobs[index].phase = .waiting
        if visibleJob == id { closePopover() }
        refreshMarkers()
        workspace?.window?.makeFirstResponder(workspace?.editor)
        tasks[id] = Task { [weak self, respond] in
            do {
                let client = MagpieClient.shared
                let modelID: String
                if configuredModel.isEmpty {
                    guard let model = try await client.models(port: port).first else { throw AIWritingError.noModel }
                    modelID = model.id
                } else {
                    modelID = configuredModel
                }
                try Task.checkCancellation()
                let reply = try await respond(request.prompt(), modelID, port)
                let result = try AIWritingReply.parse(reply, request: request)
                guard !Task.isCancelled else { return }
                self?.finish(id, phase: .result(result))
            } catch {
                guard !Task.isCancelled else { return }
                self?.finish(id, phase: .failed(error.localizedDescription))
            }
        }
    }

    private func finish(_ id: UUID, phase: Phase) {
        tasks[id] = nil
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].phase = phase
        refreshMarkers()
    }

    func clarify(_ job: Job, question: String, answer: String, formulaIndex: Int) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        jobs[index].clarification = question
        send(job.id, instruction: job.instruction + "\n补充条件：" + answer, formulaIndex: formulaIndex)
    }

    func update(file: URL?, replacing range: NSRange, length: Int) {
        guard tracks(file) else { return }
        var updated = jobs
        for index in updated.indices where updated[index].file == file && !updated[index].fileRemoved {
            updated[index].target.update(replacing: range, length: length)
            updated[index].context.update(replacing: range, length: length)
            updated[index].presentationAnchor.update(replacing: range, length: length)
            for formula in updated[index].formulas.indices {
                updated[index].formulas[formula].update(replacing: range, length: length)
            }
        }
        jobs = updated
        refreshMarkers()
    }

    func move(from file: URL?, to destination: URL) {
        for index in jobs.indices where jobs[index].file == file && !jobs[index].fileRemoved { jobs[index].file = destination }
        refreshMarkers()
    }

    func removeFile(_ file: URL) {
        for index in jobs.indices where jobs[index].file == file { jobs[index].fileRemoved = true }
        refreshMarkers()
    }

    func discard(_ id: UUID) {
        tasks.removeValue(forKey: id)?.cancel()
        jobs.removeAll { $0.id == id }
        if visibleJob == id { closePopover() }
        refreshMarkers()
    }

    func cleanup() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        closePopover()
        jobs.removeAll()
    }

    func apply(_ job: Job, latex: String, below: Bool = false) {
        guard let workspace, let editor = workspace.editor, let current = jobs.first(where: { $0.id == job.id }),
              current.file == workspace.active, workspace.gitDiffPresentation == nil else { return }
        editor.synchronizeBuffer()
        guard current.matches(editor.string as NSString) else {
            workspace.statusMessage = "原位置或依据已变化。请重新发起 AI 请求。"
            return
        }
        let range = below ? NSRange(location: NSMaxRange(current.target.range), length: 0) : current.target.range
        let endsInDisplay = current.action == .derive && TeXMathMap(latex).regions.last.map {
            $0.isDisplay && $0.closing.map(NSMaxRange) == latex.utf16.count
        } == true
        let replacement = insertion(latex, job: current, below: below, endsInDisplay: endsInDisplay)
        closePopover()
        editor.folding.reveal(at: range.location, in: editor)
        workspace.window?.makeFirstResponder(editor)
        guard editor.replace(range, with: replacement, caretOffset: replacement.utf16.count) else {
            workspace.statusMessage = "当前无法写入 AI 建议。请结束正在进行的输入后重试。"
            return
        }
        if endsInDisplay, replacement.last?.isNewline == false {
            let source = editor.string as NSString
            let offset = NSMaxRange(editor.selectedRange())
            if offset < source.length, [10, 13].contains(source.character(at: offset)) {
                // Leave the caret on the next line so TextKit can fold the completed display.
                let newline = source.rangeOfComposedCharacterSequence(at: offset)
                editor.revealSelection(NSRange(location: NSMaxRange(newline), length: 0))
            }
        }
        workspace.undoManager.setActionName(current.action.title)
        discard(job.id)
    }

    private func insertion(_ latex: String, job: Job, below: Bool, endsInDisplay: Bool) -> String {
        let source = workspace?.bufferText(for: job.file) ?? ""
        let newline = source.utf16.contains(13) && source.contains("\r\n") ? "\r\n" : "\n"
        let value = latex.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: newline)
        if below || job.action == .derive {
            let text = source as NSString
            let offset = NSMaxRange(job.target.range)
            let previousIsNewline = offset > 0 && [10, 13].contains(text.character(at: offset - 1))
            let nextIsNewline = offset < text.length && [10, 13].contains(text.character(at: offset))
            let needsNewline = !nextIsNewline && (offset < text.length || endsInDisplay)
            return (previousIsNewline ? "" : newline) + value + (needsNewline ? newline : "")
        }
        return value
    }

    func show(_ id: UUID, reveal: Bool = true) {
        guard let workspace, let job = jobs.first(where: { $0.id == id }) else { return }
        if reveal, !job.fileRemoved, let file = job.file, file != workspace.active {
            guard workspace.openBuffer(file) else { return }
        }
        if workspace.gitDiffPresentation != nil { workspace.gitDiffPresentation = nil }
        guard let editor = workspace.editor, let window = editor.window, let hostView = window.contentView else { return }
        editor.synchronizeBuffer()
        editor.assistance?.dismiss()
        editor.math?.hidePreview()
        if visibleJob == id, popover?.isShown == true { return }
        closePopover(removeDraft: true)
        var anchor: NSRect?
        if !job.fileRemoved, job.file == workspace.active {
            let range = job.presentationAnchor.range.clamped(to: editor.textStorage?.length ?? 0)
            anchor = editor.aiAnchorRect(for: range)
            if reveal, anchor == nil {
                editor.folding.reveal(at: range.location, in: editor)
                editor.scrollRangeToVisible(NSRange(location: range.location, length: 0))
                anchor = editor.aiAnchorRect(for: range)
            }
        }
        let viewport = editor.visibleRect
        let rect = anchor ?? NSRect(x: viewport.minX + 16, y: viewport.minY + 12, width: 2, height: 14)
        let hosting = NSHostingController(rootView: AIWritingPopover(controller: self, job: job))
        hosting.view.appearance = editor.effectiveAppearance
        let size = hosting.sizeThatFits(in: NSSize(width: AIWritingPopover.width, height: CGFloat.greatestFiniteMagnitude))
        let screenAnchor = window.convertToScreen(editor.convert(rect, to: nil))
        let editorFrame = window.convertToScreen(editor.convert(viewport, to: nil))
        let screen = (window.screen?.visibleFrame ?? editorFrame)
        let edge = AIWritingPopoverPlacement.edge(anchor: screenAnchor, viewport: editorFrame.intersection(screen), screen: screen, size: size)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !editor.reduceMotion
        popover.delegate = self
        popover.contentViewController = hosting
        popover.contentSize = size
        visibleJob = id
        self.popover = popover
        let positioningRect = hostView.convert(editor.convert(rect, to: nil), from: nil)
        popover.show(relativeTo: positioningRect, of: hostView, preferredEdge: edge.inView(flipped: hostView.isFlipped))
    }

    func popoverDidClose(_ notification: Notification) { closePopover(removeDraft: true) }

    private func closePopover(removeDraft: Bool = false) {
        let id = visibleJob
        visibleJob = nil
        let closing = popover
        popover = nil
        closing?.delegate = nil
        closing?.close()
        if removeDraft, let id, let job = jobs.first(where: { $0.id == id }), case .composing = job.phase {
            jobs.removeAll { $0.id == id }
        }
    }

    func refreshMarkers() { workspace?.editor?.lineNumbers?.refresh() }
}

extension ManuscriptTextView {
    func aiAnchorRect(for range: NSRange) -> NSRect? {
        guard let window else { return nil }
        let origin = textContainerOrigin
        let viewport = visibleRect
        if let formula = folding.projectedFormula(at: range.location), let layout = layoutManager {
            let glyph = layout.glyphIndexForCharacter(at: formula.anchor)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let rect = NSRect(x: origin.x, y: origin.y + line.maxY - formula.height, width: 2, height: formula.height)
                .intersection(viewport)
            return rect.isEmpty ? nil : rect
        }
        if range.length > 0, let layout = layoutManager, let container = textContainer {
            let area = viewport.offsetBy(dx: -origin.x, dy: -origin.y)
            let visibleGlyphs = layout.glyphRange(forBoundingRect: area, in: container)
            let visibleCharacters = layout.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
            let selected = NSIntersectionRange(range, visibleCharacters)
            if selected.length > 0 {
                let glyphs = layout.glyphRange(forCharacterRange: selected, actualCharacterRange: nil)
                var anchor = NSRect.null
                layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container) { rect, _ in
                    let line = rect.intersection(area)
                    if !line.isEmpty { anchor = anchor.union(line) }
                }
                if !anchor.isEmpty { return anchor.offsetBy(dx: origin.x, dy: origin.y) }
            }
        }
        let caret = firstRect(forCharacterRange: NSRange(location: range.location, length: 0), actualRange: nil)
        var rect = convert(window.convertFromScreen(caret), from: nil)
        rect.size.width = max(2, rect.width)
        let visible = rect.intersection(viewport)
        return visible.isEmpty ? nil : visible
    }
}

private extension NSRange {
    func clamped(to count: Int) -> Self {
        let start = min(location, count)
        return Self(location: start, length: min(length, count - start))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
