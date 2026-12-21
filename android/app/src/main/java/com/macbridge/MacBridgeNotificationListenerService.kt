package com.macbridge

import android.app.Notification
import android.content.Context
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.macbridge.core.OTPRedactor
import com.macbridge.core.SyncedNotification
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.cancel
import org.json.JSONObject
import java.time.Instant

class MacBridgeNotificationListenerService : NotificationListenerService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onListenerConnected() {
        super.onListenerConnected()
        scope.launch {
            try {
                activeNotifications?.take(10)?.forEach { pushNotification(it) }
            } catch (_: Exception) {
            }
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        if (sbn.packageName == packageName) return
        scope.launch { pushNotification(sbn) }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        if (sbn == null) return
        if (!sharingEnabled()) return
        scope.launch {
            if (!sharingEnabled()) return@launch
            val payload = JSONObject().put("key", sbn.key).toString()
            AndroidSyncClient.postJson(this@MacBridgeNotificationListenerService, "/notification/remove", payload)
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun sharingEnabled() = AndroidSyncClient.connectionActive && getSharedPreferences(AndroidSyncClient.PREFS, Context.MODE_PRIVATE)
        .getBoolean(AndroidSyncClient.SHARE_NOTIFICATIONS, false) && RequiredAccess.granted(this)

    private fun pushNotification(sbn: StatusBarNotification) {
        if (!sharingEnabled() || sbn.packageName == packageName) return
        if (sbn.notification?.visibility == Notification.VISIBILITY_SECRET) return
        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val body = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
        if (title.isBlank() && body.isBlank()) return

        val appLabel = try {
            val pm = packageManager
            pm.getApplicationLabel(pm.getApplicationInfo(sbn.packageName, 0)).toString()
        } catch (_: Exception) {
            sbn.packageName
        }

        val canReply = false
        val sanitized = OTPRedactor.sanitize(
            SyncedNotification(
                key = sbn.key,
                packageName = sbn.packageName,
                appName = appLabel,
                title = title,
                body = body,
                canReply = canReply,
                canDismiss = sbn.isClearable,
                expiresAt = Instant.now().plusSeconds(3_600)
            )
        )

        val payload = JSONObject().apply {
            put("key", sanitized.key)
            put("packageName", sanitized.packageName)
            put("appName", sanitized.appName)
            put("title", sanitized.title)
            put("body", sanitized.body)
            put("canReply", sanitized.canReply)
            put("canDismiss", sanitized.canDismiss)
        }.toString()

        AndroidSyncClient.postJson(this, "/notification", payload)
    }
}
