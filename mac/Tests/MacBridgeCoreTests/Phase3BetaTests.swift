import CryptoKit
import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Phase 3 — Public Beta Tests")
struct Phase3BetaTests {

    @Test("Notification OTP redaction, allowlist, reply/dismiss, expiry, and unpair clear")
    func notificationLifecycle() async throws {
        let manager = NotificationSyncManager()
        let now = Date(timeIntervalSince1970: 1_765_950_000)

        await manager.setAllowlist(["com.whatsapp", "com.bank.app"])

        // Blocked by allowlist
        let ignored = SyncedNotification(
            key: "k-game",
            packageName: "com.game.spam",
            appName: "Game",
            title: "Promo",
            body: "Win coins",
            expiresAt: now.addingTimeInterval(300)
        )
        #expect(await manager.upsert(ignored, now: now) == nil)

        // OTP redaction
        let otpNotif = SyncedNotification(
            key: "k-otp",
            packageName: "com.bank.app",
            appName: "Bank",
            title: "Security",
            body: "Your verification code is 482910",
            canReply: true,
            expiresAt: now.addingTimeInterval(300)
        )
        let sanitized = await manager.upsert(otpNotif, now: now)
        #expect(sanitized?.isRedacted == true)
        #expect(sanitized?.canReply == false)
        #expect(sanitized?.body == "Sensitive notification content hidden")

        // Valid reply + dismiss
        let chat = SyncedNotification(
            key: "k-chat",
            packageName: "com.whatsapp",
            appName: "WhatsApp",
            title: "Rahul",
            body: "Are we meeting?",
            canReply: true,
            canDismiss: true,
            expiresAt: now.addingTimeInterval(60)
        )
        _ = await manager.upsert(chat, now: now)
        try await manager.performAction(key: "k-chat", action: .reply, replyText: "Yes!", now: now.addingTimeInterval(10))

        // Expired action rejected
        await #expect(throws: NotificationError.actionExpired("k-chat")) {
            try await manager.performAction(key: "k-chat", action: .dismiss, now: now.addingTimeInterval(61))
        }

        // Unpair clears all notifications (no replay)
        await manager.clearOnUnpair()
        #expect(await manager.activeNotifications(now: now).isEmpty)
    }

    @Test("Photo gallery revocation and original checksum verification")
    func photoExportAndRevocation() async throws {
        let gallery = PhotoGalleryManager()
        let raw = Data("original-jpeg-bytes".utf8)
        let hash = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
        let asset = PhotoAsset(
            id: "ph-1",
            fileName: "IMG_001.jpg",
            mimeType: "image/jpeg",
            byteSize: Int64(raw.count),
            sha256: hash,
            capturedAt: Date(),
            sourceDevice: "Pixel 8 Pro"
        )
        await gallery.registerAssets([asset])
        #expect(await gallery.listAssets().count == 1)

        let verified = try await gallery.verifyExportedOriginal(assetId: "ph-1", data: raw)
        #expect(verified.id == "ph-1")

        await #expect(throws: PhotoMediaError.exportChecksumMismatch) {
            try await gallery.verifyExportedOriginal(assetId: "ph-1", data: Data("corrupted".utf8))
        }

        await gallery.setAccessGranted(false)
        #expect(await gallery.listAssets().isEmpty)
        await #expect(throws: PhotoMediaError.accessRevoked) {
            try await gallery.verifyExportedOriginal(assetId: "ph-1", data: raw)
        }
    }

    @Test("Media control validates supported actions")
    func mediaControls() async throws {
        let media = MediaControlManager()
        await #expect(throws: PhotoMediaError.unsupportedMediaCommand("play")) {
            try await media.validateCommand(.play)
        }

        await media.updateSession(MediaSessionState(
            packageName: "com.spotify.music",
            appName: "Spotify",
            title: "Track 1",
            artist: "Artist",
            isPlaying: false,
            supportsPlayPause: true,
            supportsSkip: false
        ))

        #expect(try await media.validateCommand(.play) == .play)
        await #expect(throws: PhotoMediaError.unsupportedMediaCommand("next")) {
            try await media.validateCommand(.next)
        }
    }
}
