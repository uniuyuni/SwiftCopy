import Foundation

nonisolated enum CopyManager {
    enum CopyError: LocalizedError {
        case sameItem
        case typeMismatch(source: FileItem.Kind, dest: FileItem.Kind)

        var errorDescription: String? {
            switch self {
            case .sameItem:
                return "Source and destination are the same item"
            case let .typeMismatch(source, dest):
                return "Destination is a different kind of item (\(dest)) than the source (\(source)); not overwritten"
            }
        }
    }

    /// Copies `source` to `dest` without ever deleting the existing destination first:
    /// the copy is written to a temporary item on the destination volume and then swapped in.
    /// If anything fails, the existing destination is left untouched.
    ///
    /// - Returns: false if the item was copied but its dates could not be applied.
    @discardableResult
    static func copy(source: URL, dest: URL, kind: FileItem.Kind, preserveAttributes: Bool = true) throws -> Bool {
        let fm = FileManager.default
        let parent = dest.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)

        let destKind = try FileScanner.kind(at: dest)
        if let destKind {
            if isSameItem(source, dest) { throw CopyError.sameItem }
            guard destKind == kind else { throw CopyError.typeMismatch(source: kind, dest: destKind) }
        }

        let tmpDir = try temporaryDirectory(near: parent)
        defer { try? fm.removeItem(at: tmpDir) }
        let tmp = tmpDir.appendingPathComponent(dest.lastPathComponent)
        try fm.copyItem(at: source, to: tmp)

        if destKind == .symlink {
            // replaceItemAt follows links and fails on them; rename(2) swaps a link atomically.
            guard rename(tmp.path, dest.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else if destKind != nil {
            _ = try fm.replaceItemAt(dest, withItemAt: tmp, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: tmp, to: dest)
        }

        // Link dates are not set: setAttributes would follow the link and touch its target.
        if kind == .symlink { return true }
        do {
            if preserveAttributes {
                try copyAttributes(source: source, dest: dest)
            } else {
                // copyItem keeps the source dates, so stamp "now" explicitly.
                let now = Date()
                try fm.setAttributes([.modificationDate: now, .creationDate: now], ofItemAtPath: dest.path)
            }
            return true
        } catch {
            return false
        }
    }

    static func copyAttributes(source: URL, dest: URL) throws {
        let fileManager = FileManager.default
        // Only modification and creation dates; other attributes may be read-only on the destination.
        let attributes = try fileManager.attributesOfItem(atPath: source.path)
        var newAttributes: [FileAttributeKey: Any] = [:]
        if let modDate = attributes[.modificationDate] {
            newAttributes[.modificationDate] = modDate
        }
        if let creationDate = attributes[.creationDate] {
            newAttributes[.creationDate] = creationDate
        }
        if !newAttributes.isEmpty {
            try fileManager.setAttributes(newAttributes, ofItemAtPath: dest.path)
        }
    }

    static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        guard let idA = fileIdentifier(a), let idB = fileIdentifier(b) else { return false }
        return idA.isEqual(idB)
    }

    static func fileIdentifier(_ url: URL) -> NSObjectProtocol? {
        // Fresh URL so cached resource values are never reused.
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileResourceIdentifierKey])
        return values?.fileResourceIdentifier as? NSObjectProtocol
    }

    /// A temporary folder on the same volume as `dir`, so the final swap is a rename.
    private static func temporaryDirectory(near dir: URL) throws -> URL {
        let fm = FileManager.default
        if let url = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dir, create: true) {
            return url
        }
        let url = dir.appendingPathComponent(".SwiftCopy-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: nil)
        return url
    }
}
