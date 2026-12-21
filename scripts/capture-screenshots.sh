#!/usr/bin/env bash
set -euo pipefail

# Captures up-to-date watchOS Simulator screenshots of every Bike Studio Watch screen
# into docs/images/ using the #if DEBUG -demoScreen launch argument.
#
# Usage: ./scripts/capture-screenshots.sh

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$REPO_ROOT/docs/images"
BUNDLE_ID="io.github.jimbasilio.bikestudiowatch"
DERIVED_DATA="${TMPDIR:-/tmp}/BikeStudioWatch-Screenshots"

mkdir -p "$OUT_DIR"

# Pick the newest Apple Watch Ultra simulator available (fallback to any available Apple Watch).
SIM_UDID="$(
  xcrun simctl list devices available -j | python3 -c '
import json, sys
data = json.load(sys.stdin)["devices"]
candidates = []
for runtime, devs in data.items():
    if "watchOS" not in runtime:
        continue
    for d in devs:
        if d.get("isAvailable"):
            name = d.get("name", "")
            rank = (0 if "Ultra" in name else 1, runtime, name)
            candidates.append((rank, d["udid"], name))
if not candidates:
    sys.exit(1)
candidates.sort(key=lambda x: (x[0][0], x[0][1]), reverse=False)
# Prefer highest runtime among Ultra watches
ultras = [c for c in candidates if c[0][0] == 0]
pool = ultras if ultras else candidates
pool.sort(key=lambda x: (x[0][1], x[0][2]), reverse=True)
print(pool[0][1])
'
)" || {
  echo "ERROR: No available watchOS simulator found. Run: xcodebuild -downloadPlatform watchOS" >&2
  exit 1
}

echo "Using watchOS simulator: $SIM_UDID"

echo "Building Debug watchOS Simulator app..."
xcodebuild \
  -project "$REPO_ROOT/BikeStudioWatch.xcodeproj" \
  -scheme BikeStudioWatch \
  -destination "id=$SIM_UDID" \
  -configuration Debug \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  build >/dev/null

APP_PATH="$DERIVED_DATA/Build/Products/Debug-watchsimulator/BikeStudioWatch.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app not found at $APP_PATH" >&2
  exit 1
fi

xcrun simctl boot "$SIM_UDID" 2>/dev/null || true
xcrun simctl bootstatus "$SIM_UDID" -b

# Set clean status bar time (9:41)
xcrun simctl status_bar "$SIM_UDID" override --time "9:41" --batteryState charged --batteryLevel 100 2>/dev/null || true

xcrun simctl install "$SIM_UDID" "$APP_PATH"

SCREENS=(searching ready metrics controls summary)
for screen in "${SCREENS[@]}"; do
  echo "Capturing $screen..."
  xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
  sleep 0.4
  xcrun simctl launch --terminate-running-process "$SIM_UDID" "$BUNDLE_ID" -demoScreen "$screen" >/dev/null
  sleep 2.2
  xcrun simctl io "$SIM_UDID" screenshot --type=png "$OUT_DIR/$screen.png" >/dev/null
done

xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl status_bar "$SIM_UDID" clear 2>/dev/null || true
xcrun simctl shutdown "$SIM_UDID" 2>/dev/null || true

echo "Saved screenshots to $OUT_DIR:"
ls -lh "$OUT_DIR"/*.png
