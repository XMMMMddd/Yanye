import Foundation

enum GitFileStatus: String, Equatable, Hashable, Sendable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case copied = "C"
    case untracked = "?"
    case conflicted = "U"

    var shortCode: String { rawValue }

    var label: String {
        switch self {
        case .modified: "已修改"
        case .added: "已新增"
        case .deleted: "已删除"
        case .renamed: "已重命名"
        case .copied: "已复制"
        case .untracked: "未追踪"
        case .conflicted: "冲突"
        }
    }
}

struct GitChangedFile: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let path: String
    let originalPath: String?
    let url: URL
    let status: GitFileStatus
    let isStaged: Bool

    var fileName: String {
        (path as NSString).lastPathComponent
    }

    var directoryPath: String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent == "." ? "" : parent
    }
}

struct GitCommit: Identifiable, Equatable, Sendable {
    let id: String
    let shortHash: String
    let subject: String
    let author: String
    let relativeDate: String
}

struct GitBranch: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let isCurrent: Bool
    let upstream: String?
}

struct GitIdentity: Equatable, Sendable {
    let name: String
    let email: String

    var isComplete: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct GitSnapshot: Equatable, Sendable {
    let isGitInstalled: Bool
    let projectDirectory: URL
    let repositoryRoot: URL?
    let branch: String?
    let headOID: String?
    let hasCommits: Bool
    let ahead: Int
    let behind: Int
    let remoteName: String?
    let stagedFiles: [GitChangedFile]
    let unstagedFiles: [GitChangedFile]
    let recentCommits: [GitCommit]
    let identity: GitIdentity
    let statusByCanonicalPath: [String: GitFileStatus]
    let changedDirectories: Set<String>

    var isRepository: Bool { repositoryRoot != nil }
    var hasRemote: Bool { remoteName != nil }
    var totalChangeCount: Int {
        Set(stagedFiles.map(\.path) + unstagedFiles.map(\.path)).count
    }

    func status(for url: URL) -> GitFileStatus? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        return statusByCanonicalPath[canonical]
    }

    func directoryHasChanges(_ url: URL) -> Bool {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        return changedDirectories.contains(canonical)
    }

    static func buildStatusIndex(
        repoRoot: URL?,
        staged: [GitChangedFile],
        unstaged: [GitChangedFile]
    ) -> (byPath: [String: GitFileStatus], directories: Set<String>) {
        guard let repoRoot else { return ([:], []) }
        let rootPath = repoRoot.resolvingSymlinksInPath().standardizedFileURL.path
        var byPath: [String: GitFileStatus] = [:]
        var directories: Set<String> = []

        func record(_ file: GitChangedFile) {
            let canonical = file.url.resolvingSymlinksInPath().standardizedFileURL.path
            if byPath[canonical] == nil {
                byPath[canonical] = file.status
            }
            var current = (canonical as NSString).deletingLastPathComponent
            while current.count >= rootPath.count, current.hasPrefix(rootPath) {
                directories.insert(current)
                if current == rootPath { break }
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current { break }
                current = parent
            }
        }

        // Prioritize unstaged working-tree status if a file appears in both lists.
        for file in unstaged { record(file) }
        for file in staged { record(file) }
        return (byPath, directories)
    }
}

