import Foundation

struct ProjectFileTree: Equatable {
    struct Entry: Equatable {
        let url: URL
        let isDirectory: Bool
    }

    struct Row: Identifiable {
        let entry: Entry
        let depth: Int

        var id: URL { entry.url }
    }

    let directory: URL
    let files: [URL]
    private let children: [String: [Entry]]

    init(in directory: URL, including required: [URL]) {
        self.directory = directory.standardizedFileURL
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        var files = Set(required.map(\.standardizedFileURL))
        var folders: [URL] = []

        if let listing = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) {
            for case let item as URL in listing {
                let values = try? item.resourceValues(forKeys: keys)
                if values?.isDirectory == true,
                   [".git", ".agents", ".claude", ".yanye"].contains(item.lastPathComponent) {
                    listing.skipDescendants()
                    continue
                }
                if values?.isSymbolicLink == true || values?.isRegularFile == true {
                    files.insert(item.standardizedFileURL)
                } else if values?.isDirectory == true {
                    folders.append(item.standardizedFileURL)
                }
            }
        }

        let anchor = required.first?.standardizedFileURL
        self.files = files.sorted { first, second in
            if first == anchor { return second != anchor }
            if second == anchor { return false }
            return first.path.localizedStandardCompare(second.path) == .orderedAscending
        }

        var entriesByFolder: [String: [Entry]] = [:]
        let root = self.directory.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        for folder in folders {
            entriesByFolder[folder.deletingLastPathComponent().path, default: []].append(Entry(url: folder, isDirectory: true))
        }
        for file in files {
            let folder = file.path.hasPrefix(prefix) ? file.deletingLastPathComponent().path : root
            entriesByFolder[folder, default: []].append(Entry(url: file, isDirectory: false))
        }
        children = entriesByFolder.mapValues { entries in
            entries.sorted { first, second in
                if first.isDirectory != second.isDirectory { return first.isDirectory }
                return first.url.lastPathComponent.localizedStandardCompare(second.url.lastPathComponent) == .orderedAscending
            }
        }
    }

    func visibleRows(expanded: Set<URL>) -> [Row] {
        var rows: [Row] = []
        func appendChildren(of folder: URL, depth: Int) {
            for entry in children[folder.path, default: []] {
                rows.append(Row(entry: entry, depth: depth))
                if entry.isDirectory && expanded.contains(entry.url) {
                    appendChildren(of: entry.url, depth: depth + 1)
                }
            }
        }
        appendChildren(of: directory, depth: 0)
        return rows
    }
}
