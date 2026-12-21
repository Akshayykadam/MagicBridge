# MagicBridge releases

The apps read stable releases from [Akshayykadam/MagicBridge](https://github.com/Akshayykadam/MagicBridge). The repository must be public for release discovery and downloads to work. Users on versions before 1.1.0 need to install this first updater-enabled release manually.

## Build and package

1. Set the same marketing version (`X.Y.Z`) in `android/app/build.gradle.kts` and `mac/Packaging/Info.plist`. Increase both the Android `versionCode` and macOS `CFBundleVersion` on every release.
2. On the release Mac, with JDK 17 and Android Build Tools 36.0.0 available, run these commands from the repository root.

   ```sh
   gradle -p android testDebugUnitTest assembleRelease
   swift test --package-path mac
   MAGICBRIDGE_UNIVERSAL=1 bash mac/Packaging/package.sh release
   bash scripts/package-release.sh "$HOME/Desktop/MagicBridge-vX.Y.Z"
   ```

The packaging script reads the Android keystore and signing lineage from `~/Library/Application Support/MagicBridge Release Signing/`, the Android password from login Keychain, and the Sparkle key from the `com.macbridge.nearspan` account in that Keychain. Keep secure backups of those credentials and the lineage. Future builds must use the same keys. The packaging script verifies that the Sparkle key matches the public key embedded in the app.

The current macOS packaging script creates an ad-hoc-signed universal app and signs its update with Sparkle. Developer ID signing and notarization require a separate Apple Developer signing setup. First-time downloads of the ad-hoc build may require approval in macOS Privacy & Security.

## Publish

1. Commit and push the release source. Create tag `vX.Y.Z` from that commit.
2. Draft a GitHub Release for the tag. Attach these files with their exact names before publishing.

   - `MagicBridge-android.apk`
   - `MagicBridge-macos.zip`
   - `appcast.xml`
   - `SHA256SUMS.txt`

3. Publish it as the latest stable release. The Mac uses the latest release’s signed appcast. The appcast points to the Mac archive on the matching, versioned tag. Android uses the latest release metadata and the APK’s GitHub digest and signing certificate.
4. Verify discovery from a previous updater-enabled build. On Mac, open **Settings → Software Update → Check for Updates**. On Android, choose **Settings → Software update → Check for updates**. Android also checks automatically while open and hands off to the system installer for user confirmation.

Upload the signed files unchanged. Regenerate the appcast and checksums after rebuilding the Mac archive.
