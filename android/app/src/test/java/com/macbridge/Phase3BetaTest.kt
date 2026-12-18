package com.macbridge

import com.macbridge.core.*
import org.junit.Assert.*
import org.junit.Test
import java.security.MessageDigest
import java.time.Instant

class Phase3BetaTest {

    @Test
    fun notificationOtpRedactionAllowlistExpiryAndUnpair() {
        val manager = NotificationSyncManager()
        val now = Instant.parse("2026-12-17T06:00:00Z")
        manager.setAllowlist(setOf("com.whatsapp", "com.bank.app"))

        val spam = SyncedNotification("k0", "com.spam", "Spam", "Win", "Free", expiresAt = now.plusSeconds(60))
        assertNull(manager.upsert(spam, now))

        val otp = SyncedNotification(
            "k1", "com.bank.app", "Bank", "Alert", "Your OTP code is 918273",
            canReply = true, expiresAt = now.plusSeconds(60)
        )
        val sanitized = manager.upsert(otp, now)!!
        assertTrue(sanitized.isRedacted)
        assertFalse(sanitized.canReply)
        assertEquals("Sensitive notification content hidden", sanitized.body)

        val chat = SyncedNotification(
            "k2", "com.whatsapp", "WhatsApp", "Rahul", "Are we meeting?",
            canReply = true, canDismiss = true, expiresAt = now.plusSeconds(60)
        )
        manager.upsert(chat, now)
        manager.performAction("k2", NotificationActionKind.REPLY, "Yes!", now.plusSeconds(10))

        assertThrows(NotificationException.ActionExpired::class.java) {
            manager.performAction("k2", NotificationActionKind.DISMISS, now = now.plusSeconds(61))
        }

        manager.clearOnUnpair()
        assertTrue(manager.activeNotifications(now).isEmpty())
    }

    @Test
    fun photoGalleryRevocationAndMediaControls() {
        val gallery = PhotoGalleryManager()
        val raw = "original-photo".toByteArray()
        val hash = MessageDigest.getInstance("SHA-256").digest(raw).joinToString("") { "%02x".format(it) }
        gallery.registerAssets(listOf(PhotoAsset("p1", "IMG_1.jpg", "image/jpeg", raw.size.toLong(), hash, Instant.now(), "Pixel 8 Pro")))

        assertEquals("p1", gallery.verifyExportedOriginal("p1", raw).id)
        assertThrows(PhotoMediaException.ExportChecksumMismatch::class.java) {
            gallery.verifyExportedOriginal("p1", "bad".toByteArray())
        }

        gallery.setAccessGranted(false)
        assertTrue(gallery.listAssets().isEmpty())
        assertThrows(PhotoMediaException.AccessRevoked::class.java) {
            gallery.verifyExportedOriginal("p1", raw)
        }

        val media = MediaControlManager()
        media.updateSession(MediaSessionState("com.spotify.music", "Spotify", "Song", "Artist", false, supportsPlayPause = true, supportsSkip = false))
        assertEquals(MediaCommand.PLAY, media.validateCommand(MediaCommand.PLAY))
        assertThrows(PhotoMediaException.UnsupportedMediaCommand::class.java) {
            media.validateCommand(MediaCommand.NEXT)
        }
    }
}
