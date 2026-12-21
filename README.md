<div align="center">

![MagicBridge — Your Android phone, right from your Mac. Shows the Mac Overview and Android Transfer screens over local Wi-Fi.](assets/social/github-banner.png)

# MagicBridge

**A native Android ↔ Mac companion over local Wi-Fi — no cloud, no accounts, no cables.**

Send files in both directions, browse phone photos and folders, copy text to your Mac clipboard, preview notifications, check battery status, and control phone playback directly from macOS.


<p>
  <a href="https://github.com/Akshayykadam/MagicBridge/releases/latest/download/MagicBridge-macos.zip"><img src="assets/download-macos.png" width="210" alt="Download MagicBridge for macOS (ZIP)" /></a>
  <a href="https://github.com/Akshayykadam/MagicBridge/releases/latest/download/MagicBridge-android.apk"><img src="assets/download-android.png" width="210" alt="Download MagicBridge for Android (APK)" /></a>
</p>

<p>
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white" />
  <img alt="Android 12 or later" src="https://img.shields.io/badge/Android-12%2B-3DDC84?style=flat-square&logo=android&logoColor=white" />
  <img alt="Swift 6 and SwiftUI" src="https://img.shields.io/badge/Swift_6-SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="Kotlin and Jetpack Compose" src="https://img.shields.io/badge/Kotlin-Jetpack_Compose-7F52FF?style=flat-square&logo=kotlin&logoColor=white" />
  <img alt="Local Wi-Fi" src="https://img.shields.io/badge/Local_Wi--Fi-No_Cloud-2563EB?style=flat-square" />
</p>

