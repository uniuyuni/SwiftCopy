import Foundation

/// Pure planning logic shared by the view model and the tests.
nonisolated enum SyncLogic {
    struct Comparison {
        var results: [UUID: ComparisonStatus] = [:]
        var errors: [ErrorLogItem] = []
    }

    static func destURL(for item: FileItem, destRoot: URL) -> URL {
        destRoot.appendingPathComponent(item.relativePath)
    }

    /// Non-nil when copying between the two folders could overwrite or delete source data.
    static func overlapMessage(source: URL, dest: URL) -> String? {
        if isSameOrInside(dest, source) {
            return "The destination folder is the same as, or inside, the source folder. Choose separate folders."
        }
        if isSameOrInside(source, dest) {
            return "The source folder is inside the destination folder. Choose separate folders."
        }
        return nil
    }

    /// True if `child` is `ancestor` or lies inside it. Uses file identity, so symlinks,
    /// firmlinks and case differences in the path do not hide an overlap.
    static func isSameOrInside(_ child: URL, _ ancestor: URL) -> Bool {
        let childComponents = child.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard let target = CopyManager.fileIdentifier(ancestor) else {
            let ancestorComponents = ancestor.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return childComponents.starts(with: ancestorComponents)
        }
        for n in stride(from: childComponents.count, through: 1, by: -1) {
            let url = URL(fileURLWithPath: NSString.path(withComponents: Array(childComponents[0..<n])))
            if let id = CopyManager.fileIdentifier(url), id.isEqual(target) { return true }
        }
        return false
    }

    static func compareTree(items: [FileItem], destRoot: URL, rule: OverwriteRule, compareByHash: Bool,
                            recursive: Bool, destIsCaseSensitive: Bool) -> Comparison {
        var comparison = Comparison()
        compare(items, destRoot: destRoot, rule: rule, compareByHash: compareByHash, recursive: recursive,
                caseSensitive: destIsCaseSensitive, into: &comparison)
        return comparison
    }

    /// Returns true if anything in `items` needs copying.
    @discardableResult
    private static func compare(_ items: [FileItem], destRoot: URL, rule: OverwriteRule, compareByHash: Bool,
                                recursive: Bool, caseSensitive: Bool,
                                into comparison: inout Comparison) -> Bool {
        let collisions = nameCollisions(items, caseSensitive: caseSensitive)
        var hasChanges = false
        for item in items {
            if collisions.contains(item.id) {
                let message = "Name differs only in case or Unicode form from another item; it would collide at the destination"
                comparison.results[item.id] = .error
                comparison.errors.append(ErrorLogItem(date: Date(), message: message, fileURL: item.url))
                continue
            }
            // With recursive scan off, only top-level files are compared and copied.
            if item.isDirectory && !recursive { continue }

            let result = DateComparator.compare(source: item, destPath: destURL(for: item, destRoot: destRoot),
                                                rule: rule, compareByHash: compareByHash)
            var status = result.status
            if let message = result.message, item.scanError == nil {
                // Scan errors are already in the log.
                comparison.errors.append(ErrorLogItem(date: Date(), message: message, fileURL: item.url))
            }
            if status != .error, let children = item.children {
                let childChanges = compare(children, destRoot: destRoot, rule: rule, compareByHash: compareByHash,
                                           recursive: recursive, caseSensitive: caseSensitive,
                                           into: &comparison)
                // A folder that exists but has changed contents is shown as an update.
                if status == .skip && childChanges { status = .update }
            }
            comparison.results[item.id] = status
            if status == .add || status == .update { hasChanges = true }
        }
        return hasChanges
    }

    private static func nameCollisions(_ items: [FileItem], caseSensitive: Bool) -> Set<UUID> {
        var groups: [String: [UUID]] = [:]
        for item in items {
            var key = item.name.precomposedStringWithCanonicalMapping
            if !caseSensitive { key = key.folding(options: .caseInsensitive, locale: nil) }
            groups[key, default: []].append(item.id)
        }
        return Set(groups.values.filter { $0.count > 1 }.flatMap { $0 })
    }

    /// IDs of items that need copying (.add/.update) plus the folders containing them.
    static func smartSelection(items: [FileItem], results: [UUID: ComparisonStatus]) -> Set<UUID> {
        var selected: Set<UUID> = []
        _ = collectNeeded(items, results: results, into: &selected)
        return selected
    }

    private static func collectNeeded(_ items: [FileItem], results: [UUID: ComparisonStatus],
                                      into selected: inout Set<UUID>) -> Bool {
        var any = false
        for item in items {
            var needed = results[item.id] == .add || results[item.id] == .update
            if let children = item.children, collectNeeded(children, results: results, into: &selected) {
                needed = true
            }
            if needed {
                selected.insert(item.id)
                any = true
            }
        }
        return any
    }

    /// Whether an item is copied, given its status at copy time.
    /// `forced` means the user ticked this file individually, which overrides "skip" but never an error.
    static func shouldCopy(status: ComparisonStatus, forced: Bool) -> Bool {
        switch status {
        case .add, .update: return true
        case .skip: return forced
        case .done, .error: return false
        }
    }
}
