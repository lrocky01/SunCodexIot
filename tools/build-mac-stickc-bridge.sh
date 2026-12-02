#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="${1:-$root/mac/SunCodexIot.app}"
if [[ -d "$out" ]]; then out="$(cd "$out" && pwd -P)"; fi
if /bin/ps -axo comm= | /usr/bin/awk -v target="$out/Contents/MacOS/StickCBridge" '$0 == target {found=1} END {exit !found}'; then
    echo "Quit StickC Bridge before replacing its executable/signature." >&2
    exit 1
fi
mkdir -p "$out/Contents/MacOS"
cp "$root/tools/mac-stickc-bridge/Info.plist" "$out/Contents/Info.plist"
mkdir -p "$out/Contents/Resources"
cp "$root/tools/mac-stickc-bridge/Resources/AppIcon.icns" "$out/Contents/Resources/"
xcrun swiftc -O -warnings-as-errors -target "$(uname -m)-apple-macosx14.2" -framework AppKit -framework CoreBluetooth -framework CoreAudio -framework ApplicationServices -framework IOBluetooth -framework ServiceManagement \
 "$root/tools/mac-stickc-bridge/RotatingLog.swift" "$root/tools/mac-stickc-bridge/LaunchAtLogin.swift" \
 "$root/tools/mac-input-trace/TraceBuffer.swift" "$root/tools/mac-stickc-bridge/InputDiagnostics.swift" \
 "$root/tools/mac-stickc-bridge/PTTCore.swift" "$root/tools/mac-stickc-bridge/AudioRoute.swift" "$root/tools/mac-stickc-bridge/HFPWarmup.swift" \
 "$root/tools/mac-stickc-bridge/BrandArt.swift" "$root/tools/mac-stickc-bridge/ControlPanel.swift" \
 "$root/tools/mac-stickc-bridge/NativeHold.swift" "$root/tools/mac-stickc-bridge/main.swift" \
 "$root/tools/mac-stickc-bridge/ControllerCore.swift" "$root/tools/mac-stickc-bridge/CompletionCatalog.swift" \
 "$root/tools/mac-stickc-bridge/NativeActions.swift" \
 "$root/tools/mac-stickc-bridge/CodexTelemetryCore.swift" "$root/tools/mac-stickc-bridge/CodexTelemetry.swift" \
 "$root/tools/mac-stickc-bridge/LifecycleCore.swift" "$root/tools/mac-stickc-bridge/LifecycleReader.swift" \
 "$root/tools/mac-stickc-bridge/DesktopTarget.swift" \
 "$root/tools/mac-stickc-bridge/ChatTitleCatalog.swift" "$root/tools/mac-stickc-bridge/ScreenTitle.swift" \
 -o "$out/Contents/MacOS/StickCBridge"
codesign --force --sign - --identifier local.suncodexiot.stickc-bridge "$out"
codesign --verify --deep --strict "$out"
echo "Built $out (not launched; no keys or audio changes)."