**[Features](#features) · [Screenshots](#screenshots) · [Quick Start](#quick-start) · [Pair & Share](#pair-and-share) · [Status & Roadmap](#status--roadmap) · [Project Structure](#project-structure)**

</div>

---

## Why MagicBridge?

Built specifically as a lightweight, native bridge between Android and macOS:

- **Native on both platforms** — SwiftUI on macOS and Jetpack Compose on Android, with no Electron wrapper or browser tab required.
- **Direct local Wi-Fi** — Devices talk directly on your LAN without uploading files to third-party servers.
- **Fast setup** — Pair once with a short-lived QR code (or paste a setup code if scanning isn’t available).
- **Privacy-aware opt-ins** — Phone file browsing and notification previews stay off until you explicitly toggle them on in Android settings.

## Features

| Feature | What works right now |
| --- | --- |
| **Two-way file transfer** | Send files up to **18 MB** either way. Android → Mac saves to `Downloads/MacBridge`; Mac → Android (via picker or drag-and-drop) saves to `Downloads/MagicBridge`. |
| **Photos & phone files** | Browse accessible public folders and up to **150 photos** from your phone on your Mac (opt-in via **Phone files**). |
| **Clipboard text sharing** | Send text or links straight from Android to your Mac clipboard. |
| **Now Playing & volume** | See current track metadata and album art, play/pause, skip tracks, and adjust phone volume from your Mac. |
| **Notification previews** | Mirror eligible Android notifications to your paired Mac (opt-in via **Notification previews**). |
| **Phone status** | View live connection state and phone battery percentage from the Mac **Overview**. |
| **Background connection** | Stays active when switching apps. Pause anytime from Android **Settings** or the persistent notification, and reconnect in one tap. |

## Screenshots

### macOS

| Overview | Music |
| :---: | :---: |
| ![Mac Overview showing connected Pixel 8 Pro battery status, Now Playing controls, and quick actions](assets/screenshots/mac-overview.png) | ![Mac Music view with album artwork, playback controls, and volume slider](assets/screenshots/mac-music.png) |

<details>
<summary><strong>More macOS screenshots</strong> (Files)</summary>
<br />
<p align="center">
  <img src="assets/screenshots/mac-files.png" alt="Mac Files view with drag-and-drop file sending and phone files prompt" width="80%" />
</p>
</details>

### Android

<table>
  <tr>
    <th width="50%">Transfer</th>
    <th width="50%">Settings</th>
  </tr>
  <tr>
    <td align="center"><img src="assets/screenshots/android-transfer.png" alt="Android Transfer screen with file sending, text to Mac clipboard, and receive info" width="280" /></td>
    <td align="center"><img src="assets/screenshots/android-settings.png" alt="Android Settings screen with connection controls and opt-in sharing toggles" width="280" /></td>
  </tr>
</table>

## Quick Start

### macOS app

**Requirements:** macOS 14+ · Swift 6

```sh
cd mac
swift test
swift run MacBridgeApp
```

To build a Finder-launchable, ad-hoc signed `MagicBridge.app` bundle (in the Swift build directory):

```sh
bash mac/Packaging/package.sh        # release build (default)
bash mac/Packaging/package.sh debug  # debug build
```

### Android app

**Requirements:** Android 12+ (`minSdk 31`) · JDK 17 · Gradle · Android SDK 36

```sh
cd android
gradle testDebugUnitTest assembleDebug
```

The debug APK is output to:

```text
android/app/build/outputs/apk/debug/app-debug.apk
```

### Release downloads and updates

Install the packaged apps from [GitHub Releases](https://github.com/Akshayykadam/MagicBridge/releases). Starting with 1.1.0, the Mac checks for signed updates automatically. Android checks for new releases while the app is open and asks you to confirm installation. See [Release packaging](docs/releases.md) for the build and publishing steps.

## Pair and Share

1. **Connect both devices** to the same trusted Wi-Fi network and launch MagicBridge on each.
2. **Grant Android permissions** for photo access and notification access during onboarding, then tap **Continue**. On Android 14+, selected-photo access satisfies the photo requirement.
3. **Pair devices** — click **Pair your phone** on the Mac, then tap **Scan Mac QR code** on Android.
   - No camera or scanner available? Copy the setup code from the Mac and paste it under **Enter setup code** on Android.
   - If a code expires, refresh it on the Mac and try again.
4. **Share files & text** — send files up to 18 MB either way, drag-and-drop into **Files → Send files to phone** on the Mac, or send text/links from Android directly to your Mac clipboard.
5. **Enable optional sharing** — open **Settings** on Android to turn on **Phone files** (browse public folders and up to 150 photos) and **Notification previews** (forward eligible notifications to your Mac).

<details>
<summary><strong>Troubleshooting & connection notes</strong></summary>

- **Upgrading from an older build:** Update both apps and pair again.
- **Mac IP changed:** Generate a fresh pairing code on the Mac and re-pair.
- **After a phone restart:** Open MagicBridge once on Android to resume the connection.
- **Pause / reconnect:** Tap **Pause connection** in Android **Settings** or the connection notification. Reconnect anytime from **Transfer** or by reopening the app.

</details>

## Status & Roadmap

> [!NOTE]
> **Preview security notice:** The live preview currently uses HTTP over your local network with short-lived, single-use setup codes and a per-pairing credential. Traffic is **unencrypted** and intended for **trusted local Wi-Fi networks only**.

| Capability | Live Apps | Core Prototypes (Tested) |
| --- | :---: | :---: |
| QR / setup code pairing | Yes | Yes |
| Two-way file transfer (up to 18 MB) | Yes | Yes |
| Photos & public folder browsing | Yes | Yes |
| Text / link → Mac clipboard | Yes | Yes |
| Notification previews | Yes | Yes |
| Playback & volume controls | Yes | Yes |
| Pinned TLS transport | Planned | Yes |
| Resumable transfers | Planned | Yes |
| Finder integration | Planned | Yes |
| Screen mirroring & remote input | Planned | Yes |
| Notification actions | Planned | Yes |

The Swift (`MacBridgeCore`) and Kotlin (`com.macbridge.core`) packages contain the core prototypes above along with unit tests.

## Project Structure

```text
MagicBridge/
├── mac/          # SwiftUI macOS app (MacBridgeApp) & Swift core (MacBridgeCore)
├── android/      # Jetpack Compose Android app & Kotlin core (com.macbridge.core)
├── protocol/v1/  # Shared protocol schema prototype & test vectors
├── docs/         # Platform validation, permission matrix & design notes
└── assets/       # App icon, screenshots & social banners
```

See [`docs/phase0-validation.md`](docs/phase0-validation.md) for the original platform validation, permission matrix, and risk register.

---

<div align="center">
  If you find MagicBridge useful, consider giving the repo a ⭐ to help others discover it.
</div>
