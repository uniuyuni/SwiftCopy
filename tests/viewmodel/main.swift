import Foundation
import SwiftUI
// Headless check of MainViewModel scan/copy flow. Built and run by tests/run_tests.sh.
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("vm-\(UUID().uuidString)").resolvingSymlinksInPath()
func w(_ u: URL, _ s: String, _ d: Date? = nil) { try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try! s.write(to: u, atomically: false, encoding: .utf8); if let d { try! fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) } }
func r(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
var fails = 0; func check(_ c: Bool, _ n: String) { print(c ? "ok  " : "FAIL", n); if !c { fails += 1 } }
func spin(_ cond: () -> Bool) { let end = Date().addingTimeInterval(20); while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
let src = base.appendingPathComponent("src"), dst = base.appendingPathComponent("dst")
let old = Date(timeIntervalSinceNow: -10000), now = Date()
w(src.appendingPathComponent("new.txt"), "new")
w(src.appendingPathComponent("keep.txt"), "src old", old); w(dst.appendingPathComponent("keep.txt"), "dst newer", now)
w(src.appendingPathComponent("x"), "file"); w(dst.appendingPathComponent("x/important.txt"), "keep me")
w(src.appendingPathComponent("sub/deep.txt"), "deep")
let settings = AppSettings(); settings.overwriteRule = .ifNewer; settings.recursiveScan = true; settings.compareByHash = false; settings.preserveAttributes = true; settings.copyHiddenFiles = false
let vm = MainViewModel(settings: settings, launchSource: src, launchDest: dst)
spin { !vm.isScanning && vm.canStartCopy }
check(vm.canStartCopy, "scan finished, copy enabled")
let ids = Dictionary(uniqueKeysWithValues: vm.flatFiles.map { ($0.file.name, $0.file.id) })
check(vm.isSelected(ids["new.txt"]!) && vm.isSelected(ids["sub"]!), "needed items selected")
check(!vm.isSelected(ids["keep.txt"]!) && !vm.isSelected(ids["x"]!), "newer-dst and mismatch not selected")
check(vm.errorCount == 1 && vm.errorLog.count == 1, "mismatch reported (count \(vm.errorCount), log \(vm.errorLog.count))")
// force-tick the mismatch file: must still not destroy the folder
vm.toggleSelection(for: vm.flatFiles.first { $0.file.name == "x" }!.file)
vm.startCopy(); spin { !vm.isCopying && vm.alertMessage != nil }
print("   summary:", vm.alertMessage ?? "nil")
check(r(dst.appendingPathComponent("new.txt")) == "new" && r(dst.appendingPathComponent("sub/deep.txt")) == "deep", "files copied")
check(r(dst.appendingPathComponent("keep.txt")) == "dst newer", "newer destination kept")
check(r(dst.appendingPathComponent("x/important.txt")) == "keep me", "folder not replaced by forced file")
check(vm.alertMessage?.contains("2 copied, 1 failed") == true, "summary counts")
vm.alertMessage = nil
// stale list after source change
vm.sourcePath = base.appendingPathComponent("other")
check(!vm.canStartCopy && vm.sourceFiles.isEmpty, "source change clears list and disables copy")
// overlap
vm.sourcePath = src; vm.destPath = src.appendingPathComponent("sub"); vm.scan()
check(vm.alertMessage != nil && vm.sourceFiles.isEmpty && !vm.canStartCopy, "overlap refused")
// stale scans: two scans in a row, only latest applies
vm.alertMessage = nil; vm.destPath = dst; vm.scan(); vm.scan(); spin { !vm.isScanning && vm.canStartCopy }
let selOK = vm.selectedFileIds.isSubset(of: Set(vm.flatFiles.map { $0.file.id } + vm.sourceFiles.flatMap { $0.children ?? [] }.map { $0.id }))
check(selOK, "selection belongs to current scan")
try? fm.removeItem(at: base)
print(fails == 0 ? "ALL OK" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
