package com.macbridge.core

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import java.time.Instant
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

sealed class ConnectionState {
    data object Unpaired : ConnectionState()
    data object Pairing : ConnectionState()
    data object Connected : ConnectionState()
    data class Reconnecting(val attempt: Int) : ConnectionState()
    data object Offline : ConnectionState()
    data class PermissionNeeded(val reason: String) : ConnectionState()

    val displayTitle: String
        get() = when (this) {
            is Unpaired -> "Unpaired"
            is Pairing -> "Pairing"
            is Connected -> "Connected"
            is Reconnecting -> "Reconnecting ($attempt)"
            is Offline -> "Offline"
            is PermissionNeeded -> "Permission needed"
        }
}

data class DeviceStatus(
    val deviceId: String,
    val deviceModel: String,
    val batteryPercent: Int,
    val isCharging: Boolean,
    val lastSeen: Instant = Instant.now(),
    val isStale: Boolean = false
) {
    fun markedStale(): DeviceStatus = copy(isStale = true)
}

class ReconnectPolicy(
    private val baseDelayMs: Long = 1_000L,
    private val maxDelayMs: Long = 30_000L,
    private val jitterFraction: Double = 0.2
) {
    fun delayMs(attempt: Int, randomUnit: Double = Random.nextDouble()): Long {
        val clamped = maxOf(1, attempt)
        val exp = baseDelayMs * 2.0.pow((clamped - 1).toDouble())
        val capped = min(maxDelayMs.toDouble(), exp)
        val jitterRange = capped * jitterFraction
        val offset = (randomUnit * 2.0 - 1.0) * jitterRange
        return maxOf(100L, (capped + offset).toLong())
    }
}

class SessionManager(
    private val pairingManager: PairingManager,
    private val reconnectPolicy: ReconnectPolicy = ReconnectPolicy(),
    private val logger: RedactedLogger = RedactedLogger()
) {
    private val _state = MutableStateFlow<ConnectionState>(ConnectionState.Unpaired)
    val state: StateFlow<ConnectionState> = _state.asStateFlow()

    var activePeer: TrustedPeer? = null
        private set
    var peerCapabilities: Set<String> = emptySet()
        private set
    var deviceStatus: DeviceStatus? = null
        private set
    var autoReconnectSuppressed: Boolean = false
        private set
    var reconnectAttempt: Int = 0
        private set
    var lastHeartbeatAt: Instant? = null
        private set

    suspend fun restoreInitialState() {
        val peers = pairingManager.trustedPeers()
        if (peers.isNotEmpty()) {
            activePeer = peers.first()
            _state.value = ConnectionState.Offline
            autoReconnectSuppressed = false
        } else {
            activePeer = null
            _state.value = ConnectionState.Unpaired
        }
    }

    suspend fun connectAuthenticatedPeer(deviceId: String, fingerprint: String, now: Instant = Instant.now()) {
        val peer = pairingManager.verifyPeer(deviceId, fingerprint)
        activePeer = peer
        _state.value = ConnectionState.Connected
        autoReconnectSuppressed = false
        reconnectAttempt = 0
        lastHeartbeatAt = now
        logger.log("session", "Peer connected", mapOf("deviceId" to peer.id))
    }

    fun handleEnvelope(envelope: Envelope, now: Instant = Instant.now()): Envelope? {
        val peer = activePeer ?: throw SecurityException.UnknownPeer(envelope.deviceId)
        if (peer.id != envelope.deviceId) throw SecurityException.UnknownPeer(envelope.deviceId)
        envelope.validate()

        return when (envelope.type) {
            MessageType.HELLO, MessageType.CAPABILITIES -> {
                val caps = (envelope.payload["capabilities"] as? JsonArray)
                    ?.mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.content }
                    ?.toSet() ?: emptySet()
                peerCapabilities = caps
                Envelope(
                    type = MessageType.ACK,
                    deviceId = envelope.deviceId,
                    payload = buildJsonObject {
                        put("correlationId", JsonPrimitive(envelope.id))
                        put("status", JsonPrimitive("ok"))
                    }
                )
            }
            MessageType.DEVICE_STATUS -> {
                val battery = (envelope.payload.intOrNull("battery") ?: 0).coerceIn(0, 100)
                val charging = envelope.payload.boolOrNull("charging") ?: false
                val model = envelope.payload.stringOrNull("deviceModel") ?: peer.deviceName
                deviceStatus = DeviceStatus(
                    deviceId = peer.id,
                    deviceModel = model,
                    batteryPercent = battery,
                    isCharging = charging,
                    lastSeen = now,
                    isStale = false
                )
                lastHeartbeatAt = now
                null
            }
            MessageType.PING -> {
                lastHeartbeatAt = now
                Envelope(
                    type = MessageType.PONG,
                    deviceId = peer.id,
                    payload = buildJsonObject {
                        put("correlationId", JsonPrimitive(envelope.id))
                    }
                )
            }
            MessageType.PONG -> {
                lastHeartbeatAt = now
                null
            }
            else -> null
        }
    }

    fun handleConnectionLoss(userInitiated: Boolean) {
        deviceStatus = deviceStatus?.markedStale()
        if (userInitiated) {
            autoReconnectSuppressed = true
            reconnectAttempt = 0
            _state.value = if (activePeer == null) ConnectionState.Unpaired else ConnectionState.Offline
            logger.log("session", "User disconnected; auto-reconnect suppressed")
        } else {
            if (activePeer == null) {
                _state.value = ConnectionState.Unpaired
                return
            }
            autoReconnectSuppressed = false
            reconnectAttempt += 1
            _state.value = ConnectionState.Reconnecting(reconnectAttempt)
            logger.log("session", "Connection lost", mapOf("attempt" to reconnectAttempt.toString()))
        }
    }

    fun nextReconnectDelayMs(randomUnit: Double = 0.5): Long? {
        if (autoReconnectSuppressed || activePeer == null) return null
        return reconnectPolicy.delayMs(maxOf(1, reconnectAttempt), randomUnit)
    }

    suspend fun handleUnpair(deviceId: String) {
        pairingManager.unpair(deviceId)
        if (activePeer?.id == deviceId) {
            activePeer = null
            peerCapabilities = emptySet()
            deviceStatus = null
            autoReconnectSuppressed = true
            reconnectAttempt = 0
            _state.value = ConnectionState.Unpaired
        }
        logger.log("session", "Unpaired device", mapOf("deviceId" to deviceId))
    }
}
