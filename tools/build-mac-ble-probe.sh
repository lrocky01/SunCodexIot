#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/mac"
mkdir -p "$out"
xcrun swiftc -O -target "$(uname -m)-apple-macosx13.0" -framework CoreBluetooth \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
    -Xlinker "$root/tools/mac-ble-probe/Info.plist" \
    "$root/tools/mac-ble-probe/main.swift" -o "$out/mac-ble-probe"
echo "Built $out/mac-ble-probe (not started; no Bluetooth scan)."
