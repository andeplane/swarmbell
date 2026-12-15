#!/bin/bash
# Render Swarmbell's real dashboard without linking any session provider,
# network service, app preferences or history database. Requires macOS and Swift 6.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || ( $# -eq 2 && "${2}" != --dark-all ) ]]; then
  echo "Usage: scripts/capture-statistics.sh OUTPUT_DIRECTORY [--dark-all]" >&2
  exit 2
fi

repo="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/swarmbell-dashboard.XXXXXXXX")"
trap 'rm -f "$tmp/main.swift" "$tmp/capture"; rmdir "$tmp"' EXIT
mkdir -p "$1"
# Compile the original view sources with a read-only fixture instead of the
# live AppModel. The models are already in this module, so no import is needed.
{
  cat "$repo"/Sources/SwarmbellCore/{Models,AnalyticsModels}.swift
  sed '/^import SwarmbellCore$/d' "$repo"/Sources/SwarmbellApp/{DashboardCharts,DashboardView}.swift
  cat "$repo/scripts/StatisticsFixture.swift"
} > "$tmp/main.swift"
swiftc -swift-version 6 "$tmp/main.swift" -o "$tmp/capture"
TZ=Europe/Oslo "$tmp/capture" "$@"
