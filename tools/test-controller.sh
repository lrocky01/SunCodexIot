#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
p="$root/firmware/hfp-ble-probe"
mkdir -p "$p/build/host-test"
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I "$p/main" \
 "$p/main/controller_core.c" "$p/tests/test_controller.c" -o "$p/build/host-test/test_controller"
"$p/build/host-test/test_controller"
