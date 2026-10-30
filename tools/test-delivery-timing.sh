#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/firmware/hfp-ble-probe/build/host-test"
mkdir -p "$out"
/usr/bin/python3 -m unittest discover -s "$root/tools/tests" -p 'test_*timing.py'
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
    -I "$root/firmware/hfp-ble-probe/main" \
    "$root/firmware/hfp-ble-probe/main/input_tx_core.c" \
    "$root/tools/tests/notify-queue-contract.c" -o "$out/notify_queue_contract"
"$out/notify_queue_contract"
