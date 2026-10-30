#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sdk="${IDF_PATH:-$root/.toolchains/esp-idf-v5.5.6}"
if [[ ! -f "$sdk/export.sh" ]]; then
    echo "ESP-IDF v5.5.6 is missing. Run: bash tools/setup-sdk.sh" >&2
    exit 1
fi
actual="$(git -C "$sdk" rev-parse HEAD)"
if [[ "$actual" != 880a203ae603d08a94d06aa01e0d6761958e5e9e ]]; then
    echo "Expected ESP-IDF v5.5.6 (880a203...), found $actual in $sdk" >&2
    exit 1
fi
# All PATH changes stay inside this process; no shell startup files are edited.
set +u
source "$sdk/export.sh"
set -u
if [[ "${1:-}" == esptool ]]; then
    shift
    exec python -m esptool "$@"
fi
cd "$root/firmware/hfp-ble-probe"
exec idf.py "$@"
