import Foundation
import SwiftUI
import Combine

class MainViewModel: ObservableObject {
    // Changing either folder drops the previous scan, so a stale list can never be copied.
    @Published var sourcePath: URL? { didSet { if sourcePath != oldValue { invalidateScan() } } }
    @Published var destPath: URL? { didSet { if destPath != oldValue { invalidateScan() } } }
    @Published var sourceFiles: [FileItem] = []
    @Published var comparisonResults: [UUID: ComparisonStatus] = [:] // Map FileItem ID to status
    @Published var destFileOverrides: [UUID: FileItem] = [:] // Map FileItem ID to overridden destination file (for date display)
    @Published var isScanning: Bool = false
    @Published var isCopying: Bool = false
    @Published var progress: Double = 0.0
    @Published var currentFile: String = ""
    @Published var transferSpeed: Double = 0.0 // MB/s
    @Published var timeRemaining: TimeInterval = 0.0 // Seconds

    @Published var sourceFilesCount: Int = 0
    @Published var destFilesCount: Int = 0
    @Published var addCount: Int = 0
    @Published var updateCount: Int = 0

    @Published var errorLog: [ErrorLogItem] = []
    @Published var showErrorLog: Bool = false
    @Published var searchText: String = ""
    /// Message shown in an alert (refused folder pair, copy summary, bad drop).
    @Published var alertMessage: String?

    @Published var shouldAutoPromptForDest: Bool = false

    let settings: AppSettings

    private var cancellables = Set<AnyCancellable>()
    private var lastSettingsHash: Int = 0
    /// Incremented on every scan or folder change; results from older scans are dropped.
    private var scanGeneration = 0
    /// Folders the current `sourceFiles` were scanned from.
    private var scannedSource: URL?
    private var scannedDest: URL?
    private var scanErrorLog: [ErrorLogItem] = []
    /// A scan requested while copying runs when the copy finishes.
    private var needsRescan = false

