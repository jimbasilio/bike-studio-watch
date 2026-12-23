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

SRC="$REPO_ROOT/BikeStudioWatch"
TESTS="$REPO_ROOT/BikeStudioWatchTests"

run_suite "FTMSParserTests" \
  "$TESTS/FTMSParserTests.swift" \
  "$SRC/FTMSParser.swift"

run_suite "RideAutoStateEngineTests" \
  "$TESTS/RideAutoStateEngineTests.swift" \
  "$SRC/FTMSParser.swift" \
  "$SRC/RideAutoStateEngine.swift"

run_suite "LiveTelemetryTests" \
  "$TESTS/LiveTelemetryTests.swift" \
  "$SRC/FTMSParser.swift" \
  "$SRC/LiveTelemetry.swift"

run_suite "BikeIdentityTests" \
  "$TESTS/BikeIdentityTests.swift" \
  "$SRC/BikeIdentity.swift"

run_suite "SelfCancelledLinksTests" \
  "$TESTS/SelfCancelledLinksTests.swift" \
  "$SRC/SelfCancelledLinks.swift"

run_suite "EffortEstimatorTests" \
  "$TESTS/EffortEstimatorTests.swift" \
  "$SRC/EffortEstimator.swift"

run_suite "RideFormattingTests" \
  "$TESTS/RideFormattingTests.swift" \
  "$SRC/RideFormatting.swift"

echo "==> All test suites passed"
