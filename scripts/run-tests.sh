#!/usr/bin/env bash
set -euo pipefail

# Compiles and runs standalone Foundation unit tests on macOS without requiring
# a booted watchOS Simulator or Apple Developer signing certificates.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPDIR_RUN="$(mktemp -d "${TMPDIR:-/tmp}/bikestudiowatch-tests.XXXXXX")"
trap 'rm -rf "$TMPDIR_RUN"' EXIT

run_suite() {
  local name="$1"
  local test_file="$2"
  shift 2
  local suite_dir="$TMPDIR_RUN/$name"
  mkdir -p "$suite_dir"
  cp "$test_file" "$suite_dir/main.swift"
  echo "==> Compiling $name..."
  swiftc -Onone "$@" "$suite_dir/main.swift" -o "$suite_dir/$name"
  echo "==> Running $name..."
  "$suite_dir/$name"
}

run_suite "FTMSParserTests" \
  "$REPO_ROOT/BikeStudioWatchTests/FTMSParserTests.swift" \
  "$REPO_ROOT/BikeStudioWatch/FTMSParser.swift"

if [[ -f "$REPO_ROOT/BikeStudioWatchTests/RideAutoStateEngineTests.swift" ]]; then
  run_suite "RideAutoStateEngineTests" \
    "$REPO_ROOT/BikeStudioWatchTests/RideAutoStateEngineTests.swift" \
    "$REPO_ROOT/BikeStudioWatch/FTMSParser.swift" \
    "$REPO_ROOT/BikeStudioWatch/RideAutoStateEngine.swift"
else
  echo "NOTE: RideAutoStateEngineTests.swift not present on this branch (skipping)"
fi