struct GitLineDiff: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case added
        case modified
    }

    struct LineMark: Equatable, Sendable {
        var kind: Kind?
        var deletedAbove = false
        var deletedBelow = false
    }

    static let empty = GitLineDiff(marksByLine: [:])

    let marksByLine: [Int: LineMark]

    var isEmpty: Bool { marksByLine.isEmpty }

    static func compute(baseline: String, current: String) -> GitLineDiff {
        if baseline == current { return .empty }
        let oldLines = normalizedLines(baseline)
        let newLines = normalizedLines(current)
        if oldLines == newLines { return .empty }

        var prefix = 0
        let minCount = min(oldLines.count, newLines.count)
        while prefix < minCount && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }

        var oldSuffix = oldLines.count
        var newSuffix = newLines.count
        while oldSuffix > prefix && newSuffix > prefix && oldLines[oldSuffix - 1] == newLines[newSuffix - 1] {
            oldSuffix -= 1
            newSuffix -= 1
        }

        let oldSlice = Array(oldLines[prefix..<oldSuffix])
        let newSlice = Array(newLines[prefix..<newSuffix])

        if oldSlice.isEmpty && newSlice.isEmpty {
            return .empty
        }

        var marks: [Int: LineMark] = [:]

        func markKind(_ line: Int, _ kind: Kind) {
            guard line >= 1 else { return }
            var mark = marks[line] ?? LineMark()
            mark.kind = kind
            marks[line] = mark
        }

        func markDeleted(atNewOffset offset: Int) {
            if offset < newLines.count {
                let line = offset + 1
                var mark = marks[line] ?? LineMark()
                mark.deletedAbove = true
                marks[line] = mark
            } else if !newLines.isEmpty {
                let line = newLines.count
                var mark = marks[line] ?? LineMark()
                mark.deletedBelow = true
                marks[line] = mark
            }
        }

        // Guard against quadratic Myers diff on huge bulk replacements.
        if oldSlice.count + newSlice.count > 4000 {
            let shared = min(oldSlice.count, newSlice.count)
            for i in 0..<shared {
                markKind(prefix + i + 1, .modified)
            }
            if newSlice.count > shared {
                for i in shared..<newSlice.count {
                    markKind(prefix + i + 1, .added)
                }
            } else if oldSlice.count > shared {
                markDeleted(atNewOffset: prefix + shared)
            }
            return GitLineDiff(marksByLine: marks)
        }

        let difference = newSlice.difference(from: oldSlice)
        var removedOffsets: [Int] = []
        var insertedOffsets: [Int] = []
        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                removedOffsets.append(prefix + offset)
            case .insert(let offset, _, _):
                insertedOffsets.append(prefix + offset)
            }
        }
        removedOffsets.sort()
        insertedOffsets.sort()

        if removedOffsets.isEmpty {
            for offset in insertedOffsets {
                markKind(offset + 1, .added)
            }
            return GitLineDiff(marksByLine: marks)
        }

        if insertedOffsets.isEmpty {
            // Map each contiguous block of removed old lines onto its surviving position in newLines.
            let blocks = contiguousRanges(removedOffsets)
            var cumulativeDelta = 0
            for block in blocks {
                let newOffset = min(newLines.count, max(0, block.lowerBound - cumulativeDelta))
                markDeleted(atNewOffset: newOffset)
                cumulativeDelta += block.count
            }
            return GitLineDiff(marksByLine: marks)
        }

        // Pair adjacent remove/insert hunks as modified lines vs pure insertions/deletions.
        let ops = buildDiffOperations(oldSlice: oldSlice, newSlice: newSlice, baseOffset: prefix)
        var pendingDeletes = 0
        var lastNewOffset = prefix

        func flushPendingDeletes() {
            guard pendingDeletes > 0 else { return }
            markDeleted(atNewOffset: lastNewOffset)
            pendingDeletes = 0
        }

        var index = 0
        while index < ops.count {
            switch ops[index] {
            case .equal(let newOffset):
                flushPendingDeletes()
                lastNewOffset = newOffset + 1
                index += 1
            case .remove, .insert:
                var removeCount = 0
                var inserted: [Int] = []
                while index < ops.count {
                    if case .remove = ops[index] {
                        removeCount += 1
                        index += 1
                    } else if case .insert(let newOffset) = ops[index] {
                        inserted.append(newOffset)
                        index += 1
                    } else {
                        break
                    }
                }
                let modifiedCount = min(removeCount, inserted.count)
                for i in 0..<modifiedCount {
                    markKind(inserted[i] + 1, .modified)
                }
                for i in modifiedCount..<inserted.count {
                    markKind(inserted[i] + 1, .added)
                }
                if removeCount > inserted.count {
                    let anchor = inserted.last.map { $0 + 1 } ?? lastNewOffset
                    pendingDeletes += removeCount - inserted.count
                    lastNewOffset = anchor
                    flushPendingDeletes()
                }
                if let last = inserted.last {
                    lastNewOffset = last + 1
                }
            }
        }
        flushPendingDeletes()

        return GitLineDiff(marksByLine: marks)
    }

    private enum DiffOp {
        case equal(newOffset: Int)
        case remove
        case insert(newOffset: Int)
    }

    private static func buildDiffOperations(oldSlice: [String], newSlice: [String], baseOffset: Int) -> [DiffOp] {
        let diff = newSlice.difference(from: oldSlice)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var ops: [DiffOp] = []
        var i = 0
        var j = 0
        while i < oldSlice.count || j < newSlice.count {
            if i < oldSlice.count && removed.contains(i) {
                ops.append(.remove)
                i += 1
            } else if j < newSlice.count && inserted.contains(j) {
                ops.append(.insert(newOffset: baseOffset + j))
                j += 1
            } else if i < oldSlice.count && j < newSlice.count {
                ops.append(.equal(newOffset: baseOffset + j))
                i += 1
                j += 1
            } else if i < oldSlice.count {
                ops.append(.remove)
                i += 1
            } else {
                ops.append(.insert(newOffset: baseOffset + j))
                j += 1
            }
        }
        return ops
    }

    private static func contiguousRanges(_ sortedOffsets: [Int]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for offset in sortedOffsets {
            if let last = ranges.last, last.upperBound == offset {
                ranges[ranges.count - 1] = last.lowerBound..<(offset + 1)
            } else {
                ranges.append(offset..<(offset + 1))
            }
        }
        return ranges
    }

    private static func normalizedLines(_ text: String) -> [String] {
        let lf = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = lf.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lf.hasSuffix("\n"), !lines.isEmpty {
            lines.removeLast()
        }
        return lines
    }
}

struct GitCommitFile: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let originalPath: String?
    let status: GitFileStatus

    var fileName: String {
        (path as NSString).lastPathComponent
    }
}

struct GitSideBySideDiff: Equatable, Sendable {
    enum SideKind: Equatable, Sendable {
        case unchanged
        case added
        case removed
        case empty
    }

    struct Row: Identifiable, Equatable, Sendable {
        let id: Int
        let leftLineNumber: Int?
        let leftText: String
        let leftKind: SideKind
        let leftHighlightRange: NSRange?
        let rightLineNumber: Int?
        let rightText: String
        let rightKind: SideKind
        let rightHighlightRange: NSRange?
        let hunkIndex: Int?

        var isChanged: Bool { hunkIndex != nil }
    }

    enum DisplayItem: Identifiable, Equatable, Sendable {
        case row(Row)
        case collapsed(id: String, lineCount: Int)

        var id: String {
            switch self {
            case .row(let row): "r-\(row.id)"
            case .collapsed(let id, _): "c-\(id)"
            }
        }
    }

    static let empty = GitSideBySideDiff(rows: [], hunkStartRowIDs: [], addedCount: 0, removedCount: 0)

