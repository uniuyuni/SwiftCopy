import Foundation

// Test driver for the logic layer (top-level code, so the file must be main.swift). Built and run by tests/run_tests.sh.
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("SwiftCopyTests-\(UUID().uuidString)").resolvingSymlinksInPath()
var failures = 0
var passes = 0

func check(_ condition: Bool, _ name: String) {
    if condition { passes += 1 } else { failures += 1; print("FAIL: \(name)") }
}

func write(_ url: URL, _ text: String, date: Date? = nil) {
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.write(to: url, atomically: false, encoding: .utf8)
    if let date { try! fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
}

func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

func dir(_ name: String) -> URL {
    let url = base.appendingPathComponent(name)
    try! fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func find(_ items: [FileItem], _ rel: String) -> FileItem? {
    for item in items {
        if item.relativePath == rel { return item }
        if let found = find(item.children ?? [], rel) { return found }
    }
    return nil
}

func compareAll(_ src: URL, _ dst: URL, rule: OverwriteRule = .ifNewer, hash: Bool = false,
                recursive: Bool = true, caseSensitive: Bool = true) -> ([FileItem], SyncLogic.Comparison) {
    let scan = FileScanner.scan(root: src, includeHidden: false)
    return (scan.items, SyncLogic.compareTree(items: scan.items, destRoot: dst, rule: rule, compareByHash: hash,
                                              recursive: recursive, destIsCaseSensitive: caseSensitive))
}

// 1. Overlapping folders are detected (same, nested either way, via symlink alias).
do {
    let a = dir("overlap/a"), inner = dir("overlap/a/inner"), other = dir("overlap/b")
    let alias = base.appendingPathComponent("overlap/alias")
    try! fm.createSymbolicLink(at: alias, withDestinationURL: a)
    check(SyncLogic.overlapMessage(source: a, dest: a) != nil, "same folder refused")
    check(SyncLogic.overlapMessage(source: a, dest: inner) != nil, "dest inside source refused")
    check(SyncLogic.overlapMessage(source: inner, dest: a) != nil, "source inside dest refused")
    check(SyncLogic.overlapMessage(source: alias, dest: a) != nil, "symlink alias of same folder refused")
    check(SyncLogic.overlapMessage(source: a, dest: other) == nil, "separate folders allowed")
    check(SyncLogic.overlapMessage(source: dir("overlap/ab"), dest: a) == nil, "name-prefix sibling allowed")
}

// 2. Copying an item onto itself never deletes it.
do {
    let f = dir("same").appendingPathComponent("a.txt")
    write(f, "keep")
    check((try? CopyManager.copy(source: f, dest: f, kind: .file)) == nil, "copy onto itself throws")
    check(read(f) == "keep", "file survives copy onto itself")
}

// 3. File vs folder: compared as error, copy refused, folder contents kept.
do {
    let src = dir("mismatch/src"), dst = dir("mismatch/dst")
    write(src.appendingPathComponent("x"), "file")
    write(dst.appendingPathComponent("x/important.txt"), "keep me")
    let (items, cmp) = compareAll(src, dst, rule: .always)
    check(cmp.results[items[0].id] == .error && !cmp.errors.isEmpty, "type mismatch compared as error")
    check((try? CopyManager.copy(source: src.appendingPathComponent("x"), dest: dst.appendingPathComponent("x"), kind: .file)) == nil,
          "type mismatch copy throws")
    check(read(dst.appendingPathComponent("x/important.txt")) == "keep me", "destination folder kept on mismatch")
}

// 4. A failed copy leaves the existing destination untouched.
do {
    let src = dir("fail/src").appendingPathComponent("f"), dst = dir("fail/dst").appendingPathComponent("f")
    write(src, "new"); write(dst, "old precious")
    chmod(src.path, 0o000)
    check((try? CopyManager.copy(source: src, dest: dst, kind: .file)) == nil, "unreadable source throws")
    chmod(src.path, 0o644)
    check(read(dst) == "old precious", "destination kept after failed copy")
    let leftovers = try! fm.contentsOfDirectory(atPath: dst.deletingLastPathComponent().path)
    check(leftovers == ["f"], "no temporary files left behind")
}

// 5. Overwrite replaces content and applies dates.
do {
    let old = Date(timeIntervalSinceNow: -10_000)
    let src = dir("over/src").appendingPathComponent("f"), dst = dir("over/dst").appendingPathComponent("f")
    write(src, "new", date: old); write(dst, "older")
    check((try? CopyManager.copy(source: src, dest: dst, kind: .file, preserveAttributes: true)) == true, "overwrite succeeds")
    let mtime = try! fm.attributesOfItem(atPath: dst.path)[.modificationDate] as! Date
    check(read(dst) == "new" && abs(mtime.timeIntervalSince(old)) < 1, "content replaced, date preserved")
    try! CopyManager.copy(source: src, dest: dst, kind: .file, preserveAttributes: false)
    let now = try! fm.attributesOfItem(atPath: dst.path)[.modificationDate] as! Date
    check(abs(now.timeIntervalSinceNow) < 60, "date set to now when not preserving")
}

// 6. Destination paths come from the scanned relative path (no string replacement, no symlink following).
do {
    let src = dir("paths/data"), dst = dir("paths/out")
    write(src.appendingPathComponent("database/x"), "x")
    let outside = base.appendingPathComponent("paths/outside.txt")
    write(outside, "o")
    try! fm.createSymbolicLink(at: src.appendingPathComponent("link"), withDestinationURL: outside)
    let items = FileScanner.scan(root: src, includeHidden: false).items
    let x = find(items, "database/x")!
    check(SyncLogic.destURL(for: x, destRoot: dst).path == dst.appendingPathComponent("database/x").path,
          "path containing the source name maps correctly")
    let link = find(items, "link")!
    check(link.kind == .symlink && link.children == nil, "symlink scanned as link")
    let linkDest = SyncLogic.destURL(for: link, destRoot: dst)
    check(linkDest.path == dst.appendingPathComponent("link").path, "symlink maps inside destination")
    try! CopyManager.copy(source: link.url, dest: linkDest, kind: .symlink)
    check((try? fm.destinationOfSymbolicLink(atPath: linkDest.path)) == outside.path, "symlink copied as link")
    try! fm.removeItem(at: linkDest)
    try! fm.createSymbolicLink(atPath: linkDest.path, withDestinationPath: "/nonexistent/old")
    check((try? CopyManager.copy(source: link.url, dest: linkDest, kind: .symlink)) == true
          && (try? fm.destinationOfSymbolicLink(atPath: linkDest.path)) == outside.path, "existing (broken) symlink replaced")
}

// 7. Unreadable folders are reported, shown as errors and never treated as empty.
do {
    let src = dir("scan/src"), dst = dir("scan/dst")
    write(src.appendingPathComponent("locked/a"), "a")
    write(src.appendingPathComponent("ok"), "b")
    try! fm.createDirectory(at: dst.appendingPathComponent("locked"), withIntermediateDirectories: true)
    chmod(src.appendingPathComponent("locked").path, 0o000)
    let scan = FileScanner.scan(root: src, includeHidden: false)
    let locked = find(scan.items, "locked")!
    check(locked.scanError != nil && !scan.errors.isEmpty, "unreadable folder reported")
    let cmp = SyncLogic.compareTree(items: scan.items, destRoot: dst, rule: .ifNewer, compareByHash: false,
                                    recursive: true, destIsCaseSensitive: true)
    check(cmp.results[locked.id] == .error, "unreadable folder compared as error")
    chmod(src.appendingPathComponent("locked").path, 0o755)
    check(FileScanner.scan(root: base.appendingPathComponent("missing"), includeHidden: false).errors.count == 1,
          "missing root reported")
}

// 8. Checksum mode: folders skip, identical files skip, changed files update, failures are errors.
do {
    let src = dir("hash/src"), dst = dir("hash/dst")
    write(src.appendingPathComponent("sub/same"), "abc"); write(dst.appendingPathComponent("sub/same"), "abc")
    write(src.appendingPathComponent("sub/diff"), "abc"); write(dst.appendingPathComponent("sub/diff"), "xyz")
    write(src.appendingPathComponent("sub/locked"), "abc"); write(dst.appendingPathComponent("sub/locked"), "abc")
    chmod(dst.appendingPathComponent("sub/locked").path, 0o000)
    let (items, cmp) = compareAll(src, dst, hash: true)
    check(cmp.results[find(items, "sub/same")!.id] == .skip, "identical file skipped by hash")
    check(cmp.results[find(items, "sub/diff")!.id] == .update, "changed same-size file updated by hash")
    check(cmp.results[find(items, "sub/locked")!.id] == .error, "hash failure is an error, not an update")
    check(cmp.results[find(items, "sub")!.id] == .update, "folder marked update only because a child changed")
    chmod(dst.appendingPathComponent("sub/locked").path, 0o644)
    let (items2, cmp2) = compareAll(dir("hash/src2"), dst, hash: true)
    check(items2.isEmpty && cmp2.results.isEmpty, "empty source compares to nothing")
    write(base.appendingPathComponent("hash/src3/sub/same"), "abc")
    let (items3, cmp3) = compareAll(base.appendingPathComponent("hash/src3"), dst, hash: true)
    check(cmp3.results[find(items3, "sub")!.id] == .skip, "unchanged folder skipped in hash mode")
}

// 9. Selection: smart selection picks only needed items; folders never force; errors never copy.
do {
    let old = Date(timeIntervalSinceNow: -10_000), new = Date()
    let src = dir("sel/src"), dst = dir("sel/dst")
    write(src.appendingPathComponent("f/newer-in-src"), "a", date: new); write(dst.appendingPathComponent("f/newer-in-src"), "b", date: old)
    write(src.appendingPathComponent("f/newer-in-dst"), "a", date: old); write(dst.appendingPathComponent("f/newer-in-dst"), "b", date: new)
    write(src.appendingPathComponent("f/only-src"), "a")
    let (items, cmp) = compareAll(src, dst)
    let folder = find(items, "f")!
    let selected = SyncLogic.smartSelection(items: folder.children!, results: cmp.results)
    check(selected.contains(find(items, "f/newer-in-src")!.id) && selected.contains(find(items, "f/only-src")!.id),
          "needed files selected")
    check(!selected.contains(find(items, "f/newer-in-dst")!.id), "newer destination file not selected by folder tick")
    check(SyncLogic.smartSelection(items: items, results: cmp.results).contains(folder.id), "ancestor folder selected")
    check(SyncLogic.shouldCopy(status: .skip, forced: true) && !SyncLogic.shouldCopy(status: .skip, forced: false),
          "skip copied only when forced")
    check(!SyncLogic.shouldCopy(status: .error, forced: true), "errors never copied, even when forced")
    let (neverItems, neverCmp) = compareAll(src, dst, rule: .never)
    check(neverCmp.results[find(neverItems, "f/newer-in-src")!.id] == .skip, "never rule skips existing files")
    check(neverCmp.results[find(neverItems, "f/only-src")!.id] == .add, "never rule still adds new files")
}

// 10. Case collisions are errors on a case-insensitive destination only.
do {
    let src = base.appendingPathComponent("case/src"), dst = dir("case/dst")
    write(src.appendingPathComponent("A.txt"), "1")
    let lower = src.appendingPathComponent("a.txt")
    write(lower, "2")
    let isCaseSensitive = fm.fileExists(atPath: lower.path) && read(src.appendingPathComponent("A.txt")) == "1"
    if isCaseSensitive {
        let (items, cmp) = compareAll(src, dst, caseSensitive: false)
        check(items.allSatisfy { cmp.results[$0.id] == .error }, "case collision is an error")
        let (items2, cmp2) = compareAll(src, dst, caseSensitive: true)
        check(items2.allSatisfy { cmp2.results[$0.id] == .add }, "no collision on case-sensitive destination")
    } else {
        // The temp volume is case-insensitive, so two such names cannot exist; check the grouping directly.
        let a = FileItem(url: src.appendingPathComponent("A.txt"), isDirectory: false)
        let b = FileItem(url: src.appendingPathComponent("a.txt"), isDirectory: false)
        let cmp = SyncLogic.compareTree(items: [a, b], destRoot: dst, rule: .ifNewer, compareByHash: false,
                                        recursive: true, destIsCaseSensitive: false)
        check(cmp.results[a.id] == .error && cmp.results[b.id] == .error, "case collision is an error")
    }
}

// 11. Packages are one unit: scanned without children, copied and replaced whole.
do {
    let src = dir("pkg/src"), dst = dir("pkg/dst")
    write(src.appendingPathComponent("My.app/Contents/Info.plist"), "plist")
    write(src.appendingPathComponent("My.app/Contents/.hidden"), "h")
    let items = FileScanner.scan(root: src, includeHidden: false).items
    let app = items[0]
    check(app.kind == .package && app.children == nil && app.size == 6, "package scanned as one item")
    let appDest = SyncLogic.destURL(for: app, destRoot: dst)
    try! CopyManager.copy(source: app.url, dest: appDest, kind: .package)
    check(read(appDest.appendingPathComponent("Contents/.hidden")) == "h", "package copied whole, hidden files included")
    write(src.appendingPathComponent("My.app/Contents/Info.plist"), "plist v2", date: Date(timeIntervalSinceNow: 100))
    write(appDest.appendingPathComponent("Contents/stale"), "old")
    let app2 = FileScanner.scan(root: src, includeHidden: false).items[0]
    check(DateComparator.compare(source: app2, destPath: appDest).status == .update, "changed package detected")
    try! CopyManager.copy(source: app2.url, dest: appDest, kind: .package)
    check(read(appDest.appendingPathComponent("Contents/Info.plist")) == "plist v2"
          && !fm.fileExists(atPath: appDest.appendingPathComponent("Contents/stale").path), "package replaced whole")
}

// 12. Recursive scan off: only top-level files are compared.
do {
    let src = dir("rec/src"), dst = dir("rec/dst")
    write(src.appendingPathComponent("top"), "t")
    write(src.appendingPathComponent("sub/deep"), "d")
    let (items, cmp) = compareAll(src, dst, recursive: false)
    check(cmp.results[find(items, "top")!.id] == .add, "top-level file compared")
    check(cmp.results[find(items, "sub")!.id] == nil && cmp.results[find(items, "sub/deep")!.id] == nil,
          "folders and nested files not compared")
}

try? fm.removeItem(at: base)
print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
