import Foundation
import CryptoKit

nonisolated enum DateComparator {
    struct Result: Equatable {
        let status: ComparisonStatus
        /// Why the status is `.error`.
        let message: String?

        static func ok(_ status: ComparisonStatus) -> Result { Result(status: status, message: nil) }
        static func error(_ message: String) -> Result { Result(status: .error, message: message) }
    }

    /// Tolerance for file system timestamp granularity (HFS+, APFS, FAT32) and copy delays.
    static let tolerance: TimeInterval = 2.0

    static func compare(source: FileItem, destPath: URL, rule: OverwriteRule = .ifNewer, compareByHash: Bool = false) -> Result {
        if let scanError = source.scanError { return .error(scanError) }

        let destKind: FileItem.Kind
        do {
            guard let kind = try FileScanner.kind(at: destPath) else { return .ok(.add) }
            destKind = kind
        } catch {
            return .error("Cannot read destination: \(error.localizedDescription)")
        }
        guard destKind == source.kind else {
            return .error("Type mismatch: source is \(describe(source.kind)), destination is \(describe(destKind))")
        }
        // Folders are containers: their own date/size says nothing about their contents.
        if source.kind == .directory { return .ok(.skip) }

        switch rule {
        case .always: return .ok(.update)
        case .never: return .ok(.skip)
        case .ifNewer: break
        }

        do {
            if compareByHash {
                return .ok(try sameContent(source: source, dest: destPath) ? .skip : .update)
            }
            let destDate = try destModificationDate(destPath, kind: destKind)
            return .ok(source.modificationDate.timeIntervalSince(destDate) > tolerance ? .update : .skip)
        } catch {
            return .error("Cannot compare: \(error.localizedDescription)")
        }
    }

    private static func describe(_ kind: FileItem.Kind) -> String {
        switch kind {
        case .file: return "a file"
        case .directory: return "a folder"
        case .package: return "a package"
        case .symlink: return "a symbolic link"
        }
    }

    private static func destModificationDate(_ url: URL, kind: FileItem.Kind) throws -> Date {
        if kind == .package { return try FileScanner.packageStats(url).0 }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attrs[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return date
    }

    private static func sameContent(source: FileItem, dest: URL) throws -> Bool {
        let fm = FileManager.default
        switch source.kind {
        case .symlink:
            return try fm.destinationOfSymbolicLink(atPath: source.url.path) == fm.destinationOfSymbolicLink(atPath: dest.path)
        case .package:
            // Packages are compared by total size and latest date (hashing every member is not done).
            let (destDate, destSize) = try FileScanner.packageStats(dest)
            return source.size == destSize && source.modificationDate.timeIntervalSince(destDate) <= tolerance
        case .file:
            let destSize = (try fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value
            if destSize != source.size { return false }
            return try hash(source.url) == hash(dest)
        case .directory:
            return true
        }
    }

    static func hash(_ url: URL) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: 1024 * 1024) }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize()
    }
}
