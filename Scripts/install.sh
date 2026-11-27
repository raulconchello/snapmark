#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
install_root="${SNAPMARK_INSTALL_DIR:-/Applications}"
if [[ ! -w "$install_root" ]]; then
    install_root="$HOME/Applications"
    mkdir -p "$install_root"
fi
destination="$install_root/SnapMark.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
build_root="$(mktemp -d)"
backup_root="$(mktemp -d)"
previous_app="$backup_root/SnapMark.app"
replaced=false
complete=false

cleanup() {
    local status=$?
    trap - EXIT
    if [[ "$complete" != true && "$replaced" == true ]]; then
        if [[ -e "$destination" ]]; then
            mv "$destination" "$backup_root/Failed SnapMark.app"
        fi
        if [[ -e "$previous_app" ]]; then
            mv "$previous_app" "$destination"
            "$lsregister" -f "$destination" >/dev/null 2>&1 || true
            open -n "$destination" || true
        fi
    fi
    rm -rf "$build_root" "$backup_root"
    exit "$status"
}
trap cleanup EXIT

built_app="$("$repo_root/Scripts/build-app.sh" "$build_root")"
pkill -x SnapMark >/dev/null 2>&1 || true
if [[ -e "$destination" ]]; then
    mv "$destination" "$previous_app"
fi
replaced=true
ditto "$built_app" "$destination"
codesign --verify --deep --strict "$destination"
"$lsregister" -f "$destination" >/dev/null
open -n "$destination"
complete=true
echo "$destination"
