<div align="center">

![MagicBridge — Your Android phone, right from your Mac. Shows the Mac Overview and Android Transfer screens over local Wi-Fi.](assets/social/github-banner.png)

# MagicBridge

**A native Android ↔ Mac companion over local Wi-Fi — no cloud, no accounts, no cables.**

Send files in both directions, browse phone photos and folders, copy text to your Mac clipboard, preview notifications, check battery status, and control phone playback directly from macOS.


<p>
  <a href="https://github.com/Akshayykadam/MagicBridge/releases/latest/download/MagicBridge-macos.zip"><img src="assets/download-macos.png" width="210" alt="Download MagicBridge for macOS (ZIP)" /></a>
  <a href="https://github.com/Akshayykadam/MagicBridge/releases/latest/download/MagicBridge-android.apk"><img src="assets/download-android.png" width="210" alt="Download MagicBridge for Android (APK)" /></a>
</p>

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

---

<div align="center">
  If you find MagicBridge useful, consider giving the repo a ⭐ to help others discover it.
</div>
