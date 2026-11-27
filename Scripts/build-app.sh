#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
output_root="${1:-$repo_root/.build/app-bundle}"
app_path="$output_root/SnapMark.app"

if [[ ! -f "$repo_root/Resources/AppIcon.icns" ]]; then
    swift "$repo_root/Scripts/generate-icon.swift" "$repo_root/Resources/AppIcon.icns" >&2
fi

swift build --package-path "$repo_root" --configuration release --jobs 4 >&2
binary_dir="$(swift build --package-path "$repo_root" --configuration release --show-bin-path 2>/dev/null | tail -n 1)"

rm -rf "$app_path"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
ditto "$repo_root/Packaging/Info.plist" "$app_path/Contents/Info.plist"
ditto "$repo_root/Resources/AppIcon.icns" "$app_path/Contents/Resources/AppIcon.icns"
ditto "$binary_dir/SnapMark" "$app_path/Contents/MacOS/SnapMark"
chmod 755 "$app_path/Contents/MacOS/SnapMark"
codesign --force --sign - "$app_path" >&2
codesign --verify --deep --strict "$app_path" >&2
echo "$app_path"
