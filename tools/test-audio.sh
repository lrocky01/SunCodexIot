#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project="$root/firmware/hfp-ble-probe"
mkdir -p "$project/build/host-test"
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined \
    -I "$project/main" "$project/main/audio_core.c" \
    "$project/tests/test_audio_core.c" -o "$project/build/host-test/test_audio"
"$project/build/host-test/test_audio"
