#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/host-test"
mkdir -p "$out"
python3 -m unittest discover -s "$root/tools/tests" -p test_input_trace.py
xcrun swiftc -warnings-as-errors "$root/tools/mac-input-trace/test-runloop.swift" -o "$out/test_runloop"
"$out/test_runloop"
xcrun swiftc -warnings-as-errors "$root/tools/mac-input-trace/TraceBuffer.swift" "$root/tools/mac-input-trace/test-buffer.swift" -o "$out/test_trace_buffer"
"$out/test_trace_buffer"
bash "$root/tools/build-mac-input-trace.sh"
"$root/firmware/hfp-ble-probe/build/mac/mac-input-trace" --help