    let rows: [Row]
    let hunkStartRowIDs: [Int]
    let addedCount: Int
    let removedCount: Int

    var isEmpty: Bool { rows.isEmpty }
    var hasChanges: Bool { !hunkStartRowIDs.isEmpty }

    func compactItems(contextLines: Int = 3) -> [DisplayItem] {
        guard hasChanges else { return rows.map(DisplayItem.row) }
        var include = [Bool](repeating: false, count: rows.count)
        for (index, row) in rows.enumerated() where row.isChanged {
            let low = max(0, index - contextLines)
            let high = min(rows.count - 1, index + contextLines)
            for idx in low...high {
                include[idx] = true
            }
        }
        var items: [DisplayItem] = []
        var skipped = 0
        var collapsedIndex = 0
        for (index, row) in rows.enumerated() {
            if include[index] {
                if skipped > 0 {
                    items.append(.collapsed(id: "\(collapsedIndex)", lineCount: skipped))
                    collapsedIndex += 1
                    skipped = 0
                }
                items.append(.row(row))
            } else {
                skipped += 1
            }
        }
        if skipped > 0 {
            items.append(.collapsed(id: "\(collapsedIndex)", lineCount: skipped))
        }
        return items
    }

    static func build(oldText: String, newText: String) -> GitSideBySideDiff {
        let oldLines = normalizedLines(oldText)
        let newLines = normalizedLines(newText)

        if oldLines == newLines {
            let rows = oldLines.enumerated().map { index, line in
                Row(
                    id: index,
                    leftLineNumber: index + 1,
                    leftText: line,
                    leftKind: .unchanged,
                    leftHighlightRange: nil,
                    rightLineNumber: index + 1,
                    rightText: line,
                    rightKind: .unchanged,
                    rightHighlightRange: nil,
                    hunkIndex: nil
                )
            }
            return GitSideBySideDiff(rows: rows, hunkStartRowIDs: [], addedCount: 0, removedCount: 0)
        }

        var prefix = 0
        let minCount = min(oldLines.count, newLines.count)
        while prefix < minCount && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }

        var oldSuffix = oldLines.count
        var newSuffix = newLines.count
        while oldSuffix > prefix && newSuffix > prefix && oldLines[oldSuffix - 1] == newLines[newSuffix - 1] {
            oldSuffix -= 1
            newSuffix -= 1
        }

        var rows: [Row] = []
        var hunkStartRowIDs: [Int] = []
        var addedCount = 0
        var removedCount = 0
        var nextID = 0

        func appendUnchanged(oldIndex: Int, newIndex: Int) {
            rows.append(Row(
                id: nextID,
                leftLineNumber: oldIndex + 1,
                leftText: oldLines[oldIndex],
                leftKind: .unchanged,
                leftHighlightRange: nil,
                rightLineNumber: newIndex + 1,
                rightText: newLines[newIndex],
                rightKind: .unchanged,
                rightHighlightRange: nil,
                hunkIndex: nil
            ))
            nextID += 1
        }

        func appendHunk(removed: [Int], inserted: [Int]) {
            guard !removed.isEmpty || !inserted.isEmpty else { return }
            let hunkIndex = hunkStartRowIDs.count
            hunkStartRowIDs.append(nextID)
            let paired = min(removed.count, inserted.count)
            for idx in 0..<paired {
                let leftLine = oldLines[removed[idx]]
                let rightLine = newLines[inserted[idx]]
                let (leftHL, rightHL) = inlineHighlightRanges(left: leftLine, right: rightLine)
                rows.append(Row(
                    id: nextID,
                    leftLineNumber: removed[idx] + 1,
                    leftText: leftLine,
                    leftKind: .removed,
                    leftHighlightRange: leftHL,
                    rightLineNumber: inserted[idx] + 1,
                    rightText: rightLine,
                    rightKind: .added,
                    rightHighlightRange: rightHL,
                    hunkIndex: hunkIndex
                ))
                nextID += 1
                removedCount += 1
                addedCount += 1
            }
            for idx in paired..<removed.count {
                rows.append(Row(
                    id: nextID,
                    leftLineNumber: removed[idx] + 1,
                    leftText: oldLines[removed[idx]],
                    leftKind: .removed,
                    leftHighlightRange: nil,
                    rightLineNumber: nil,
                    rightText: "",
                    rightKind: .empty,
                    rightHighlightRange: nil,
                    hunkIndex: hunkIndex
                ))
                nextID += 1
                removedCount += 1
            }
            for idx in paired..<inserted.count {
                rows.append(Row(
                    id: nextID,
                    leftLineNumber: nil,
                    leftText: "",
                    leftKind: .empty,
                    leftHighlightRange: nil,
                    rightLineNumber: inserted[idx] + 1,
                    rightText: newLines[inserted[idx]],
                    rightKind: .added,
                    rightHighlightRange: nil,
                    hunkIndex: hunkIndex
                ))
                nextID += 1
                addedCount += 1
            }
        }

        for idx in 0..<prefix {
            appendUnchanged(oldIndex: idx, newIndex: idx)
        }

        let oldSlice = Array(oldLines[prefix..<oldSuffix])
        let newSlice = Array(newLines[prefix..<newSuffix])

