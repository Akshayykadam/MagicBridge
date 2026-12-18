package com.macbridge.core

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import java.time.Instant
import java.util.UUID

object ProtocolConstants {
    const val VERSION: Int = 1
    const val SERVICE_TYPE: String = "_macbridge._tcp."
    const val MAX_ENVELOPE_BYTES: Int = 65_536
    const val QR_PAIRING_TTL_SECONDS: Long = 120L
}

@Serializable
enum class MessageType(val wireName: String) {
    @SerialName("hello") HELLO("hello"),
    @SerialName("capabilities") CAPABILITIES("capabilities"),
    @SerialName("pair.request") PAIR_REQUEST("pair.request"),
    @SerialName("pair.confirm") PAIR_CONFIRM("pair.confirm"),
    @SerialName("pair.revoke") PAIR_REVOKE("pair.revoke"),
    @SerialName("device.status") DEVICE_STATUS("device.status"),
    @SerialName("ping") PING("ping"),
    @SerialName("pong") PONG("pong"),
    @SerialName("clipboard.offer") CLIPBOARD_OFFER("clipboard.offer"),
    @SerialName("link.open") LINK_OPEN("link.open"),
    @SerialName("notification.upsert") NOTIFICATION_UPSERT("notification.upsert"),
    @SerialName("notification.remove") NOTIFICATION_REMOVE("notification.remove"),
    @SerialName("notification.action") NOTIFICATION_ACTION("notification.action"),
    @SerialName("media.control") MEDIA_CONTROL("media.control"),
    @SerialName("media.status") MEDIA_STATUS("media.status"),
    @SerialName("photo.list") PHOTO_LIST("photo.list"),
    @SerialName("photo.thumbnail") PHOTO_THUMBNAIL("photo.thumbnail"),
    @SerialName("photo.export") PHOTO_EXPORT("photo.export"),
    @SerialName("transfer.offer") TRANSFER_OFFER("transfer.offer"),
    @SerialName("transfer.accept") TRANSFER_ACCEPT("transfer.accept"),
    @SerialName("transfer.progress") TRANSFER_PROGRESS("transfer.progress"),
    @SerialName("transfer.complete") TRANSFER_COMPLETE("transfer.complete"),
    @SerialName("transfer.cancel") TRANSFER_CANCEL("transfer.cancel"),
    @SerialName("ring.request") RING_REQUEST("ring.request"),
    @SerialName("ring.stop") RING_STOP("ring.stop"),
    @SerialName("mirror.request") MIRROR_REQUEST("mirror.request"),
    @SerialName("mirror.status") MIRROR_STATUS("mirror.status"),
    @SerialName("mirror.stop") MIRROR_STOP("mirror.stop"),
    @SerialName("error") ERROR("error"),
    @SerialName("ack") ACK("ack");
}

sealed class ProtocolException(message: String) : Exception(message) {
    class UnsupportedVersion(val version: Int) : ProtocolException("Unsupported protocol version: $version")
    class PayloadTooLarge(val size: Int) : ProtocolException("Envelope exceeds max size: $size")
    class EmptyField(val field: String) : ProtocolException("Invalid or empty field: $field")
    class InvalidTimestamp(val value: String) : ProtocolException("Invalid ISO-8601 timestamp: $value")
    class InvalidJson(cause: Throwable? = null) : ProtocolException("Invalid JSON envelope: ${cause?.message}")
}

@Serializable
data class Envelope(
    val version: Int = ProtocolConstants.VERSION,
    val id: String = UUID.randomUUID().toString(),
    val type: MessageType,
    val deviceId: String,
    val timestamp: String = Instant.now().toString(),
    val payload: JsonObject = JsonObject(emptyMap())
) {
    fun validate() {
        if (version != ProtocolConstants.VERSION) {
            throw ProtocolException.UnsupportedVersion(version)
        }
        if (id.isBlank() || id.length > 128) {
            throw ProtocolException.EmptyField("id")
        }
        if (deviceId.isBlank() || deviceId.length > 128) {
            throw ProtocolException.EmptyField("deviceId")
        }
        try {
            Instant.parse(timestamp)
        } catch (e: Exception) {
            throw ProtocolException.InvalidTimestamp(timestamp)
        }
    }

    fun encodeJson(): ByteArray {
        validate()
        val bytes = jsonCodec.encodeToString(serializer(), this).toByteArray(Charsets.UTF_8)
        if (bytes.size > ProtocolConstants.MAX_ENVELOPE_BYTES) {
            throw ProtocolException.PayloadTooLarge(bytes.size)
        }
        return bytes
    }

    companion object {
        val jsonCodec = Json {
            ignoreUnknownKeys = false
            encodeDefaults = true
        }

        fun decodeJson(bytes: ByteArray): Envelope {
            if (bytes.size > ProtocolConstants.MAX_ENVELOPE_BYTES) {
                throw ProtocolException.PayloadTooLarge(bytes.size)
            }
            val envelope = try {
                jsonCodec.decodeFromString(serializer(), bytes.toString(Charsets.UTF_8))
            } catch (e: SerializationException) {
                throw ProtocolException.InvalidJson(e)
            } catch (e: IllegalArgumentException) {
                throw ProtocolException.InvalidJson(e)
            }
            envelope.validate()
            return envelope
        }
    }
}

fun JsonObject.stringOrNull(key: String): String? =
    (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

fun JsonObject.intOrNull(key: String): Int? =
    (this[key] as? JsonPrimitive)?.intOrNull

fun JsonObject.boolOrNull(key: String): Boolean? =
    (this[key] as? JsonPrimitive)?.booleanOrNull
