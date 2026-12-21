# MagicBridge

![MagicBridge connects Android and Mac over local Wi-Fi. The Mac Overview and Android Transfer screens are shown.](assets/social/github-banner.png)

MagicBridge is a native companion for Android and Mac. Send files in either direction, browse phone photos, share text and notification previews, and control what’s playing on your phone from your Mac over the same Wi-Fi network.

[Mac Overview](assets/screenshots/mac-overview.png) · [Music](assets/screenshots/mac-music.png) · [Files](assets/screenshots/mac-files.png) · [Android Transfer](assets/screenshots/android-transfer.png) · [Android Settings](assets/screenshots/android-settings.png)

## Run the apps

**Mac** (macOS 14 or later, Swift 6)

```sh
cd mac
swift test
swift run MacBridgeApp
```

For a Finder-launchable app, run `bash mac/Packaging/package.sh` from the project root. The script builds and ad-hoc signs `MagicBridge.app` in the Swift build directory.

**Android** (Android 12 or later, JDK 17, Gradle and Android SDK 36)

```sh
cd android
gradle testDebugUnitTest assembleDebug
```

The Android debug APK is built at `android/app/build/outputs/apk/debug/app-debug.apk`.

## Pair and share

1. Open MagicBridge on both devices on the same trusted Wi-Fi network.
2. On Android, grant photo access and notification access in onboarding, then tap **Continue**. On Android 14 and later, selected-photo access satisfies the photo requirement.
3. Select **Pair your phone** on the Mac, then **Scan Mac QR code** on Android. If scanning is unavailable, copy the setup code from the Mac and paste it into **Enter setup code** on Android. Refresh the code on the Mac if it expires.
4. Send files up to 18 MB in either direction. Android uploads land in `Downloads/MacBridge` on the Mac. To send from the Mac, open **Files → Send files to phone** and choose or drop files while the phone is connected. The phone saves them to `Downloads/MagicBridge`. Text sent from Android goes to the Mac clipboard.
5. On Android, open **Settings** and enable **Phone files** to browse accessible public folders and see up to 150 photos. Enable **Notification previews** to share eligible notifications with the paired Mac.

Update both apps and pair again if you used an earlier build. If the Mac’s network address changes, use a fresh pairing code. Open MagicBridge on Android once after pairing or restarting the phone. The connection stays active when you switch apps. Use **Pause connection** in **Settings** or the connection notification to pause it. Choose **Reconnect** in **Transfer** or reopen MagicBridge to reconnect.

## Preview scope

The live apps use HTTP with short-lived, single-use setup codes and a per-pairing credential. The live transport is unencrypted and intended for trusted local networks.

The Swift and Kotlin core packages also contain prototypes for pinned TLS, resumable transfer, Finder integration, mirroring, remote input and notification actions. Those modules are covered by core tests. The live preview currently supports the sharing flows above.

## Project layout

- `mac/` contains the SwiftUI app and Swift core.
- `android/` contains the Compose app and Kotlin core.
- `protocol/v1/` holds the shared protocol prototype and test vectors.
- `docs/phase0-validation.md` contains the original platform validation and design notes.