        if oldSlice.count + newSlice.count > 4000 {
            let removed = Array(prefix..<oldSuffix)
            let inserted = Array(prefix..<newSuffix)
            appendHunk(removed: removed, inserted: inserted)
        } else {
            let diff = newSlice.difference(from: oldSlice)
            var removedOffsets = Set<Int>()
            var insertedOffsets = Set<Int>()
            for change in diff {
                switch change {
                case .remove(let offset, _, _): removedOffsets.insert(offset)
                case .insert(let offset, _, _): insertedOffsets.insert(offset)
                }
            }
            var i = 0
            var j = 0
            while i < oldSlice.count || j < newSlice.count {
                if (i < oldSlice.count && removedOffsets.contains(i)) || (j < newSlice.count && insertedOffsets.contains(j)) {
                    var hunkRemoved: [Int] = []
                    var hunkInserted: [Int] = []
                    while (i < oldSlice.count && removedOffsets.contains(i)) || (j < newSlice.count && insertedOffsets.contains(j)) {
                        if i < oldSlice.count && removedOffsets.contains(i) {
                            hunkRemoved.append(prefix + i)
                            i += 1
                        }
                        if j < newSlice.count && insertedOffsets.contains(j) {
                            hunkInserted.append(prefix + j)
                            j += 1
                        }
                    }
                    appendHunk(removed: hunkRemoved, inserted: hunkInserted)
                } else if i < oldSlice.count && j < newSlice.count {
                    appendUnchanged(oldIndex: prefix + i, newIndex: prefix + j)
                    i += 1
                    j += 1
                } else if i < oldSlice.count {
                    appendHunk(removed: [prefix + i], inserted: [])
                    i += 1
                } else {
                    appendHunk(removed: [], inserted: [prefix + j])
                    j += 1
                }
            }
        }

        let suffixCount = oldLines.count - oldSuffix
        for offset in 0..<suffixCount {
            appendUnchanged(oldIndex: oldSuffix + offset, newIndex: newSuffix + offset)
        }

        return GitSideBySideDiff(
            rows: rows,
            hunkStartRowIDs: hunkStartRowIDs,
            addedCount: addedCount,
            removedCount: removedCount
        )
    }

    private static func inlineHighlightRanges(left: String, right: String) -> (NSRange?, NSRange?) {
        let leftNS = left as NSString
        let rightNS = right as NSString
        let leftLen = leftNS.length
        let rightLen = rightNS.length
        guard leftLen > 0, rightLen > 0 else { return (nil, nil) }

        var prefix = 0
        let minLen = min(leftLen, rightLen)
        while prefix < minLen && leftNS.character(at: prefix) == rightNS.character(at: prefix) {
            prefix += 1
        }

        var suffix = 0
        while suffix < (minLen - prefix) &&
              leftNS.character(at: leftLen - 1 - suffix) == rightNS.character(at: rightLen - 1 - suffix) {
            suffix += 1
        }

        // Avoid tiny coincidental 1-char matches when lines are completely unrelated.
        guard prefix + suffix >= 3 else { return (nil, nil) }

        let leftDiffLen = leftLen - prefix - suffix
        let rightDiffLen = rightLen - prefix - suffix
        let leftRange = leftDiffLen > 0 ? NSRange(location: prefix, length: leftDiffLen) : nil
        let rightRange = rightDiffLen > 0 ? NSRange(location: prefix, length: rightDiffLen) : nil
        return (leftRange, rightRange)
    }

    private static func normalizedLines(_ text: String) -> [String] {
        let lf = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = lf.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lf.hasSuffix("\n"), !lines.isEmpty {
            lines.removeLast()
        }
        return lines
    }
}

struct GitDiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case header
        case hunk
        case added
        case removed
        case context
    }

    let id: Int
    let kind: Kind
    let text: String
}

enum GitError: LocalizedError {
    case gitUnavailable
    case notARepository
    case invalidInput(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .gitUnavailable:
            "未检测到 git 命令行工具。请安装 Xcode Command Line Tools（xcode-select --install）。"
        case .notARepository:
            "当前项目尚未初始化 Git 仓库。"
        case .invalidInput(let message):
            message
        case .commandFailed(let message):
            message
        }
    }
}

enum GitClient {
    static let gitExecutable = "/usr/bin/git"

    static let defaultLatexGitignore = """
    # 仅追踪 .tex 文稿文件
    *
    !*/
    !*.tex
    """

    static func isTrackedTeXPath(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == "tex"
    }

    static func isAvailable() -> Bool {
        FileManager.default.isExecutableFile(atPath: gitExecutable)
    }

