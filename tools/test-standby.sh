#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project="$root/firmware/hfp-ble-probe"
out="$project/build/host-test"
mkdir -p "$out"
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I "$project/main" \
  "$project/main/standby_core.c" "$project/tests/test_standby.c" -o "$out/test_standby"
"$out/test_standby"
