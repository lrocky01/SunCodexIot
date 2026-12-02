#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/host-test/reconnect"
mkdir -p "$out"
# Exercise the actual production connection methods with fake radio/UI adapters.
# This binary never imports CoreBluetooth/IOBluetooth or connects to real devices.
python3 - "$root" "$out" <<'PY'
from pathlib import Path
import re
import sys
root, out = map(Path, sys.argv[1:])
source = (root / 'tools/mac-stickc-bridge/main.swift').read_text()
names = 'openHFPThenBLE|stopHFPWarmup|updateHFPService|retryConnection|invalidateBLE|resumeBluetooth|centralManagerDidUpdateState|scan|connect|centralManager|disconnected'
methods = re.findall(r'^    func (?:' + names + r')\b.*?^    }', source, re.M | re.S)
assert len(methods) == 14, 'Production connection method set changed; review adapter coverage'
fixture = (root / 'tools/mac-stickc-bridge/tests/reconnect.swift').read_text()
assert fixture.count('// PRODUCTION_CONNECTION_METHODS') == 1
binding = re.search(r'^    var deviceBindingConfigured: Bool \{.*?^    }', source, re.M | re.S)
assert binding and fixture.count('// PRODUCTION_BINDING_CHECK') == 1
fixture = fixture.replace('// PRODUCTION_BINDING_CHECK', binding.group())
(out / 'main.swift').write_text(fixture.replace('// PRODUCTION_CONNECTION_METHODS', '\n'.join(methods)))
PY
xcrun swiftc -warnings-as-errors "$out/main.swift" -o "$out/test_reconnect"
"$out/test_reconnect"