    static func inspect(directory: URL, commitLimit: Int = 20) -> GitSnapshot {
        let projectDir = directory.standardizedFileURL
        guard isAvailable() else {
            return GitSnapshot(
                isGitInstalled: false,
                projectDirectory: projectDir,
                repositoryRoot: nil,
                branch: nil,
                headOID: nil,
                hasCommits: false,
                ahead: 0,
                behind: 0,
                remoteName: nil,
                stagedFiles: [],
                unstagedFiles: [],
                recentCommits: [],
                identity: GitIdentity(name: "", email: ""),
                statusByCanonicalPath: [:],
                changedDirectories: []
            )
        }

        let rootResult = runGit(["-C", projectDir.path, "rev-parse", "--show-toplevel"])
        guard rootResult.status == 0, !rootResult.stdout.isEmpty else {
            let identity = readIdentity(in: projectDir)
            return GitSnapshot(
                isGitInstalled: true,
                projectDirectory: projectDir,
                repositoryRoot: nil,
                branch: nil,
                headOID: nil,
                hasCommits: false,
                ahead: 0,
                behind: 0,
                remoteName: nil,
                stagedFiles: [],
                unstagedFiles: [],
                recentCommits: [],
                identity: identity,
                statusByCanonicalPath: [:],
                changedDirectories: []
            )
        }

        let repoRoot = URL(fileURLWithPath: rootResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
            .resolvingSymlinksInPath()
            .standardizedFileURL

        let headCheck = runGit(["-C", repoRoot.path, "rev-parse", "--verify", "HEAD"])
        let hasCommits = headCheck.status == 0
        let headOID = hasCommits ? headCheck.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        let branch = resolveBranchName(in: repoRoot, hasCommits: hasCommits)
        let (ahead, behind) = resolveAheadBehind(in: repoRoot, hasCommits: hasCommits)
        let remoteResult = runGit(["-C", repoRoot.path, "remote"])
        let remoteName = remoteResult.status == 0
            ? remoteResult.stdout.split(whereSeparator: \.isNewline).first.map(String.init)
            : nil

        let statusResult = runGitData(["-C", repoRoot.path, "-c", "core.quotepath=false", "status", "--porcelain=v1", "-z", "-uall"])
        let (staged, unstaged) = parsePorcelainZ(statusResult.stdout, repoRoot: repoRoot)
        let commits = hasCommits ? fetchCommits(in: repoRoot, limit: commitLimit) : []
        let identity = readIdentity(in: repoRoot)
        let index = GitSnapshot.buildStatusIndex(repoRoot: repoRoot, staged: staged, unstaged: unstaged)

        return GitSnapshot(
            isGitInstalled: true,
            projectDirectory: projectDir,
            repositoryRoot: repoRoot,
            branch: branch,
            headOID: headOID,
            hasCommits: hasCommits,
            ahead: ahead,
            behind: behind,
            remoteName: remoteName,
            stagedFiles: staged,
            unstagedFiles: unstaged,
            recentCommits: commits,
            identity: identity,
            statusByCanonicalPath: index.byPath,
            changedDirectories: index.directories
        )
    }

    @discardableResult
    static func initRepository(at directory: URL, createGitignore: Bool) throws -> URL {
        guard isAvailable() else { throw GitError.gitUnavailable }
        let target = directory.standardizedFileURL
        let initMain = runGit(["-C", target.path, "init", "-b", "main"])
        if initMain.status != 0 {
            let fallback = runGit(["-C", target.path, "init"])
            guard fallback.status == 0 else {
                throw GitError.commandFailed(commandMessage(fallback, defaultText: "初始化 Git 仓库失败"))
            }
        }
        if createGitignore {
            let gitignoreURL = target.appendingPathComponent(".gitignore", isDirectory: false)
            if !FileManager.default.fileExists(atPath: gitignoreURL.path) {
                try (defaultLatexGitignore + "\n").write(to: gitignoreURL, atomically: true, encoding: .utf8)
            }
        }
        return target.resolvingSymlinksInPath().standardizedFileURL
    }

    static func stage(paths: [String], in repoRoot: URL) throws {
        guard !paths.isEmpty else { return }
        try checkedGit(["-C", repoRoot.path, "add", "-A", "--"] + paths, defaultError: "暂存文件失败")
    }

    static func stageAll(in repoRoot: URL) throws {
        let statusResult = runGitData(["-C", repoRoot.path, "-c", "core.quotepath=false", "status", "--porcelain=v1", "-z", "-uall"])
        let (_, unstaged) = parsePorcelainZ(statusResult.stdout, repoRoot: repoRoot)
        let paths = Array(Set(unstaged.map(\.path))).sorted()
        guard !paths.isEmpty else { return }
        try stage(paths: paths, in: repoRoot)
    }

    static func unstage(paths: [String], hasCommits: Bool, in repoRoot: URL) throws {
        guard !paths.isEmpty else { return }
        if hasCommits {
            try checkedGit(["-C", repoRoot.path, "reset", "-q", "HEAD", "--"] + paths, defaultError: "取消暂存失败")
        } else {
            try checkedGit(["-C", repoRoot.path, "rm", "--cached", "-r", "-q", "--"] + paths, defaultError: "取消暂存失败")
        }
    }

    static func unstageAll(hasCommits: Bool, in repoRoot: URL) throws {
        let statusResult = runGitData(["-C", repoRoot.path, "-c", "core.quotepath=false", "status", "--porcelain=v1", "-z", "-uall"])
        let (staged, _) = parsePorcelainZ(statusResult.stdout, repoRoot: repoRoot)
        let paths = Array(Set(staged.map(\.path))).sorted()
        guard !paths.isEmpty else { return }
        try unstage(paths: paths, hasCommits: hasCommits, in: repoRoot)
    }

    static func discard(file: GitChangedFile, in repoRoot: URL) throws {
        if file.status == .untracked {
            if FileManager.default.fileExists(atPath: file.url.path) {
                try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
            }
            return
        }
        try checkedGit(["-C", repoRoot.path, "checkout", "--", file.path], defaultError: "放弃更改失败")
    }

    static func commit(message: String, in repoRoot: URL) throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitError.invalidInput("请输入提交说明后再提交。")
        }
        try checkedGit(["-C", repoRoot.path, "commit", "-m", trimmed], defaultError: "提交失败")
    }

    static func setIdentity(name: String, email: String, global: Bool, in repoRoot: URL?) throws {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanEmail.isEmpty else {
            throw GitError.invalidInput("姓名和邮箱不能为空。")
        }
        var prefix: [String] = []
        if global {
            prefix = ["config", "--global"]
        } else if let repoRoot {
            prefix = ["-C", repoRoot.path, "config", "--local"]
        } else {
            throw GitError.notARepository
        }
        try checkedGit(prefix + ["user.name", cleanName], defaultError: "设置 Git 用户名失败")
        try checkedGit(prefix + ["user.email", cleanEmail], defaultError: "设置 Git 邮箱失败")
    }

    static func listBranches(in repoRoot: URL) -> [GitBranch] {
        let result = runGit([
            "-C", repoRoot.path,
            "for-each-ref",
            "--format=%(HEAD)\t%(refname:short)\t%(upstream:short)",
            "refs/heads"
        ])
        guard result.status == 0 else { return [] }
        return result.stdout.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { return nil }
            let isCurrent = parts[0].trimmingCharacters(in: .whitespaces) == "*"
            let name = parts[1]
            let upstream = parts.count >= 3 && !parts[2].isEmpty ? parts[2] : nil
            return GitBranch(name: name, isCurrent: isCurrent, upstream: upstream)
        }
    }

    static func switchBranch(_ name: String, create: Bool = false, in repoRoot: URL) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitError.invalidInput("分支名称不能为空。")
        }
        let args = create
            ? ["-C", repoRoot.path, "checkout", "-b", trimmed]
            : ["-C", repoRoot.path, "checkout", trimmed]
        try checkedGit(args, defaultError: create ? "创建并切换分支失败" : "切换分支失败")
    }

    static func addToGitignore(pattern: String, in repoRoot: URL) throws {
        let clean = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let gitignoreURL = repoRoot.appendingPathComponent(".gitignore", isDirectory: false)
        var existing = (try? String(contentsOf: gitignoreURL, encoding: .utf8)) ?? ""
        let lines = existing.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(clean) { return }
        if !existing.isEmpty && !existing.hasSuffix("\n") {
            existing.append("\n")
        }
        existing.append(clean + "\n")
        try existing.write(to: gitignoreURL, atomically: true, encoding: .utf8)
    }

    static func pull(in repoRoot: URL) throws -> String {
        try checkedGitOutput(["-C", repoRoot.path, "pull", "--ff-only"], defaultError: "拉取更新失败")
    }

    static func push(in repoRoot: URL) throws -> String {
        try checkedGitOutput(["-C", repoRoot.path, "push"], defaultError: "推送到远端失败")
    }

    static func baselineContent(for file: URL, in repoRoot: URL) -> String? {
        guard let rel = relativePath(of: file, to: repoRoot) else { return nil }
        let result = runGitData(["-C", repoRoot.path, "show", "HEAD:\(rel)"])
        guard result.status == 0 else { return nil }
        return String(data: result.stdout, encoding: .utf8)
    }

    static func diff(for file: GitChangedFile, in repoRoot: URL) -> String {
        if file.status == .untracked {
            return untrackedPreview(for: file.url, relativePath: file.path)
        }
        var args = ["-C", repoRoot.path, "-c", "core.quotepath=false", "diff", "--no-color"]
        if file.isStaged {
            args.append("--cached")
        }
        args.append("--")
        args.append(file.path)
        let result = runGit(args)
        if result.status == 0 {
            let trimmed = result.stdout.trimmingCharacters(in: .newlines)
            return trimmed.isEmpty ? "暂无文本差异（可能是权限变更、重命名或空文件）。" : result.stdout
        }
        return commandMessage(result, defaultText: "无法读取差异。")
    }

    static func commitDiff(hash: String, in repoRoot: URL) -> String {
        let result = runGit(["-C", repoRoot.path, "-c", "core.quotepath=false", "show", "--stat", "--patch", "--no-color", hash])
        if result.status == 0 {
            return result.stdout.isEmpty ? "此提交没有文件差异。" : result.stdout
        }
        return commandMessage(result, defaultText: "无法读取提交详情。")
    }

    static func sideBySideForWorkingFile(_ file: GitChangedFile, hasCommits: Bool, in repoRoot: URL) -> (oldTitle: String, newTitle: String, diff: GitSideBySideDiff, note: String?) {
        if file.status == .untracked {
            guard let text = readTextIfInspectable(at: file.url) else {
                return ("未追踪", "工作区", .empty, textFallbackNote(for: file.url))
            }
            return ("无（未追踪）", "工作区", GitSideBySideDiff.build(oldText: "", newText: text), nil)
        }

        if file.isStaged {
            let oldText = hasCommits ? (objectText(spec: "HEAD:\(file.originalPath ?? file.path)", in: repoRoot) ?? "") : ""
            let newText = file.status == .deleted ? "" : (objectText(spec: ":\(file.path)", in: repoRoot) ?? "")
            let oldTitle = hasCommits ? "HEAD" : "无（首次提交）"
            let newTitle = file.status == .deleted ? "已删除（暂存区）" : "已暂存"
            return (oldTitle, newTitle, GitSideBySideDiff.build(oldText: oldText, newText: newText), nil)
        }

        let indexText = objectText(spec: ":\(file.path)", in: repoRoot)
        let oldText = indexText ?? (hasCommits ? (objectText(spec: "HEAD:\(file.path)", in: repoRoot) ?? "") : "")
        let oldTitle = indexText != nil ? "暂存区 / HEAD" : "HEAD"
        if file.status == .deleted {
            return (oldTitle, "已删除（工作区）", GitSideBySideDiff.build(oldText: oldText, newText: ""), nil)
        }
        guard let worktreeText = readTextIfInspectable(at: file.url) else {
            return (oldTitle, "工作区", .empty, textFallbackNote(for: file.url))
        }
        return (oldTitle, "工作区", GitSideBySideDiff.build(oldText: oldText, newText: worktreeText), nil)
    }

    static func commitChangedFiles(hash: String, in repoRoot: URL) -> [GitCommitFile] {
        let result = runGitData([
            "-C", repoRoot.path,
            "-c", "core.quotepath=false",
            "diff-tree", "--root", "--no-commit-id", "--name-status", "-r", "-z", hash
        ])
        guard result.status == 0 else { return [] }
        let fields = result.stdout.split(separator: 0, omittingEmptySubsequences: false)
        var all: [GitCommitFile] = []
        var index = 0
        while index < fields.count {
            guard let statusStr = String(data: fields[index], encoding: .utf8), !statusStr.isEmpty else {
                index += 1
                continue
            }
            index += 1
            let code = statusStr.first ?? "M"
            if code == "R" || code == "C" {
                guard index + 1 < fields.count,
                      let oldPath = String(data: fields[index], encoding: .utf8),
                      let newPath = String(data: fields[index + 1], encoding: .utf8) else { break }
                index += 2
                all.append(GitCommitFile(
                    path: newPath,
                    originalPath: oldPath,
                    status: code == "R" ? .renamed : .copied
                ))
            } else {
                guard index < fields.count,
                      let path = String(data: fields[index], encoding: .utf8) else { break }
                index += 1
                all.append(GitCommitFile(
                    path: path,
                    originalPath: nil,
                    status: statusFromCode(code) ?? .modified
                ))
            }
        }
        let texOnly = all.filter { isTrackedTeXPath($0.path) || ($0.originalPath.map(isTrackedTeXPath) ?? false) }
        return texOnly.isEmpty ? all : texOnly
    }

    static func sideBySideForCommitFile(_ file: GitCommitFile, hash: String, in repoRoot: URL) -> (oldTitle: String, newTitle: String, diff: GitSideBySideDiff) {
        let parentRef = "\(hash)^"
        let hasParent = runGit(["-C", repoRoot.path, "rev-parse", "--verify", parentRef]).status == 0
        let oldText: String
        if hasParent && file.status != .added {
            oldText = objectText(spec: "\(parentRef):\(file.originalPath ?? file.path)", in: repoRoot) ?? ""
        } else {
            oldText = ""
        }
        let newText = file.status == .deleted ? "" : (objectText(spec: "\(hash):\(file.path)", in: repoRoot) ?? "")
        let oldTitle = hasParent ? "提交前" : "初始空版本"
        let newTitle = file.status == .deleted ? "已删除（\(hash.prefix(7))）" : "提交 \(hash.prefix(7))"
        return (oldTitle, newTitle, GitSideBySideDiff.build(oldText: oldText, newText: newText))
    }

    private static func objectText(spec: String, in repoRoot: URL) -> String? {
        let result = runGitData(["-C", repoRoot.path, "show", spec])
        guard result.status == 0 else { return nil }
        return String(data: result.stdout, encoding: .utf8)
    }

    private static func readTextIfInspectable(at url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue <= 2_000_000,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func textFallbackNote(for url: URL) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return "无法读取文件内容。"
        }
        if size.intValue > 2_000_000 {
            return "文件较大（\(ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file))），暂不在此进行逐行对比。"
        }
        return "二进制文件或非 UTF-8 文本，暂不支持逐行对比。"
    }

    static func parseDiffLines(_ rawDiff: String) -> [GitDiffLine] {
        let lines = rawDiff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return lines.enumerated().map { index, line in
            let kind: GitDiffLine.Kind
            if line.hasPrefix("@@") {
                kind = .hunk
            } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff --git") || line.hasPrefix("index ") || line.hasPrefix("new file") || line.hasPrefix("deleted file") || line.hasPrefix("rename ") {
                kind = .header
            } else if line.hasPrefix("+") {
                kind = .added
            } else if line.hasPrefix("-") {
                kind = .removed
            } else {
                kind = .context
            }
            return GitDiffLine(id: index, kind: kind, text: line)
        }
    }

    static func relativePath(of file: URL, to repoRoot: URL) -> String? {
        let canonicalFile = file.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalRoot = repoRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard canonicalFile.hasPrefix(prefix) else { return nil }
        return String(canonicalFile.dropFirst(prefix.count))
    }

    // MARK: - Private Helpers

    private static func untrackedPreview(for url: URL, relativePath: String) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return "无法读取未追踪文件。"
        }
        if size.intValue > 512_000 {
            return "文件较大（\(ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file))），暂不在此预览完整内容。"
        }
        guard let data = try? Data(contentsOf: url), let content = String(data: data, encoding: .utf8) else {
            return "二进制文件或非 UTF-8 文本，暂不预览内容。"
        }
        let bodyLines = content.split(separator: "\n", omittingEmptySubsequences: false)
        var lines = [
            "--- /dev/null",
            "+++ b/\(relativePath)",
            "@@ -0,0 +1,\(max(1, bodyLines.count)) @@"
        ]
        lines.append(contentsOf: bodyLines.map { "+\($0)" })
        return lines.joined(separator: "\n")
    }

    private static func resolveBranchName(in repoRoot: URL, hasCommits: Bool) -> String {
        let sym = runGit(["-C", repoRoot.path, "symbolic-ref", "--short", "HEAD"])
        if sym.status == 0 {
            let name = sym.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        if hasCommits {
            let short = runGit(["-C", repoRoot.path, "rev-parse", "--short", "HEAD"])
            let oid = short.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return oid.isEmpty ? "HEAD (游离)" : "HEAD @ \(oid)"
        }
        return "main"
    }

    private static func resolveAheadBehind(in repoRoot: URL, hasCommits: Bool) -> (Int, Int) {
        guard hasCommits else { return (0, 0) }
        let upstream = runGit(["-C", repoRoot.path, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
        guard upstream.status == 0 else { return (0, 0) }
        let counts = runGit(["-C", repoRoot.path, "rev-list", "--left-right", "--count", "@{upstream}...HEAD"])
        guard counts.status == 0 else { return (0, 0) }
        let parts = counts.stdout.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard parts.count == 2 else { return (0, 0) }
        return (parts[1], parts[0])
    }

    private static func fetchCommits(in repoRoot: URL, limit: Int) -> [GitCommit] {
        let result = runGit([
            "-C", repoRoot.path,
            "log", "-n", "\(max(1, limit))",
            "--format=%H%x1f%h%x1f%s%x1f%an%x1f%cr%x1e"
        ])
        guard result.status == 0 else { return [] }
        return result.stdout.split(separator: "\u{1e}").compactMap { record in
            let cleaned = record.trimmingCharacters(in: .newlines)
            guard !cleaned.isEmpty else { return nil }
            let fields = cleaned.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5 else { return nil }
            return GitCommit(
                id: fields[0],
                shortHash: fields[1],
                subject: fields[2],
                author: fields[3],
                relativeDate: fields[4]
            )
        }
    }

    private static func readIdentity(in directory: URL) -> GitIdentity {
        let name = runGit(["-C", directory.path, "config", "--get", "user.name"])
        let email = runGit(["-C", directory.path, "config", "--get", "user.email"])
        return GitIdentity(
            name: name.status == 0 ? name.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            email: email.status == 0 ? email.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        )
    }

    static func parsePorcelainZ(_ data: Data, repoRoot: URL) -> (staged: [GitChangedFile], unstaged: [GitChangedFile]) {
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        var staged: [GitChangedFile] = []
        var unstaged: [GitChangedFile] = []
        var index = 0

        while index < fields.count {
            let entryData = fields[index]
            index += 1
            guard !entryData.isEmpty,
                  let entry = String(data: entryData, encoding: .utf8),
                  entry.count >= 3 else { continue }

            let chars = Array(entry)
            let x = chars[0]
            let y = chars[1]
            // Porcelain v1 has "XY PATH"
            let path = String(entry.dropFirst(3))
            var originalPath: String?

            if x == "R" || x == "C" || y == "R" || y == "C" {
                if index < fields.count {
                    originalPath = String(data: fields[index], encoding: .utf8)
                    index += 1
                }
            }

            let fileURL = repoRoot.appendingPathComponent(path, isDirectory: false).standardizedFileURL
            guard isTrackedTeXPath(path) || (originalPath.map(isTrackedTeXPath) ?? false) else {
                continue
            }

            if x == "?" && y == "?" {
                unstaged.append(GitChangedFile(
                    id: "U:\(path)",
                    path: path,
                    originalPath: nil,
                    url: fileURL,
                    status: .untracked,
                    isStaged: false
                ))
                continue
            }

            let isConflict = x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D")
            if isConflict {
                unstaged.append(GitChangedFile(
                    id: "U:\(path)",
                    path: path,
                    originalPath: originalPath,
                    url: fileURL,
                    status: .conflicted,
                    isStaged: false
                ))
                continue
            }

            if x != " ", let stagedStatus = statusFromCode(x) {
                staged.append(GitChangedFile(
                    id: "S:\(path)",
                    path: path,
                    originalPath: originalPath,
                    url: fileURL,
                    status: stagedStatus,
                    isStaged: true
                ))
            }

            if y != " ", let unstagedStatus = statusFromCode(y) {
                unstaged.append(GitChangedFile(
                    id: "U:\(path)",
                    path: path,
                    originalPath: nil,
                    url: fileURL,
                    status: unstagedStatus,
                    isStaged: false
                ))
            }
        }

        return (staged, unstaged)
    }

    private static func statusFromCode(_ code: Character) -> GitFileStatus? {
        switch code {
        case "M": .modified
        case "A": .added
        case "D": .deleted
        case "R": .renamed
        case "C": .copied
        case "?": .untracked
        case "U": .conflicted
        default: nil
        }
    }

    private struct GitCommandResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private struct GitDataResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func checkedGit(_ arguments: [String], defaultError: String) throws {
        _ = try checkedGitOutput(arguments, defaultError: defaultError)
    }

    private static func checkedGitOutput(_ arguments: [String], defaultError: String) throws -> String {
        guard isAvailable() else { throw GitError.gitUnavailable }
        let result = runGit(arguments)
        guard result.status == 0 else {
            throw GitError.commandFailed(commandMessage(result, defaultText: defaultError))
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func commandMessage(_ result: GitCommandResult, defaultText: String) -> String {
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty { return err }
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? defaultText : out
    }

    private static func runGit(_ arguments: [String]) -> GitCommandResult {
        let dataResult = runGitData(arguments)
        return GitCommandResult(
            status: dataResult.status,
            stdout: String(decoding: dataResult.stdout, as: UTF8.self),
            stderr: String(decoding: dataResult.stderr, as: UTF8.self)
        )
    }

    private static func runGitData(_ arguments: [String]) -> GitDataResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitExecutable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging([
            "GIT_TERMINAL_PROMPT": "0",
            "LC_ALL": "C.UTF-8"
        ]) { _, new in new }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return GitDataResult(status: 1, stdout: Data(), stderr: Data(error.localizedDescription.utf8))
        }

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return GitDataResult(status: process.terminationStatus, stdout: outData, stderr: errData)
    }
}
