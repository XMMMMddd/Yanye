import Foundation

@MainActor
struct WorkspaceBuffer {
    var text: String
    var saved: String
    var revision: UInt64 = 0
    var savedRevision: UInt64 = 0
    var savedUTF8Count: Int
    var checkedDiskStamp: PDFDiskRevision.FileStamp?
    var selection: NSRange
    var presentation = EditorSession.Presentation()
    let undoManager = UndoManager()

    init(text: String, saved: String, revision: UInt64 = 0, selection: NSRange = NSRange(location: 0, length: 0)) {
        self.text = text
        self.saved = saved
        self.revision = revision
        self.savedRevision = revision
        self.savedUTF8Count = saved.utf8.count
        let length = text.utf16.count
        let start = min(selection.location, length)
        self.selection = NSRange(location: start, length: min(selection.length, length - start))
    }

    var isDirty: Bool {
        guard revision != savedRevision else { return false }
        return text.utf8.count != savedUTF8Count || text != saved
    }

    mutating func markSaved() {
        saved = text
        savedRevision = revision
        savedUTF8Count = saved.utf8.count
        checkedDiskStamp = nil
    }
}
