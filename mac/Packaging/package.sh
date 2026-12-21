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
binary="$binary_dir/MacBridgeApp"
app="$binary_dir/MagicBridge.app"
staging="$(mktemp -d "$binary_dir/.magicbridge-package.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/MagicBridge.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$bundle/Contents/Frameworks"
install -m 644 "$package_root/Packaging/MagicBridge.icns" "$bundle/Contents/Resources/MagicBridgeLauncher.icns"
install -m 644 "$package_root/Packaging/Info.plist" "$bundle/Contents/Info.plist"
if [[ "${MAGICBRIDGE_UNIVERSAL:-0}" == 1 ]]; then
    for arch in arm64 x86_64; do
        triple="$arch-apple-macosx14.0"
        swift build --package-path "$package_root" --configuration "$configuration" --triple "$triple" --product MacBridgeApp
        slice_dir="$(swift build --package-path "$package_root" --configuration "$configuration" --triple "$triple" --show-bin-path)"
        cp "$slice_dir/MacBridgeApp" "$staging/$arch"
    done
    binary="$staging/MacBridgeApp"
    lipo -create "$staging/arm64" "$staging/x86_64" -output "$binary"
fi
install -m 755 "$binary" "$bundle/Contents/MacOS/MacBridgeApp"
ditto "$binary_dir/Sparkle.framework" "$bundle/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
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
