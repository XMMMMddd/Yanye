import PDFKit

/// An immutable PDF and its private SyncTeX copy. In-flight queries retain the snapshot.
final class PDFPreviewSnapshot: Sendable {
    let data: Data
    let syncDocument: SyncTeXDocument?
    private let ownedDirectory: URL?

    init(data: Data, syncDocument: SyncTeXDocument?, ownedDirectory: URL?) {
        self.data = data
        self.syncDocument = syncDocument
        self.ownedDirectory = ownedDirectory
    }

    deinit {
        if let ownedDirectory { try? FileManager.default.removeItem(at: ownedDirectory) }
    }
}

struct PDFDiskRevision: Equatable, Sendable {
    struct FileStamp: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
        let modified: Date

        init?(_ url: URL) {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
                  let device = values[.systemNumber] as? NSNumber,
                  let inode = values[.systemFileNumber] as? NSNumber,
                  let size = values[.size] as? NSNumber,
                  let modified = values[.modificationDate] as? Date else { return nil }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.modified = modified
        }
    }

    struct Sidecar: Equatable, Sendable {
        let url: URL
        let stamp: FileStamp
    }

    let pdf: URL
    let stamp: FileStamp?
    let sidecar: Sidecar?

    init(source: URL, preview: URL? = nil) {
        pdf = preview ?? source.deletingPathExtension().appendingPathExtension("pdf")
        stamp = FileStamp(pdf)
        sidecar = SyncTeXDocument(pdf: pdf, source: source).sidecars
            .compactMap { url in FileStamp(url).map { Sidecar(url: url, stamp: $0) } }
            .filter { $0.stamp.size > 0 }
            .max { $0.stamp.modified < $1.stamp.modified }
    }

    func snapshot(source: URL, previous: Self?) throws -> PDFPreviewSnapshot? {
        guard let stamp else { return nil }
        let data = try Data(contentsOf: pdf)
        // TeX may still be writing a new file in place when we first observe it.
        guard data.count == stamp.size, data.suffix(4_096).range(of: Data("%%EOF".utf8)) != nil,
              let document = PDFDocument(data: data), document.isLocked || document.pageCount > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let sync: Sidecar?
        if let sidecar, !(previous?.stamp != stamp && previous?.sidecar == sidecar),
           // XeLaTeX writes the map before converting XDV to PDF. A clearly older map is stale.
           stamp.modified.timeIntervalSince(sidecar.stamp.modified) <= 5 {
            sync = sidecar
        } else {
            sync = nil
        }
        guard let sync else {
            guard self == Self(source: source, preview: pdf) else { throw CocoaError(.fileReadUnknown) }
            return PDFPreviewSnapshot(data: data, syncDocument: nil, ownedDirectory: nil)
        }

        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("YanYe-Preview-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let copy = directory.appendingPathComponent(pdf.lastPathComponent)
            let map = directory.appendingPathComponent(sync.url.lastPathComponent)
            try data.write(to: copy)
            try manager.copyItem(at: sync.url, to: map)
            guard self == Self(source: source, preview: pdf) else { throw CocoaError(.fileReadUnknown) }
            let cutoff = min(stamp.modified, sync.stamp.modified)
            let document = SyncTeXDocument(pdf: copy, source: source, sourceCutoff: cutoff)
            return PDFPreviewSnapshot(data: data, syncDocument: document, ownedDirectory: directory)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }
}
