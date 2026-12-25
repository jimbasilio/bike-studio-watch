#!/usr/bin/env bash
set -euo pipefail

# Captures every Bike Studio Watch screen in the watchOS Simulator using the DEBUG-only
# `-demoScreen <name>` launch argument (compiled out of Release builds).
#
#   49mm Apple Watch Ultra -> docs/images/<screen>.png        (linked from README.md)
#   41mm Apple Watch       -> docs/images/41mm/<screen>.png   (compact-screen layout check)
#
# Simulators: reuses the newest available Ultra (49mm) and 41mm watchOS simulators. When one
# is missing, a temporary simulator (Apple Watch Ultra 2 (49mm) / Apple Watch Series 9 (41mm))
# is created on the newest installed watchOS runtime and always deleted on exit.
#
# Usage: ./scripts/capture-screenshots.sh
#        ./scripts/capture-screenshots.sh --app-store
#
# --app-store captures only the App Store listing images: 49mm JPEGs (no transparency) in
# docs/images/app-store/, staged with a generic bike name instead of another product's.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR_49="$REPO_ROOT/docs/images"
OUT_DIR_41="$REPO_ROOT/docs/images/41mm"
DERIVED_DATA="${TMPDIR:-/tmp}/BikeStudioWatch-Screenshots"
APP_PATH="$DERIVED_DATA/Build/Products/Debug-watchsimulator/BikeStudioWatch.app"

ULTRA_TYPE_ID="com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Ultra-2-49mm"
ULTRA_TEMP_NAME="Apple Watch Ultra 2 (49mm) - BikeStudioWatch screenshots"
COMPACT_TYPE_ID="com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-9-41mm"
COMPACT_TEMP_NAME="Apple Watch Series 9 (41mm) - BikeStudioWatch screenshots"

# Every screen staged by BikeStudioWatchApp.applyDemoScreenIfRequested().
SCREENS=(searching ready picker timeout metrics disconnected controls end summary)
IMAGE_TYPE=png
IMAGE_EXT=png
DEMO_ARGS=()

APP_STORE=false
case "${1:-}" in
  "") ;;
  --app-store)
    APP_STORE=true
    OUT_DIR_49="$REPO_ROOT/docs/images/app-store"
    SCREENS=(metrics ready controls summary)
    IMAGE_TYPE=jpeg
    IMAGE_EXT=jpg
    DEMO_ARGS=(-demoBikeName "Indoor Bike")
    ;;
  *)
    echo "Usage: $0 [--app-store]" >&2
    exit 2
    ;;
esac

# Seconds to let SwiftUI settle (the `end` dialog appears ~0.6s after launch).
SETTLE_SECONDS=3

CREATED_SIMS=()
BOOTED_SIMS=()
SIM_UDID=""

