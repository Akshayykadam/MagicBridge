package com.macbridge

import com.macbridge.core.*
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class Phase1FoundationTest {

    @Test
    fun protocolVectorsRoundTrip() {
        val vectors = listOf(
            """{"version":1,"id":"msg-001","type":"hello","deviceId":"mac-001","timestamp":"2026-12-17T06:00:00Z","payload":{"protocolVersion":1,"deviceName":"MacBook Pro","platform":"macos","capabilities":["device.status","transfer","clipboard","ring"]}}""",
            """{"version":1,"id":"msg-002","type":"device.status","deviceId":"pixel-8-pro","timestamp":"2026-12-17T06:00:01Z","payload":{"battery":78,"charging":true,"deviceModel":"Pixel 8 Pro"}}""",
            """{"version":1,"id":"msg-003","type":"transfer.offer","deviceId":"mac-001","timestamp":"2026-12-17T06:00:02Z","payload":{"transferId":"tx-100","fileName":"Screenshot_1432.png","byteSize":1048576,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855","mimeType":"image/png","chunkSize":65536}}""",
            """{"version":1,"id":"msg-004","type":"clipboard.offer","deviceId":"pixel-8-pro","timestamp":"2026-12-17T06:00:03Z","payload":{"originId":"orig-99","text":"https://example.com/design","isSensitive":false}}""",
            """{"version":1,"id":"msg-005","type":"notification.upsert","deviceId":"pixel-8-pro","timestamp":"2026-12-17T06:00:04Z","payload":{"key":"notif-whatsapp-1","packageName":"com.whatsapp","appName":"WhatsApp","title":"Rahul","body":"Are we meeting this weekend?","isRedacted":false,"canReply":true,"canDismiss":true,"expiresAt":"2026-12-17T07:00:04Z"}}""",
            """{"version":1,"id":"msg-006","type":"error","deviceId":"mac-001","timestamp":"2026-12-17T06:00:05Z","payload":{"correlationId":"msg-003","code":"INSUFFICIENT_SPACE","retryable":false,"message":"Not enough free disk space"}}"""
        )

        for (raw in vectors) {
            val decoded = Envelope.decodeJson(raw.toByteArray())
            val reencoded = decoded.encodeJson()
            val redecoded = Envelope.decodeJson(reencoded)
            assertEquals(decoded, redecoded)
        }
    }

    @Test
    fun protocolRejectsInvalidInputs() {
        val badVersion = """{"version":2,"id":"1","type":"ping","deviceId":"d1","timestamp":"2026-12-17T06:00:00Z","payload":{}}"""
        assertThrows(ProtocolException.UnsupportedVersion::class.java) {
            Envelope.decodeJson(badVersion.toByteArray())
        }

        val badType = """{"version":1,"id":"1","type":"unknown.cmd","deviceId":"d1","timestamp":"2026-12-17T06:00:00Z","payload":{}}"""
        assertThrows(ProtocolException.InvalidJson::class.java) {
            Envelope.decodeJson(badType.toByteArray())
        }

        val hugeText = "a".repeat(ProtocolConstants.MAX_ENVELOPE_BYTES + 100)
        val hugeEnv = Envelope(
            type = MessageType.CLIPBOARD_OFFER,
            deviceId = "d1",
            payload = buildJsonObject { put("text", JsonPrimitive(hugeText)) }
        )
        assertThrows(ProtocolException.PayloadTooLarge::class.java) {
            hugeEnv.encodeJson()
        }
    }

    @Test
    fun tenConsecutivePairUnpairCycles() = runTest {
        val store = InMemoryPeerTrustStore()
        val manager = PairingManager(store, "mac-001", "MacBook Pro", "aa:bb:cc:dd:ee:ff")
        val baseTime = Instant.parse("2026-12-17T06:00:00Z")

        for (i in 1..10) {
            val qr = manager.createPairingQR("192.168.1.10", 8443, now = baseTime)
            val uri = qr.encodeUri()
            val decoded = PairingQRPayload.decodeUri(uri)
            assertEquals(qr.token, decoded.token)
            assertEquals("aabbccddeeff", decoded.fingerprint)

            val peerId = "pixel-8-pro-$i"
            val peer = manager.completePairing(
                token = decoded.token,
                peerDeviceId = peerId,
                peerDeviceName = "Pixel 8 Pro",
                peerPlatform = "android",
                peerFingerprint = "11:22:33:44:55:66",
                now = baseTime.plusSeconds(10)
            )
            assertEquals(peerId, peer.id)

            val verified = manager.verifyPeer(peerId, "112233445566")
            assertEquals(peer, verified)

            manager.unpair(peerId)
            assertTrue(manager.trustedPeers().isEmpty())
        }
    }

    @Test
    fun securityRejectsExpiredReusedAndUnknownPeers() = runTest {
        val store = InMemoryPeerTrustStore()
        val manager = PairingManager(store, "mac-001", "MacBook Pro", "aabbcc")
        val start = Instant.parse("2026-12-17T06:00:00Z")

        val expiredQR = manager.createPairingQR("10.0.0.2", 8443, now = start, ttlSeconds = 60)
        try {
            manager.completePairing(expiredQR.token, "p1", "Pixel", "android", "ffeedd", now = start.plusSeconds(61))
            fail("Expected ExpiredPairingToken")
        } catch (_: SecurityException.ExpiredPairingToken) {
            // expected
        }

        val validQR = manager.createPairingQR("10.0.0.2", 8443, now = start, ttlSeconds = 120)
        manager.completePairing(validQR.token, "p1", "Pixel", "android", "ffeedd", now = start.plusSeconds(5))

        try {
            manager.completePairing(validQR.token, "p2", "Pixel 2", "android", "112233", now = start.plusSeconds(6))
            fail("Expected TokenAlreadyUsed")
        } catch (_: SecurityException.TokenAlreadyUsed) {
            // expected
        }

        try {
            manager.verifyPeer("unknown", "ffeedd")
            fail("Expected UnknownPeer")
        } catch (_: SecurityException.UnknownPeer) {
            // expected
        }

        try {
            manager.verifyPeer("p1", "000000")
            fail("Expected FingerprintMismatch")
        } catch (_: SecurityException.FingerprintMismatch) {
            // expected
        }
    }

    @Test
    fun sessionLifecycleAndRedactedLogger() = runTest {
        val store = InMemoryPeerTrustStore()
        val pairing = PairingManager(store, "mac-001", "MacBook Pro", "aabbcc")
        val logger = RedactedLogger()
        val session = SessionManager(pairing, logger = logger)

        session.restoreInitialState()
        assertEquals(ConnectionState.Unpaired, session.state.value)

        val qr = pairing.createPairingQR("192.168.1.5", 8443)
        pairing.completePairing(qr.token, "pixel-1", "Pixel 8 Pro", "android", "998877")
        session.connectAuthenticatedPeer("pixel-1", "998877")
        assertEquals(ConnectionState.Connected, session.state.value)

        val statusEnv = Envelope(
            type = MessageType.DEVICE_STATUS,
            deviceId = "pixel-1",
            payload = buildJsonObject {
                put("battery", JsonPrimitive(78))
                put("charging", JsonPrimitive(true))
                put("deviceModel", JsonPrimitive("Pixel 8 Pro"))
            }
        )
        session.handleEnvelope(statusEnv)
        assertEquals(78, session.deviceStatus?.batteryPercent)
        assertFalse(session.deviceStatus?.isStale ?: true)

        session.handleConnectionLoss(userInitiated = false)
        assertEquals(ConnectionState.Reconnecting(1), session.state.value)
        assertTrue(session.deviceStatus?.isStale == true)
        assertNotNull(session.nextReconnectDelayMs(0.5))

        session.handleConnectionLoss(userInitiated = true)
        assertEquals(ConnectionState.Offline, session.state.value)
        assertNull(session.nextReconnectDelayMs(0.5))

        session.handleUnpair("pixel-1")
        assertEquals(ConnectionState.Unpaired, session.state.value)

        logger.log("pairing", "Issued QR", mapOf("token" to "secret-123", "notificationBody" to "OTP 9999"))
        val logs = logger.recentEntries().joinToString("\n")
        assertTrue(logs.contains("token=<REDACTED>"))
        assertTrue(logs.contains("notificationBody=<REDACTED>"))
        assertFalse(logs.contains("secret-123"))
        assertFalse(logs.contains("OTP 9999"))
    }
}
