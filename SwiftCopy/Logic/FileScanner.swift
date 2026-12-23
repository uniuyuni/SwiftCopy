import Foundation

nonisolated enum FileScanner {
    struct Result {
        var items: [FileItem]
        var errors: [ErrorLogItem]
    }

    static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey,
    ]

    static func kind(of values: URLResourceValues) -> FileItem.Kind {
        if values.isSymbolicLink == true { return .symlink }
        if values.isDirectory == true { return values.isPackage == true ? .package : .directory }
        return .file
    }

    /// Kind of the entry at `url` without following a final symlink. nil if nothing is there.
    static func kind(at url: URL) throws -> FileItem.Kind? {
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return nil }
        return kind(of: try URL(fileURLWithPath: url.path).resourceValues(forKeys: resourceKeys))
    }

    /// Scans `root` recursively. Unreadable entries are kept in the tree with `scanError` set
    /// and reported in `errors`, so a partial scan is never silent.
    static func scan(root: URL, includeHidden: Bool) -> Result {
        var errors: [ErrorLogItem] = []
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            errors.append(ErrorLogItem(date: Date(), message: "Folder not found or not a folder", fileURL: root))
            return Result(items: [], errors: errors)
        }
        do {
            let items = try scanDirectory(root, relative: "", includeHidden: includeHidden, errors: &errors)
            return Result(items: items, errors: errors)
        } catch {
            errors.append(ErrorLogItem(date: Date(), message: "Cannot read folder: \(error.localizedDescription)", fileURL: root))
            return Result(items: [], errors: errors)
        }
    }

    private static func scanDirectory(_ dir: URL, relative: String, includeHidden: Bool,
                                      errors: inout [ErrorLogItem]) throws -> [FileItem] {
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        let contents = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(resourceKeys), options: options)

        var items: [FileItem] = []
        for url in contents {
            let rel = relative.isEmpty ? url.lastPathComponent : relative + "/" + url.lastPathComponent
            items.append(makeItem(url, relative: rel, includeHidden: includeHidden, errors: &errors))
        }
        return items.sorted { $0.name < $1.name }
    }

    private static func makeItem(_ url: URL, relative: String, includeHidden: Bool,
                                 errors: inout [ErrorLogItem]) -> FileItem {
        func failed(_ message: String, kind: FileItem.Kind = .file) -> FileItem {
            errors.append(ErrorLogItem(date: Date(), message: message, fileURL: url))
            return FileItem(url: url, kind: kind, relativePath: relative, modificationDate: .distantPast,
                            size: 0, children: kind == .directory ? [] : nil, scanError: message)
        }

        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: resourceKeys)
        } catch {
            return failed("Cannot read item: \(error.localizedDescription)")
        }
        let kind = kind(of: values)
        guard var date = values.contentModificationDate else {
            return failed("Modification date unavailable", kind: kind)
        }
        var size = Int64(values.fileSize ?? 0)

        switch kind {
        case .directory:
            do {
                let children = try scanDirectory(url, relative: relative, includeHidden: includeHidden, errors: &errors)
                return FileItem(url: url, kind: kind, relativePath: relative, modificationDate: date,
                                size: 0, children: children)
            } catch {
                return failed("Cannot read folder: \(error.localizedDescription)", kind: .directory)
            }
        case .package:
            do {
                (date, size) = try packageStats(url)
            } catch {
                return failed("Cannot read package: \(error.localizedDescription)", kind: .package)
            }
        case .file, .symlink:
            break
        }
        return FileItem(url: url, kind: kind, relativePath: relative, modificationDate: date, size: size)
    }

    /// Latest modification date and total size of everything inside a package.
    static func packageStats(_ url: URL) throws -> (Date, Int64) {
        var latest = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
        var total: Int64 = 0
        var enumError: Error?
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) { _, error in
            enumError = error
            return false
        }
        while let child = enumerator?.nextObject() as? URL {
            let v = try child.resourceValues(forKeys: Set(keys))
            if let d = v.contentModificationDate, d > latest { latest = d }
            total += Int64(v.fileSize ?? 0)
        }
        if let enumError { throw enumError }
        return (latest, total)
    }
}
