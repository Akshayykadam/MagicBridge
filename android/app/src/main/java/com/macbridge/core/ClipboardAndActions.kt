package com.macbridge.core

import java.net.URI
import java.time.Instant
import java.util.UUID

data class ClipboardItem(
    val id: String = UUID.randomUUID().toString(),
    val originId: String,
    val text: String,
    val isSensitive: Boolean = false,
    val receivedAt: Instant = Instant.now()
)

class ClipboardCoordinator(
    historyEnabled: Boolean = false,
    private val historyTtlSeconds: Long = 3_600L
) {
    var historyEnabled: Boolean = historyEnabled
        private set

    private val _items = mutableListOf<ClipboardItem>()
    val items: List<ClipboardItem> get() = _items.toList()

    private val seenOriginIds = ArrayDeque<String>()
    private val maxOriginHistory = 200

    fun setHistoryEnabled(enabled: Boolean) {
        historyEnabled = enabled
        if (!enabled) _items.clear()
    }

    fun receiveOffer(originId: String, text: String, isSensitive: Boolean, now: Instant = Instant.now()): ClipboardItem? {
        if (seenOriginIds.contains(originId)) return null
        seenOriginIds.addLast(originId)
        if (seenOriginIds.size > maxOriginHistory) seenOriginIds.removeFirst()

        val item = ClipboardItem(originId = originId, text = text, isSensitive = isSensitive, receivedAt = now)
        if (historyEnabled && !isSensitive) {
            pruneExpired(now)
            _items.add(0, item)
        }
        return item
    }

    fun pruneExpired(now: Instant = Instant.now()) {
        val cutoff = now.minusSeconds(historyTtlSeconds)
        _items.removeAll { it.receivedAt.isBefore(cutoff) }
    }

    fun clearHistory() {
        _items.clear()
    }
}

object LinkValidator {
    fun validateExternalUrl(raw: String): URI? {
        val trimmed = raw.trim()
        return try {
            val uri = URI(trimmed)
            val scheme = uri.scheme?.lowercase()
            if ((scheme == "http" || scheme == "https") && !uri.host.isNullOrBlank()) uri else null
        } catch (_: Exception) {
            null
        }
    }
}
