#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
p="$root/firmware/hfp-ble-probe"
mkdir -p "$p/build/host-test"
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I "$p/main" "$p/main/ptt_core.c" "$p/tests/test_ptt.c" -o "$p/build/host-test/test_ptt"
"$p/build/host-test/test_ptt"
