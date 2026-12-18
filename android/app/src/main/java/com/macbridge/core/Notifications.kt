package com.macbridge.core

import java.time.Instant

sealed class NotificationException(message: String) : Exception(message) {
    class NotificationNotFound(key: String) : NotificationException("Notification not found: $key")
    class ActionExpired(key: String) : NotificationException("Action expired: $key")
    class ReplyNotSupported(key: String) : NotificationException("Reply not supported: $key")
    data object PermissionRevoked : NotificationException("Notification permission revoked")
}

enum class NotificationActionKind { REPLY, DISMISS }

data class SyncedNotification(
    val key: String,
    val packageName: String,
    val appName: String,
    val title: String,
    val body: String,
    val isRedacted: Boolean = false,
    val canReply: Boolean = false,
    val canDismiss: Boolean = true,
    val expiresAt: Instant
)

object OTPRedactor {
    private val digitsRegex = Regex("""\b\d{4,8}\b""")

    fun containsSensitiveOtp(text: String): Boolean {
        val lower = text.lowercase()
        val hasKeyword = lower.contains("otp") ||
            lower.contains("verification") ||
            lower.contains("code") ||
            lower.contains("passcode")
        return hasKeyword && digitsRegex.containsMatchIn(text)
    }

    fun sanitize(notification: SyncedNotification): SyncedNotification {
        if (notification.isRedacted || containsSensitiveOtp(notification.body) || containsSensitiveOtp(notification.title)) {
            return notification.copy(
                title = notification.appName,
                body = "Sensitive notification content hidden",
                isRedacted = true,
                canReply = false
            )
        }
        return notification
    }
}

class NotificationSyncManager {
    var accessGranted: Boolean = true
        private set
    var quietMode: Boolean = false
        private set
    var allowlist: Set<String> = emptySet()
        private set

    private val notifications = linkedMapOf<String, SyncedNotification>()

    fun setAccessGranted(granted: Boolean) {
        accessGranted = granted
        if (!granted) notifications.clear()
    }

    fun setQuietMode(enabled: Boolean) {
        quietMode = enabled
    }

    fun setAllowlist(packages: Set<String>) {
        allowlist = packages
    }

    fun upsert(raw: SyncedNotification, now: Instant = Instant.now()): SyncedNotification? {
        if (!accessGranted || quietMode) return null
        if (allowlist.isNotEmpty() && !allowlist.contains(raw.packageName)) return null
        if (!raw.expiresAt.isAfter(now)) return null
        val sanitized = OTPRedactor.sanitize(raw)
        notifications[sanitized.key] = sanitized
        return sanitized
    }

    fun remove(key: String) {
        notifications.remove(key)
    }

    fun performAction(
        key: String,
        action: NotificationActionKind,
        replyText: String? = null,
        now: Instant = Instant.now()
    ) {
        if (!accessGranted) throw NotificationException.PermissionRevoked
        val item = notifications[key] ?: throw NotificationException.NotificationNotFound(key)
        if (!item.expiresAt.isAfter(now)) {
            notifications.remove(key)
            throw NotificationException.ActionExpired(key)
        }
        if (action == NotificationActionKind.REPLY) {
            if (!item.canReply || replyText.isNullOrBlank()) {
                throw NotificationException.ReplyNotSupported(key)
            }
        }
        if (action == NotificationActionKind.DISMISS) {
            notifications.remove(key)
        }
    }

    fun activeNotifications(now: Instant = Instant.now()): List<SyncedNotification> {
        val expiredKeys = notifications.filterValues { !it.expiresAt.isAfter(now) }.keys.toList()
        expiredKeys.forEach { notifications.remove(it) }
        return notifications.values.sortedBy { it.key }
    }

    fun clearOnUnpair() {
        notifications.clear()
    }
}
