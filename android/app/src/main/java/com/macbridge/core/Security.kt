package com.macbridge.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.net.URI
import java.security.MessageDigest
import java.security.SecureRandom
import java.time.Instant
import java.util.Base64

sealed class SecurityException(message: String) : Exception(message) {
    data object ExpiredPairingToken : SecurityException("Pairing token expired")
    data object TokenAlreadyUsed : SecurityException("Pairing token already consumed")
    data object InvalidPairingToken : SecurityException("Invalid pairing token")
    data object FingerprintMismatch : SecurityException("Certificate fingerprint mismatch")
    class UnknownPeer(val deviceId: String) : SecurityException("Unknown peer: $deviceId")
    data object InvalidQRPayload : SecurityException("Invalid QR payload")
}

object CertificateFingerprint {
    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }

    fun normalize(value: String): String =
        value.lowercase().replace(":", "").trim()

    fun constantTimeEquals(lhs: String, rhs: String): Boolean {
        val a = normalize(lhs).toByteArray(Charsets.UTF_8)
        val b = normalize(rhs).toByteArray(Charsets.UTF_8)
        if (a.isEmpty() || a.size != b.size) return false
        var diff = 0
        for (i in a.indices) {
            diff = diff or (a[i].toInt() xor b[i].toInt())
        }
        return diff == 0
    }
}

@Serializable
data class TrustedPeer(
    val id: String,
    val deviceName: String,
    val platform: String,
    val certificateFingerprint: String,
    val pairedAtIso: String = Instant.now().toString()
)

@Serializable
data class PairingQRPayload(
    val version: Int = ProtocolConstants.VERSION,
    val endpoint: String,
    val port: Int,
    val fingerprint: String,
    val token: String,
    val expiresAt: String,
    val deviceId: String,
    val deviceName: String
) {
    fun encodeUri(): String {
        val json = Json.encodeToString(serializer(), this)
        val b64 = Base64.getUrlEncoder().withoutPadding().encodeToString(json.toByteArray(Charsets.UTF_8))
        return "macbridge://pair?v=1&d=$b64"
    }

    companion object {
        private val codec = Json { ignoreUnknownKeys = true }

        fun decodeUri(uriString: String): PairingQRPayload {
            return try {
                val uri = URI(uriString)
                if (uri.scheme != "macbridge" || uri.host != "pair") {
                    throw SecurityException.InvalidQRPayload
                }
                val query = uri.rawQuery ?: throw SecurityException.InvalidQRPayload
                val dParam = query.split("&")
                    .mapNotNull { part ->
                        val kv = part.split("=", limit = 2)
                        if (kv.size == 2 && kv[0] == "d") kv[1] else null
                    }
                    .firstOrNull() ?: throw SecurityException.InvalidQRPayload
                val decodedBytes = Base64.getUrlDecoder().decode(dParam)
                val payload = codec.decodeFromString(serializer(), decodedBytes.toString(Charsets.UTF_8))
                payload.copy(fingerprint = CertificateFingerprint.normalize(payload.fingerprint))
            } catch (e: SecurityException) {
                throw e
            } catch (e: Exception) {
                throw SecurityException.InvalidQRPayload
            }
        }
    }
}

interface PeerTrustStore {
    suspend fun savePeer(peer: TrustedPeer)
    suspend fun loadPeers(): List<TrustedPeer>
    suspend fun removePeer(id: String)
    suspend fun clearAllPeers()
}

class InMemoryPeerTrustStore : PeerTrustStore {
    private val peers = linkedMapOf<String, TrustedPeer>()

    override suspend fun savePeer(peer: TrustedPeer) {
        peers[peer.id] = peer.copy(certificateFingerprint = CertificateFingerprint.normalize(peer.certificateFingerprint))
    }

    override suspend fun loadPeers(): List<TrustedPeer> = peers.values.toList()

    override suspend fun removePeer(id: String) {
        peers.remove(id)
    }

    override suspend fun clearAllPeers() {
        peers.clear()
    }
}

class PairingManager(
    private val trustStore: PeerTrustStore,
    private val localDeviceId: String,
    private val localDeviceName: String,
    localFingerprint: String
) {
    private data class IssuedToken(
        val token: String,
        val expiresAt: Instant,
        var consumed: Boolean = false
    )

    private val localFingerprint = CertificateFingerprint.normalize(localFingerprint)
    private val activeTokens = mutableMapOf<String, IssuedToken>()
    private val random = SecureRandom()

    fun createPairingQR(
        endpoint: String,
        port: Int,
        now: Instant = Instant.now(),
        ttlSeconds: Long = ProtocolConstants.QR_PAIRING_TTL_SECONDS
    ): PairingQRPayload {
        val bytes = ByteArray(24)
        random.nextBytes(bytes)
        val token = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        val expiresAt = now.plusSeconds(ttlSeconds)
        activeTokens[token] = IssuedToken(token, expiresAt)
        return PairingQRPayload(
            endpoint = endpoint,
            port = port,
            fingerprint = localFingerprint,
            token = token,
            expiresAt = expiresAt.toString(),
            deviceId = localDeviceId,
            deviceName = localDeviceName
        )
    }

    suspend fun completePairing(
        token: String,
        peerDeviceId: String,
        peerDeviceName: String,
        peerPlatform: String,
        peerFingerprint: String,
        now: Instant = Instant.now()
    ): TrustedPeer {
        val issued = activeTokens[token] ?: throw SecurityException.InvalidPairingToken
        if (issued.consumed) throw SecurityException.TokenAlreadyUsed
        if (now.isAfter(issued.expiresAt)) {
            activeTokens.remove(token)
            throw SecurityException.ExpiredPairingToken
        }
        val normalized = CertificateFingerprint.normalize(peerFingerprint)
        if (peerDeviceId.isBlank() || normalized.isEmpty()) {
            throw SecurityException.FingerprintMismatch
        }
        issued.consumed = true
        val peer = TrustedPeer(
            id = peerDeviceId,
            deviceName = peerDeviceName,
            platform = peerPlatform,
            certificateFingerprint = normalized,
            pairedAtIso = now.toString()
        )
        trustStore.savePeer(peer)
        return peer
    }

    suspend fun verifyPeer(deviceId: String, presentedFingerprint: String): TrustedPeer {
        val peer = trustStore.loadPeers().firstOrNull { it.id == deviceId }
            ?: throw SecurityException.UnknownPeer(deviceId)
        if (!CertificateFingerprint.constantTimeEquals(peer.certificateFingerprint, presentedFingerprint)) {
            throw SecurityException.FingerprintMismatch
        }
        return peer
    }

    suspend fun unpair(deviceId: String) {
        trustStore.removePeer(deviceId)
    }

    suspend fun trustedPeers(): List<TrustedPeer> = trustStore.loadPeers()
}

class RedactedLogger {
    private val entries = mutableListOf<String>()
    private val forbiddenKeys = listOf("token", "secret", "password", "otp", "body", "clipboard", "text")

    @Synchronized
    fun log(category: String, message: String, metadata: Map<String, String> = emptyMap()) {
        val safeMeta = metadata.entries.sortedBy { it.key }.joinToString(" ") { (k, v) ->
            val lowered = k.lowercase()
            if (forbiddenKeys.any { lowered.contains(it) }) "$k=<REDACTED>" else "$k=$v"
        }
        val line = if (safeMeta.isEmpty()) "[$category] $message" else "[$category] $message $safeMeta"
        entries.add(line)
        if (entries.size > 500) {
            entries.removeAt(0)
        }
    }

    @Synchronized
    fun recentEntries(): List<String> = entries.toList()
}
