#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/mac"
mkdir -p "$out"
xcrun swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macosx13.0" -framework CoreBluetooth \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
    -Xlinker "$root/tools/mac-ble-probe/Info.plist" \
    "$root/tools/mac-power-probe/main.swift" -o "$out/mac-power-probe"
echo "Built $out/mac-power-probe (read-only; not started)."
