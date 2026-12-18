#!/bin/bash
set -euo pipefail

package_root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="${1:-release}"
case "$configuration" in
    debug|release) ;;
    *) echo "Usage: bash mac/Packaging/package.sh [debug|release]" >&2; exit 2 ;;
esac

swift build --package-path "$package_root" --configuration "$configuration" --product MacBridgeApp
binary_dir="$(swift build --package-path "$package_root" --configuration "$configuration" --show-bin-path)"
app="$binary_dir/MagicBridge.app"
staging="$(mktemp -d "$binary_dir/.magicbridge-package.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/MagicBridge.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 644 "$package_root/Packaging/MagicBridge.icns" "$bundle/Contents/Resources/MagicBridgeLauncher.icns"
install -m 644 "$package_root/Packaging/Info.plist" "$bundle/Contents/Info.plist"
install -m 755 "$binary_dir/MacBridgeApp" "$bundle/Contents/MacOS/MacBridgeApp"
codesign --force --sign - "$bundle"
if [[ -e "$app" ]]; then
    mv "$app" "$staging/previous.app"
fi
if ! mv "$bundle" "$app"; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$app"
    fi
    exit 1
fi
echo "$app"
