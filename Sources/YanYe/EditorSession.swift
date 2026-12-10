import CryptoKit
import Foundation

@MainActor
enum EditorSession {
    struct Presentation: Codable {
        var foldedRanges: [NSRange] = []
        var scrollY: Double?
        var topCharacter: Int?
        var topInset: Double?
    }

    struct ViewState: Codable {
        let fingerprint: Data
        let selection: NSRange
        let presentation: Presentation
        let collapsedOutline: Set<ManuscriptOutline.Key>
    }

    struct Bookmark: Codable {
        let number: Int
        let file: URL
        let anchor: LineAnchor
    }

    struct LineAnchor: Codable {
        let offset: Int
        let fingerprint: Data

        init(at offset: Int, in source: NSString) {
            let range = source.lineRange(for: NSRange(location: min(offset, source.length), length: 0))
            self.offset = range.location
            fingerprint = EditorSession.fingerprint(source.substring(with: range))
        }

        func resolve(in source: NSString) -> Int? {
            guard offset >= 0 else { return nil }
            let current = source.lineRange(for: NSRange(location: min(offset, source.length), length: 0))
            if current.location == offset, matches(current, in: source) { return offset }
            var candidate: Int?
            var start = 0
            while start <= source.length {
                let range = source.lineRange(for: NSRange(location: start, length: 0))
                if range.location == start, matches(range, in: source) {
                    guard candidate == nil else { return nil }
                    candidate = start
                }
                guard NSMaxRange(range) > start else { break }
                start = NSMaxRange(range)
            }
            return candidate
        }

        private func matches(_ range: NSRange, in source: NSString) -> Bool {
            EditorSession.fingerprint(source.substring(with: range)) == fingerprint
        }
    }

    static func view(for file: URL) -> ViewState? {
        load(ViewState.self, key: key(for: file, kind: "View"))
    }

    static func saveView(_ view: ViewState?, for file: URL) {
        save(view, key: key(for: file, kind: "View"))
    }

    static func bookmarks(for entry: URL) -> [Bookmark] {
        load([Bookmark].self, key: key(for: entry, kind: "Bookmarks")) ?? []
    }

    static func saveBookmarks(_ bookmarks: [Bookmark], for entry: URL) {
        save(bookmarks.isEmpty ? nil : bookmarks, key: key(for: entry, kind: "Bookmarks"))
    }

    nonisolated static func fingerprint(_ source: String) -> Data {
        Data(SHA256.hash(data: Data(source.utf8)))
    }

    private static func key(for file: URL, kind: String) -> String {
        let path = file.resolvingSymlinksInPath().path
        return "EditorSession.\(kind).v1.\(fingerprint(path).base64EncodedString())"
    }

    private static func load<Value: Decodable>(_ type: Value.Type, key: String) -> Value? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }

    private static func save<Value: Encodable>(_ value: Value?, key: String) {
        guard let value else {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        if let data = try? PropertyListEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
