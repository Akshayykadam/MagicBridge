#!/bin/bash
set -euo pipefail

if [[ $# != 1 || -e "$1" ]]; then
    echo "Usage: bash scripts/package-release.sh <new-output-directory>" >&2
    exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
output="$1"
staging="$(mktemp -d "${output}.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$root/mac/.build/out/Products/Release/MagicBridge.app"
unsigned="$root/android/app/build/outputs/apk/release/app-release-unsigned.apk"
plist="$app/Contents/Info.plist"
sparkle="$root/mac/.build/artifacts/sparkle/Sparkle/bin"
signing="${MAGICBRIDGE_SIGNING_DIR:-$HOME/Library/Application Support/MagicBridge Release Signing}"
build_tools="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}/build-tools/${ANDROID_BUILD_TOOLS_VERSION:-36.0.0}"
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }

version="$(read_plist CFBundleShortVersionString)"
mac_build="$(read_plist CFBundleVersion)"
identifier="$(read_plist CFBundleIdentifier)"
deployment_target="$(read_plist LSMinimumSystemVersion)"
feed="$(read_plist SUFeedURL)"
badging="$("$build_tools/aapt2" dump badging "$unsigned")"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$mac_build" =~ ^[0-9]+$ ||
      "$badging" != *"name='com.macbridge'"* || "$badging" != *"versionName='$version'"* ||
      "$feed" != "https://github.com/Akshayykadam/MagicBridge/releases/latest/download/appcast.xml" ]]; then
    echo "Build both apps for the same stable MagicBridge release before packaging." >&2
    exit 1
fi

if [[ "$("$sparkle/generate_keys" --account "$identifier" -p)" != "$(read_plist SUPublicEDKey)" ]]; then
    echo "The Sparkle key in your Keychain does not match the app's public key." >&2
    exit 1
fi

codesign --verify --deep --strict "$app"
architectures=" $(lipo -archs "$app/Contents/MacOS/MacBridgeApp") "
if [[ "$architectures" != *" arm64 "* || "$architectures" != *" x86_64 "* ]]; then
    echo "Build a universal Mac app for release." >&2
    exit 1
fi
export MAGICBRIDGE_KEY_PASSWORD
MAGICBRIDGE_KEY_PASSWORD="$(security find-generic-password -a magicbridge -s com.macbridge.android-release-signing -w)"
"$build_tools/apksigner" sign --ks "$signing/android-release.p12" --ks-key-alias magicbridge \
    --ks-pass env:MAGICBRIDGE_KEY_PASSWORD --lineage "$signing/android.lineage" --rotation-min-sdk-version 28 \
    --v1-signing-enabled false --v2-signing-enabled false --v3-signing-enabled true --v4-signing-enabled false \
    --out "$staging/MagicBridge-android.apk" "$unsigned"
unset MAGICBRIDGE_KEY_PASSWORD
"$build_tools/apksigner" verify "$staging/MagicBridge-android.apk"

zip="$staging/MagicBridge-macos.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
signature="$("$sparkle/sign_update" --account "$identifier" -p "$zip")"
"$sparkle/sign_update" --account "$identifier" --verify "$zip" "$signature"
length="$(stat -f %z "$zip")"
repository="https://github.com/Akshayykadam/MagicBridge"
cat > "$staging/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>MagicBridge updates</title>
    <link>$feed</link>
    <sparkle:bundleIdentifier>$identifier</sparkle:bundleIdentifier>
    <item>
      <title>MagicBridge $version</title>
      <link>$repository/releases/tag/v$version</link>
      <sparkle:version>$mac_build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$deployment_target</sparkle:minimumSystemVersion>
      <enclosure url="$repository/releases/download/v$version/MagicBridge-macos.zip"
                 sparkle:edSignature="$signature" length="$length" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML
"$sparkle/sign_update" --account "$identifier" "$staging/appcast.xml"
"$sparkle/sign_update" --account "$identifier" --verify "$staging/appcast.xml"

(
    cd "$staging"
    shasum -a 256 MagicBridge-android.apk MagicBridge-macos.zip appcast.xml > SHA256SUMS.txt
)
mv "$staging" "$output"
trap - EXIT
printf 'Release v%s is ready in %s\n' "$version" "$output"
