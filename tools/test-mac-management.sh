#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/host-test/mac-management"
mkdir -p "$out"
cp "$root/tools/mac-stickc-bridge/tests/rotating_log.swift" "$out/main.swift"
xcrun swiftc -warnings-as-errors "$root/tools/mac-stickc-bridge/RotatingLog.swift" "$out/main.swift" -o "$out/test_rotating_log"
"$out/test_rotating_log"
