#!/bin/bash
# Builds and runs the tests: the logic layer (tests/main.swift) and a headless
# view-model scan/copy check (tests/viewmodel/main.swift). Usage: tests/run_tests.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
SOURCES=("$ROOT"/SwiftCopy/Logic/*.swift "$ROOT"/SwiftCopy/Models/*.swift)

swiftc -O -o "$OUT/logic_tests" "${SOURCES[@]}" "$ROOT/tests/main.swift"
swiftc -o "$OUT/viewmodel_tests" "${SOURCES[@]}" "$ROOT/SwiftCopy/ViewModels/MainViewModel.swift" \
    "$ROOT/tests/viewmodel/main.swift"

"$OUT/logic_tests"
# The view model saves folders to UserDefaults; keep those writes in the temp folder.
CFFIXED_USER_HOME="$OUT" "$OUT/viewmodel_tests"
