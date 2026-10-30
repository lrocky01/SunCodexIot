#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sdk="$root/.toolchains/esp-idf-v5.5.6"
if [[ ! -e "$sdk" ]]; then
    mkdir -p "$root/.toolchains"
    git clone --depth 1 --branch v5.5.6 --recursive --shallow-submodules \
        https://github.com/espressif/esp-idf.git "$sdk"
fi
if [[ "$(git -C "$sdk" rev-parse HEAD)" != 880a203ae603d08a94d06aa01e0d6761958e5e9e ]]; then
    echo "Existing SDK has a different revision; leaving it unchanged." >&2
    exit 1
fi
cd "$sdk"
./install.sh esp32
