#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/mac"
if pgrep -x mac-input-trace >/dev/null; then
    echo "Stop the passive trace before replacing its executable." >&2
    exit 1
fi
mkdir -p "$out"
xcrun swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macosx13.0" -framework CoreBluetooth \
 -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
 -Xlinker "$root/tools/mac-input-trace/Info.plist" \
 "$root/tools/mac-input-trace/TraceBuffer.swift" "$root/tools/mac-input-trace/main.swift" -o "$out/mac-input-trace"
echo "Built $out/mac-input-trace (not launched)."
