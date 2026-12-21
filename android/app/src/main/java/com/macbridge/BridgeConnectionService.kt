package com.macbridge

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.io.FileDescriptor
import java.io.PrintWriter

internal class BridgeConnectionService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val refresh = Channel<Unit>(Channel.CONFLATED)
    private var connection: Job? = null
    private var lastAcknowledgedAt: Long? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == PAUSE) {
            updateStatus(AndroidSyncClient.SyncStatus(false, "Connection paused. Tap Refresh to reconnect."))
            stopSelf()
            return START_NOT_STICKY
        }

        showForegroundNotification()
        if (!canConnect()) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (connection?.isActive == true) {
            refresh.trySend(Unit)
            return START_STICKY
        }

        AndroidSyncClient.setConnectionActive(true)
        state.value = state.value.copy(running = true)
        connection = scope.launch {
            while (isActive && canConnect()) {
                state.value = state.value.copy(syncing = true)
                val result = AndroidSyncClient.syncAll(this@BridgeConnectionService)
                if (result.online) lastAcknowledgedAt = SystemClock.elapsedRealtime()
                updateStatus(result)
                if (result.needsPairing) break
                withTimeoutOrNull(HEARTBEAT_MILLIS) { refresh.receive() }
            }
            stopSelf()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
        AndroidSyncClient.setConnectionActive(false)
        state.value = state.value.copy(
            status = if (state.value.status.needsPairing) state.value.status
                     else AndroidSyncClient.SyncStatus(false, "Connection paused. Tap Refresh to reconnect."),
            syncing = false,
            running = false
        )
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun dump(fd: FileDescriptor, writer: PrintWriter, args: Array<out String>?) {
        val idleMillis = lastAcknowledgedAt?.let { SystemClock.elapsedRealtime() - it }
        writer.println("online=${state.value.status.online} lastAcknowledgmentAgeMillis=$idleMillis")
    }

    private fun canConnect(): Boolean =
        getSharedPreferences(AndroidSyncClient.PREFS, MODE_PRIVATE).contains(AndroidSyncClient.SESSION) &&
            RequiredAccess.granted(this)

    private fun updateStatus(status: AndroidSyncClient.SyncStatus) {
        val changed = state.value.status != status
        state.value = state.value.copy(status = status, syncing = false)
        if (changed) getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification(status.message))
    }

    private fun showForegroundNotification() {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Mac connection", NotificationManager.IMPORTANCE_LOW)
        )
        ServiceCompat.startForeground(
            this, NOTIFICATION_ID, notification(state.value.status.message),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        )
    }

    private fun notification(message: String): android.app.Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val pause = PendingIntent.getService(
            this, 0, Intent(this, BridgeConnectionService::class.java).setAction(PAUSE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(message)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(0, "Pause connection", pause)
            .build()
    }

    data class ConnectionUI(
        val status: AndroidSyncClient.SyncStatus = AndroidSyncClient.SyncStatus(false, "Looking for your Mac…"),
        val syncing: Boolean = false,
        val running: Boolean = false
    )

    companion object {
        private const val TAG = "BridgeConnection"
        private const val CHANNEL = "mac_connection"
        private const val NOTIFICATION_ID = 201
        private const val HEARTBEAT_MILLIS = 15_000L
        private const val PAUSE = "com.macbridge.PAUSE_CONNECTION"
        private val state = MutableStateFlow(ConnectionUI())
        val connectionUI = state.asStateFlow()

        fun startOrRefresh(context: Context) {
            try {
                ContextCompat.startForegroundService(context, Intent(context, BridgeConnectionService::class.java))
            } catch (error: IllegalStateException) {
                Log.w(TAG, "Android deferred the connection service start.", error)
                state.value = ConnectionUI(AndroidSyncClient.SyncStatus(false, "Tap Refresh to reconnect."))
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, BridgeConnectionService::class.java))
        }
    }
}
