#!/bin/bash
# Use a disposable simulator. No account, real purchase or paired device needed.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-$PWD/work/iphone-review}"
device="${2:-iPhone-17-Pro-Max}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
runtime="$(xcrun simctl list runtimes -j | python3 -c 'import json,sys
available = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS ")]
# FB22237318 breaks StoreKitTest on iOS 26.3 through 26.5 (SKInternalErrorDomain 3).
# Prefer iOS 27 or the last unaffected runtime shipped with the macOS 26 runner.
available = [r for r in available if not r["version"].startswith(("26.3", "26.4", "26.5"))]
if not available:
    sys.exit("Install an iOS 26.2 or iOS 27 simulator runtime for StoreKitTest.")
print(max(available, key=lambda r: tuple(map(int,r["version"].split("."))))["identifier"])')"
echo "Using $runtime for StoreKit and review"
id="$(xcrun simctl create SwarmbellReview "com.apple.CoreSimulator.SimDeviceType.$device" "$runtime")"
cleanup() {
  if [[ -n "${build_pid:-}" ]]; then kill "$build_pid" 2>/dev/null || true; fi
  xcrun simctl shutdown "$id" || true
  xcrun simctl delete "$id" || true
}
trap cleanup EXIT
(cd apps/ios && xcodegen generate)
build_args=(-project apps/ios/Swarmbell.xcodeproj -scheme Swarmbell
  -destination "platform=iOS Simulator,id=$id" -derivedDataPath "$out/build"
  -parallel-testing-enabled NO -jobs 2 COMPILER_INDEX_STORE_ENABLE=NO)
# Release the compiler's memory before booting a fresh phone on the CI runner.
if ! xcodebuild build-for-testing "${build_args[@]}" >"$out/build.log" 2>&1; then
  grep -E 'error:|failed' "$out/build.log" | tail -25 || true
  tail -15 "$out/build.log"
  exit 1
fi
echo "Built Swarmbell and the hosted tests"
xcrun simctl bootstatus "$id" -b
xcrun simctl spawn "$id" launchctl setenv SWARMBELL_REVIEW_SCREENSHOTS 1
xcrun simctl status_bar "$id" override --time '9:41' --dataNetwork wifi --wifiBars 3 \
  --cellularBars 4 --batteryState charged --batteryLevel 100
mkdir -p "$out/screens"
xcodebuild test-without-building "${build_args[@]}" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 360 \
  >"$out/test.log" 2>&1 &
build_pid=$!
count=0
last_report=$SECONDS
while kill -0 "$build_pid" 2>/dev/null; do
  if (( SECONDS - last_report >= 45 )); then
    echo "Simulator check has captured $count screens"
    tail -3 "$out/test.log" | cut -c1-240
    last_report=$SECONDS
  fi
  if [[ -z "${folder:-}" || ! -d "$folder" ]]; then
    folder="$(xcrun simctl get_app_container "$id" dev.andeplane.AgentBeacon data 2>/dev/null || true)"
  fi
  if [[ -n "$folder" && -f "$folder/Documents/swarmbell-capture" ]]; then
    marker="$folder/Documents/swarmbell-capture"
    screen="$(cat "$marker")"
    [[ "$screen" =~ ^0[1-6]-[a-zA-Z-]+$ ]]
    xcrun simctl io "$id" screenshot "$out/screens/$screen.png"
    rm "$marker"
    count=$((count+1))
  fi
  sleep 1
done
result=0
wait "$build_pid" || result=$?
unset build_pid
grep -E 'error:|failed|passed|skipped|TEST ' "$out/test.log" | tail -25 || true
if [[ "$result" != 0 || "$count" != 6 ]]; then
  tail -40 "$out/test.log"
  exit 1
fi