    init(settings: AppSettings, launchSource: URL? = nil, launchDest: URL? = nil) {
        self.settings = settings

        if let launchSource = launchSource {
            self.sourcePath = launchSource
            if launchDest == nil {
                self.shouldAutoPromptForDest = true
            }
        } else if let sourcePathStr = UserDefaults.standard.string(forKey: "lastSourcePath") {
            self.sourcePath = existingFolder(sourcePathStr)
        }

        if let launchDest = launchDest {
            self.destPath = launchDest
        } else if let destPathStr = UserDefaults.standard.string(forKey: "lastDestPath") {
            self.destPath = existingFolder(destPathStr)
        }

        lastSettingsHash = scanSettingsHash()
        if launchSource != nil && launchDest != nil {
            self.scan()
        }

        // preserveAttributes only affects the copy, so it does not trigger a re-scan.
        settings.objectWillChange
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleSettingsChange()
            }
            .store(in: &cancellables)
    }

    /// A saved folder is restored only if it still exists. Falling back to a parent folder
    /// would silently copy into the wrong place.
    private func existingFolder(_ pathStr: String) -> URL? {
        var isDir: ObjCBool = false
        guard !pathStr.isEmpty,
              FileManager.default.fileExists(atPath: pathStr, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: pathStr)
    }

    private func scanSettingsHash() -> Int {
        var hasher = Hasher()
        hasher.combine(settings.overwriteRule)
        hasher.combine(settings.copyHiddenFiles)
        hasher.combine(settings.recursiveScan)
        hasher.combine(settings.compareByHash)
        return hasher.finalize()
    }

    private func handleSettingsChange() {
        let newHash = scanSettingsHash()
        if newHash != lastSettingsHash {
            lastSettingsHash = newHash
            scan()
        } else {
            // Force UI update so views can react to setting change (e.g. date preview)
            self.objectWillChange.send()
        }
    }

    enum SortOption {
        case name, date, size
    }

    struct DisplayItem: Identifiable {
        var id: UUID { file.id }
        let file: FileItem
        let depth: Int
    }

    @Published var sortOption: SortOption = .name
    @Published var sortAscending: Bool = true
    /// Items that will be copied. Unknown IDs are unselected, so stale state never selects anything.
    @Published var selectedFileIds: Set<UUID> = []
    /// Files the user ticked individually: copied even when the comparison says "skip".
    @Published var forcedFileIds: Set<UUID> = []
    @Published var expandedFolderPaths: Set<URL> = []
    @Published var parentMap: [UUID: UUID] = [:] // Child ID -> Parent ID

    var canStartCopy: Bool {
        !isScanning && !isCopying && scannedSource != nil && scannedSource == sourcePath && scannedDest == destPath
    }

    var errorCount: Int {
        comparisonResults.values.filter { $0 == .error }.count
    }

    var flatFiles: [DisplayItem] {
        let sorted = sortItems(sourceFiles) // Sort top level
        return flatten(items: sorted, depth: 0)
    }

    private func flatten(items: [FileItem], depth: Int) -> [DisplayItem] {
        var result: [DisplayItem] = []
        for item in items {
            if !searchText.isEmpty && !itemMatches(item, query: searchText) {
                continue
            }
            result.append(DisplayItem(file: item, depth: depth))
            if item.isDirectory && expandedFolderPaths.contains(item.url), let children = item.children {
                result.append(contentsOf: flatten(items: sortItems(children), depth: depth + 1))
            }
        }
        return result
    }

    private func itemMatches(_ item: FileItem, query: String) -> Bool {
        if item.name.localizedCaseInsensitiveContains(query) { return true }
        if let children = item.children {
            return children.contains { itemMatches($0, query: query) }
        }
        return false
    }

    func toggleExpand(_ item: FileItem) {
        if expandedFolderPaths.contains(item.url) {
            expandedFolderPaths.remove(item.url)
        } else {
            expandedFolderPaths.insert(item.url)
        }
    }

    func toggleExpandAll() {
        if expandedFolderPaths.isEmpty {
            var allPaths: Set<URL> = []
            func collect(_ items: [FileItem]) {
                for item in items where item.isDirectory {
                    allPaths.insert(item.url)
                    if let children = item.children {
                        collect(children)
                    }
                }
            }
            collect(sourceFiles)
            expandedFolderPaths = allPaths
        } else {
            expandedFolderPaths.removeAll()
        }
    }

    func toggleSelectAll() {
        guard !isCopying else { return }
        let smart = SyncLogic.smartSelection(items: sourceFiles, results: comparisonResults)
        if !smart.isEmpty && smart.isSubset(of: selectedFileIds) {
            selectedFileIds = [] // Deselect All
        } else {
            selectedFileIds = smart // Smart Select
        }
        forcedFileIds = []
    }

    private func sortItems(_ items: [FileItem]) -> [FileItem] {
        return items.sorted { lhs, rhs in
            let result: Bool
            switch sortOption {
            case .name:
                result = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .date:
                result = lhs.modificationDate < rhs.modificationDate
            case .size:
                result = lhs.size < rhs.size
            }
            return sortAscending ? result : !result
        }
    }

    func toggleSelection(for item: FileItem) {
        guard !isCopying else { return }
        if selectedFileIds.contains(item.id) {
            deselect(item)
            return
        }
        selectedFileIds.insert(item.id)
        if let children = item.children {
            // Ticking a folder selects only what needs copying inside it; it never forces overwrites.
            selectedFileIds.formUnion(SyncLogic.smartSelection(items: children, results: comparisonResults))
        } else if !item.isDirectory {
            // Ticking a single file forces it, even if the comparison says "skip".
            forcedFileIds.insert(item.id)
        }
        // A selected child needs its ancestors.
        var currentId = item.id
        while let parentId = parentMap[currentId] {
            selectedFileIds.insert(parentId)
            currentId = parentId
        }
    }

    private func deselect(_ item: FileItem) {
        selectedFileIds.remove(item.id)
        forcedFileIds.remove(item.id)
        item.children?.forEach(deselect)
    }

    nonisolated private func buildParentMap(items: [FileItem], parentId: UUID? = nil, into map: inout [UUID: UUID]) {
        for item in items {
            if let parentId = parentId {
                map[item.id] = parentId
            }
            if let children = item.children {
                buildParentMap(items: children, parentId: item.id, into: &map)
            }
        }
    }

    func isSelected(_ id: UUID) -> Bool {
        return selectedFileIds.contains(id)
    }

    private var isSelectingDest: Bool = false

    func selectSource() {
        guard !isCopying else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if let source = sourcePath {
            panel.directoryURL = source
        }
        if panel.runModal() == .OK {
            self.sourcePath = panel.url
            scan()
        }
    }

    func selectDest() {
        guard !isSelectingDest, !isCopying else { return }
        isSelectingDest = true

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if let dest = destPath {
            panel.directoryURL = dest
        }

        if panel.runModal() == .OK {
            self.destPath = panel.url
            scan()
        }

        // Reset flag after a short delay to prevent bounce
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.isSelectingDest = false
        }
    }

    /// Handles a folder dropped on a header button or a pane.
    func acceptDrop(_ providers: [NSItemProvider], isSource: Bool) -> Bool {
        guard !isCopying, let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, error in
            DispatchQueue.main.async {
                guard !self.isCopying else { return }
                var isDir: ObjCBool = false
                guard let url = url, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                    self.alertMessage = error.map { "Could not read the dropped item: \($0.localizedDescription)" }
                        ?? "Please drop a folder."
                    return
                }
                if isSource {
                    self.sourcePath = url
                } else {
                    self.destPath = url
                }
                self.scan()
            }
        }
        return true
    }

    private func invalidateScan() {
        scanGeneration += 1
        scannedSource = nil
        scannedDest = nil
        isScanning = false
        sourceFiles = []
        comparisonResults = [:]
        destFileOverrides = [:]
        selectedFileIds = []
        forcedFileIds = []
        parentMap = [:]
        sourceFilesCount = 0
        destFilesCount = 0
        addCount = 0
        updateCount = 0
        scanErrorLog = []
        errorLog = []
    }

    func scan() {
        guard let source = sourcePath, let dest = destPath else { return }
        if isCopying {
            needsRescan = true
            return
        }
        if let message = SyncLogic.overlapMessage(source: source, dest: dest) {
            invalidateScan()
            alertMessage = message
            return
        }

        UserDefaults.standard.set(source.path, forKey: "lastSourcePath")
        UserDefaults.standard.set(dest.path, forKey: "lastDestPath")

        scanGeneration += 1
        let generation = scanGeneration
        // Snapshot settings on the main thread; the background work never reads them.
        let includeHidden = settings.copyHiddenFiles
        let rule = settings.overwriteRule
        let compareByHash = settings.compareByHash
        let recursive = settings.recursiveScan

        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let sourceScan = FileScanner.scan(root: source, includeHidden: includeHidden)
            let destScan = FileScanner.scan(root: dest, includeHidden: includeHidden)
            let caseSensitive = (try? dest.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                .volumeSupportsCaseSensitiveNames ?? false
            let comparison = SyncLogic.compareTree(items: sourceScan.items, destRoot: dest, rule: rule,
                                                   compareByHash: compareByHash, recursive: recursive,
                                                   destIsCaseSensitive: caseSensitive)
            let selected = SyncLogic.smartSelection(items: sourceScan.items, results: comparison.results)
            var parents: [UUID: UUID] = [:]
            self.buildParentMap(items: sourceScan.items, into: &parents)
            let sourceCount = self.countFiles(sourceScan.items)
            let destCount = self.countFiles(destScan.items)
            let add = comparison.results.values.filter { $0 == .add }.count
            let update = comparison.results.values.filter { $0 == .update }.count
            let errors = sourceScan.errors + destScan.errors + comparison.errors

            DispatchQueue.main.async {
                // A newer scan or a folder change has superseded this one.
                guard generation == self.scanGeneration else { return }
                self.sourceFiles = sourceScan.items
                self.comparisonResults = comparison.results
                self.destFileOverrides = [:]
                self.selectedFileIds = selected
                self.forcedFileIds = []
                self.parentMap = parents
                self.sourceFilesCount = sourceCount
                self.destFilesCount = destCount
                self.addCount = add
                self.updateCount = update
                self.scanErrorLog = errors
                self.errorLog = errors
                self.scannedSource = source
                self.scannedDest = dest
                self.isScanning = false
                errors.forEach { Logger.shared.error("Scan: \($0.message) \($0.fileURL?.path ?? "")") }
            }
        }
    }

    nonisolated private func countFiles(_ items: [FileItem]) -> Int {
        items.reduce(0) { $0 + 1 + countFiles($1.children ?? []) }
    }

    func startCopy() {
        guard canStartCopy, let sourceRoot = scannedSource, let destRoot = scannedDest else { return }
        if let message = SyncLogic.overlapMessage(source: sourceRoot, dest: destRoot) {
            alertMessage = message
            return
        }

        // Snapshot everything the copy uses, so changes during the copy cannot alter it.
        let preserveAttributes = settings.preserveAttributes
        let rule = settings.overwriteRule
        let compareByHash = settings.compareByHash
        let copyList = getCopyList(items: sourceFiles)
        let forced = forcedFileIds
        let total = Double(copyList.count)
        let totalBytes = copyList.reduce(Int64(0)) { $0 + $1.size }
        let startTime = Date()

        isCopying = true
        progress = 0.0
        transferSpeed = 0.0
        timeRemaining = 0.0
        errorLog = scanErrorLog

        DispatchQueue.global(qos: .userInitiated).async {
            var copied = 0, failed = 0, skipped = 0
            var processedBytes: Int64 = 0

            func record(_ message: String, _ item: FileItem) {
                Logger.shared.error("\(message): \(item.url.path)")
                let entry = ErrorLogItem(date: Date(), message: message, fileURL: item.url)
                DispatchQueue.main.async { self.errorLog.append(entry) }
            }

            for (index, item) in copyList.enumerated() {
                DispatchQueue.main.async { self.currentFile = item.name }

                let destItemURL = SyncLogic.destURL(for: item, destRoot: destRoot)
                let result = DateComparator.compare(source: item, destPath: destItemURL, rule: rule, compareByHash: compareByHash)
                var finalStatus = result.status

                if result.status == .error {
                    failed += 1
                    record(result.message ?? "Cannot compare", item)
                } else if item.isDirectory {
                    if result.status == .add {
                        do {
                            try FileManager.default.createDirectory(at: destItemURL, withIntermediateDirectories: true, attributes: nil)
                            finalStatus = .done
                        } catch {
                            failed += 1
                            finalStatus = .error
                            record("Failed to create folder: \(error.localizedDescription)", item)
                        }
                    }
                } else if !SyncLogic.shouldCopy(status: result.status, forced: forced.contains(item.id)) {
                    skipped += 1
                } else {
                    do {
                        let datesApplied = try CopyManager.copy(source: item.url, dest: destItemURL, kind: item.kind,
                                                                preserveAttributes: preserveAttributes)
                        copied += 1
                        finalStatus = .done
                        if !datesApplied {
                            record("Copied, but file dates could not be set", item)
                        }
                    } catch {
                        failed += 1
                        finalStatus = .error
                        record("Failed to copy: \(error.localizedDescription)", item)
                    }
                }

                processedBytes += item.size
                let fraction = Double(index + 1) / total
                let bytesDone = processedBytes
                let elapsed = Date().timeIntervalSince(startTime)
                let status = finalStatus
                let compared = result.status

                DispatchQueue.main.async {
                    self.comparisonResults[item.id] = status
                    if status == .done {
                        if compared == .add {
                            self.addCount = max(0, self.addCount - 1)
                            self.destFilesCount += 1
                        }
                        if compared == .update { self.updateCount = max(0, self.updateCount - 1) }
                        // Without preserved attributes the copy is dated "now"; reflect that in the UI.
                        if !preserveAttributes && !item.isDirectory {
                            self.destFileOverrides[item.id] = FileItem(url: destItemURL, isDirectory: false,
                                                                       modificationDate: Date(), size: item.size)
                        }
                    }
                    self.progress = fraction
                    if elapsed > 0.5 {
                        let bytesPerSec = Double(bytesDone) / elapsed
                        self.transferSpeed = bytesPerSec / 1024 / 1024 // MB/s
                        if bytesPerSec > 0 {
                            self.timeRemaining = Double(totalBytes - bytesDone) / bytesPerSec
                        }
                    }
                }
            }

            // Writing into a folder changes its date, so folder dates are restored after all children.
            if preserveAttributes {
                for item in copyList where item.isDirectory {
                    let destItemURL = SyncLogic.destURL(for: item, destRoot: destRoot)
                    guard (try? FileScanner.kind(at: destItemURL)) == .directory else { continue }
                    do {
                        try CopyManager.copyAttributes(source: item.url, dest: destItemURL)
                    } catch {
                        record("Could not restore folder dates: \(error.localizedDescription)", item)
                    }
                }
            }

            DispatchQueue.main.async {
                self.isCopying = false
                self.currentFile = "Done"
                self.transferSpeed = 0.0
                self.timeRemaining = 0.0
                var summary = "Copy finished: \(copied) copied, \(failed) failed, \(skipped) skipped."
                if failed > 0 { summary += " See the issue log for details." }
                self.alertMessage = summary
                if self.needsRescan {
                    self.needsRescan = false
                    self.scan()
                }
            }
        }
    }

    /// Selected items in tree order (folders before their contents).
    private func getCopyList(items: [FileItem]) -> [FileItem] {
        var list: [FileItem] = []
        for item in items where selectedFileIds.contains(item.id) {
            list.append(item)
            if let children = item.children {
                list.append(contentsOf: getCopyList(items: children))
            }
        }
        return list
    }
}
