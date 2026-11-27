#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="${1:-$project_dir/dist}"
build_dir="${KUYRUK_BUILD_DIR:-$project_dir/.build}"
mkdir -p "$output_dir" "$build_dir"
args=(--package-path "$project_dir" --scratch-path "$build_dir" -c release)
if [[ -n "${KUYRUK_SWIFTPM_CACHE:-}" ]]; then args+=(--cache-path "$KUYRUK_SWIFTPM_CACHE"); fi
if [[ "${KUYRUK_NESTED_BUILD:-0}" == 1 ]]; then args+=(--disable-sandbox -debug-info-format none); fi
swift build "${args[@]}"
bin_dir="$(swift build "${args[@]}" --show-bin-path)"
app="$output_dir/Kuyruk.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin_dir/Kuyruk" "$app/Contents/MacOS/Kuyruk"
install -m 644 "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
swift "$project_dir/scripts/draw-icon.swift" "$project_dir/Resources/KuyrukTail.png" "$app/Contents/Resources/KuyrukTail.icns"
install -m 644 "$project_dir/Resources/KuyrukTail.png" "$app/Contents/Resources/KuyrukTail.png"
install -m 644 "$project_dir/Resources/update.py" "$app/Contents/Resources/update.py"
ditto --norsrc --noextattr "$project_dir/Resources/KuyrukPlugins" "$app/Contents/Resources/KuyrukPlugins"
/usr/bin/codesign --force --sign - --identifier com.aserdargun.Sira "$app"
/usr/bin/codesign --verify --strict "$app"
echo "$app"
