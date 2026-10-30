#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project="$root/firmware/hfp-ble-probe"
out="$project/build/host-test"
mkdir -p "$out"
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
    -I "$project/main" "$project/main/display_render.c" "$project/main/telemetry_core.c" "$project/main/power_core.c" \
    "$project/tests/test_display.c" -o "$out/test_display"
"$out/test_display" "$out"
