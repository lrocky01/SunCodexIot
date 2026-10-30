#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
p="$root/firmware/hfp-ble-probe"
mkdir -p "$p/build/host-test"
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I "$p/main" \
 "$p/main/input_tx_core.c" "$p/tests/test_input_tx.c" -o "$p/build/host-test/test_input_tx"
"$p/build/host-test/test_input_tx" "$@"
