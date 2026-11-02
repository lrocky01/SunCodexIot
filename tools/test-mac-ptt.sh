#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/host-test"
mkdir -p "$out"
xcrun swiftc -warnings-as-errors "$root/tools/mac-input-trace/TraceBuffer.swift" "$root/tools/mac-stickc-bridge/InputDiagnostics.swift" \
 "$root/tools/mac-stickc-bridge/tests/input_diagnostics.swift" "$root/tools/mac-stickc-bridge/PTTCore.swift" \
 "$root/tools/mac-stickc-bridge/ControllerCore.swift" "$root/tools/mac-stickc-bridge/CompletionCatalog.swift" \
 "$root/tools/mac-stickc-bridge/CodexTelemetryCore.swift" \
 "$root/tools/mac-stickc-bridge/LifecycleCore.swift" "$root/tools/mac-stickc-bridge/LifecycleReader.swift" \
 "$root/tools/mac-stickc-bridge/tests/lifecycle.swift" \
 "$root/tools/mac-stickc-bridge/ChatTitleCatalog.swift" "$root/tools/mac-stickc-bridge/ScreenTitle.swift" \
 "$root/tools/mac-stickc-bridge/tests/screen_title.swift" \
 "$root/tools/mac-stickc-bridge/tests/telemetry.swift" \
 "$root/tools/mac-stickc-bridge/tests/controller.swift" "$root/tools/mac-stickc-bridge/tests/main.swift" -o "$out/test_mac_ptt"
"$out/test_mac_ptt"
bash "$root/tools/test-mac-reconnect.sh"