cleanup() {
  local udid
  if ((${#BOOTED_SIMS[@]} > 0)); then
    for udid in "${BOOTED_SIMS[@]}"; do
      xcrun simctl status_bar "$udid" clear >/dev/null 2>&1 || true
      xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    done
  fi
  if ((${#CREATED_SIMS[@]} > 0)); then
    for udid in "${CREATED_SIMS[@]}"; do
      echo "Deleting temporary simulator $udid"
      xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
      xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    done
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# Prints the UDID of the available watchOS simulator whose name matches the regex in $1,
# preferring the newest runtime. Prints nothing when there is no match.
find_sim() {
  xcrun simctl list devices available -j | python3 -c '
import json, re, sys
pattern = re.compile(sys.argv[1])
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"watchOS-(\d+(?:-\d+)*)$", runtime)
    if not match:
        continue
    version = tuple(int(part) for part in match.group(1).split("-"))
    for device in devices:
        if device.get("isAvailable") and pattern.search(device.get("name", "")):
            key = (version, device["name"])
            if best is None or key > best[0]:
                best = (key, device["udid"])
if best:
    print(best[1])
' "$1"
}

# Prints the identifier of the newest installed, available watchOS runtime.
newest_watchos_runtime() {
  xcrun simctl list runtimes available -j | python3 -c '
import json, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if r.get("platform") == "watchOS" and r.get("isAvailable")]
if runtimes:
    runtimes.sort(key=lambda r: tuple(int(part) for part in r["version"].split(".")))
    print(runtimes[-1]["identifier"])
'
}

# Prints the state ("Booted", "Shutdown", ...) of simulator $1.
sim_state() {
  xcrun simctl list devices -j | python3 -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for device in devices:
        if device["udid"] == sys.argv[1]:
            print(device["state"])
' "$1"
}

# Sets SIM_UDID to an existing simulator matching regex $1, or creates a temporary one named
# $3 of device type $2 on the newest watchOS runtime. Runs in the main shell (not inside
# $(...)) so CREATED_SIMS reaches the EXIT trap.
resolve_sim() {
  local pattern="$1" type_id="$2" temp_name="$3" runtime
  SIM_UDID="$(find_sim "$pattern")"
  if [[ -n "$SIM_UDID" ]]; then
    return
  fi
  runtime="$(newest_watchos_runtime)"
  if [[ -z "$runtime" ]]; then
    echo "ERROR: No watchOS simulator runtime installed. Run: xcodebuild -downloadPlatform watchOS" >&2
    exit 1
  fi
  echo "Creating temporary simulator '$temp_name' on $runtime..."
  SIM_UDID="$(xcrun simctl create "$temp_name" "$type_id" "$runtime")"
  CREATED_SIMS+=("$SIM_UDID")
}

# Boots simulator $1 if needed, installs the app, and captures every screen into $2.
capture_device() {
  local udid="$1" out_dir="$2" screen
  mkdir -p "$out_dir"

  if [[ "$(sim_state "$udid")" != "Booted" ]]; then
    xcrun simctl boot "$udid"
    BOOTED_SIMS+=("$udid")
  fi
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl status_bar "$udid" override --time "9:41" --batteryState charged --batteryLevel 100 >/dev/null 2>&1 || true
  xcrun simctl install "$udid" "$APP_PATH"

  # Warm-up: SpringBoard/WatchKit on a freshly booted sim can ignore the first launch, which
  # would leave the first real capture showing the watch face.
  echo "  Warm-up launch..."
  xcrun simctl launch --terminate-running-process "$udid" "$BUNDLE_ID" -demoScreen searching >/dev/null
  sleep "$SETTLE_SECONDS"
  xcrun simctl terminate "$udid" "$BUNDLE_ID" >/dev/null 2>&1 || true
  sleep 1

  for screen in "${SCREENS[@]}"; do
    echo "  Capturing $screen..."
    xcrun simctl terminate "$udid" "$BUNDLE_ID" >/dev/null 2>&1 || true
    sleep 0.5
    xcrun simctl launch --terminate-running-process "$udid" "$BUNDLE_ID" -demoScreen "$screen" ${DEMO_ARGS[@]+"${DEMO_ARGS[@]}"} >/dev/null
    sleep "$SETTLE_SECONDS"
    xcrun simctl io "$udid" screenshot --type="$IMAGE_TYPE" "$out_dir/$screen.$IMAGE_EXT" >/dev/null 2>&1
  done
  xcrun simctl terminate "$udid" "$BUNDLE_ID" >/dev/null 2>&1 || true
}

echo "Building Debug watchOS Simulator app..."
xcodebuild \
  -project "$REPO_ROOT/BikeStudioWatch.xcodeproj" \
  -scheme BikeStudioWatch \
  -configuration Debug \
  -destination "generic/platform=watchOS Simulator" \
  -derivedDataPath "$DERIVED_DATA" \
  -quiet \
  CODE_SIGNING_ALLOWED=NO \
  build

if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app not found at $APP_PATH" >&2
  exit 1
fi

# Read the bundle ID from the build, so a PRODUCT_BUNDLE_IDENTIFIER override in Local.xcconfig works.
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_PATH/Info.plist")"

resolve_sim "Ultra.*49mm" "$ULTRA_TYPE_ID" "$ULTRA_TEMP_NAME"
echo "49mm Ultra simulator: $SIM_UDID"
capture_device "$SIM_UDID" "$OUT_DIR_49"

if [[ "$APP_STORE" == true ]]; then
  echo "Saved ${#SCREENS[@]} App Store screenshots to docs/images/app-store/"
  exit 0
fi

resolve_sim "41mm" "$COMPACT_TYPE_ID" "$COMPACT_TEMP_NAME"
echo "41mm simulator: $SIM_UDID"
capture_device "$SIM_UDID" "$OUT_DIR_41"

echo "Saved ${#SCREENS[@]} screenshots per size:"
for screen in "${SCREENS[@]}"; do
  echo "  docs/images/$screen.png  docs/images/41mm/$screen.png"
done
