import Foundation

nonisolated struct FileItem: Identifiable, Equatable, Hashable, Sendable {
    /// What the entry is on disk. Packages (.app, .photoslibrary, ...) are copied as one unit,
    /// symlinks are copied as links (never followed).
    enum Kind: Equatable {
        case file, directory, package, symlink
    }

    let id = UUID()
    let url: URL
    let name: String
    let modificationDate: Date
    let size: Int64
    let kind: Kind
    /// Path relative to the scanned root, "/"-separated. Used to build the destination path.
    let relativePath: String
    /// Set when the entry (or, for a folder, its contents) could not be read during the scan.
    let scanError: String?
    var children: [FileItem]?

    var isDirectory: Bool { kind == .directory }

    init(url: URL, isDirectory: Bool, modificationDate: Date = Date(), size: Int64 = 0, children: [FileItem]? = nil) {
        self.init(url: url, kind: isDirectory ? .directory : .file, relativePath: url.lastPathComponent,
                  modificationDate: modificationDate, size: size, children: children)
    }

    init(url: URL, kind: Kind, relativePath: String, modificationDate: Date, size: Int64,
         children: [FileItem]? = nil, scanError: String? = nil) {
        self.url = url
        self.name = url.lastPathComponent
        self.kind = kind
        self.relativePath = relativePath
        self.modificationDate = modificationDate
        self.size = size
        self.children = children
        self.scanError = scanError
    }

    static func == (lhs: FileItem, rhs: FileItem) -> Bool {
        return lhs.url == rhs.url && lhs.modificationDate == rhs.modificationDate && lhs.size == rhs.size
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(url)
    }
}
