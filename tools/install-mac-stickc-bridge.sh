#!/usr/bin/env bash
# Install only the signed app. Does not launch it, alter login items, or grant TCC.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_app="${1:-$root/mac/SunCodexIot.app}"
target_dir="$HOME/Applications"
target_app="$target_dir/SunCodexIot.app"
[[ -d "$source_app" && -x "$source_app/Contents/MacOS/StickCBridge" ]] || {
    echo "Build StickC Bridge before installing." >&2; exit 1;
}
identifier="$(/usr/libexec/PlistBuddy -c Print:CFBundleIdentifier "$source_app/Contents/Info.plist")"
[[ "$identifier" == "local.suncodexiot.stickc-bridge" ]] || {
    echo "Unexpected app identifier; refusing installation." >&2; exit 1;
}
version="$(/usr/libexec/PlistBuddy -c Print:CFBundleShortVersionString "$source_app/Contents/Info.plist")"
expected="$(/usr/libexec/PlistBuddy -c Print:CFBundleShortVersionString "$root/tools/mac-stickc-bridge/Info.plist")"
[[ "$version" == "$expected" ]] || {
    echo "App version differs from source; build the current version before installing." >&2; exit 1;
}
/usr/bin/codesign --verify --deep --strict "$source_app"
if /bin/ps -axo comm= | /usr/bin/awk '/\/Contents\/MacOS\/StickCBridge$/ {found=1} END {exit !found}'; then
    echo "Quit the running StickC Bridge before installing. No files changed." >&2; exit 1
fi
mkdir -p "$target_dir"
stage="$(mktemp -d "$target_dir/.stickc-install.XXXXXX")"
/usr/bin/ditto "$source_app" "$stage/SunCodexIot.app"
/usr/bin/codesign --verify --deep --strict "$stage/SunCodexIot.app"
backup_dir="$root/backups/mac-management-installs/$(/bin/date +%Y%m%d-%H%M%S)-$(/usr/bin/uuidgen)"
# Migrate the former visible app name without retaining two launchable copies.
# Both original bundles remain recoverable if this is an upgrade from an old path.
for app_name in "SunCodexIot.app" "SunCdoexiot.app" "StickC Bridge.app"; do
    previous_app="$target_dir/$app_name"
    if [[ -e "$previous_app" || -L "$previous_app" ]]; then
        mkdir -p "$backup_dir"; chmod 700 "$backup_dir"
        mv "$previous_app" "$backup_dir/$app_name"
    fi
done
if ! mv "$stage/SunCodexIot.app" "$target_app"; then
    for app_name in "SunCodexIot.app" "SunCdoexiot.app" "StickC Bridge.app"; do
        if [[ -d "$backup_dir/$app_name" && ! -e "$target_dir/$app_name" ]]; then
            mv "$backup_dir/$app_name" "$target_dir/$app_name"
        fi
    done
    echo "Install failed; staged files retained at $stage" >&2; exit 1
fi
rmdir "$stage"
echo "Installed $target_app (not launched; login items and permissions unchanged)."
