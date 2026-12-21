package com.macbridge

import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.view.KeyEvent
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

internal object PhonePlayback {
    private fun currentController(context: Context): MediaController? {
        val manager = context.getSystemService(MediaSessionManager::class.java) ?: return null
        val listener = ComponentName(context, MacBridgeNotificationListenerService::class.java)
        val controllers = try {
            manager.getActiveSessions(listener)
        } catch (_: SecurityException) {
            return null
        }
        return controllers.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING }
            ?: controllers.firstOrNull { controller ->
                val state = controller.playbackState ?: return@firstOrNull false
                state.state == PlaybackState.STATE_PAUSED || state.state == PlaybackState.STATE_BUFFERING
            }
    }

    private fun sessionId(controller: MediaController): String =
        "${controller.packageName}:${controller.sessionToken.hashCode()}"

    private fun MediaMetadata.cover(): Bitmap? =
        getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)

    private fun MediaMetadata.coverKey(): String =
        listOf(
            getString(MediaMetadata.METADATA_KEY_MEDIA_ID),
            getString(MediaMetadata.METADATA_KEY_TITLE),
            getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE),
            getString(MediaMetadata.METADATA_KEY_ARTIST),
            getString(MediaMetadata.METADATA_KEY_ALBUM),
            getString(MediaMetadata.METADATA_KEY_ALBUM_ART_URI),
            getString(MediaMetadata.METADATA_KEY_ART_URI),
            getString(MediaMetadata.METADATA_KEY_DISPLAY_ICON_URI)
        ).hashCode().toString()

    fun artwork(context: Context, session: String, key: String): ByteArray? {
        val player = currentController(context)?.takeIf { sessionId(it) == session } ?: return null
        val metadata = player.metadata?.takeIf { it.coverKey() == key } ?: return null
        val bitmap = metadata.cover() ?: return null
        val scale = minOf(1.0, 256.0 / maxOf(bitmap.width, bitmap.height))
        val image = if (scale == 1.0) bitmap else Bitmap.createScaledBitmap(
            bitmap, (bitmap.width * scale).roundToInt().coerceAtLeast(1),
            (bitmap.height * scale).roundToInt().coerceAtLeast(1), true
        )
        val bytes = ByteArrayOutputStream()
        return if (image.compress(Bitmap.CompressFormat.JPEG, 85, bytes)) bytes.toByteArray() else null
    }

    private val MediaController.PlaybackInfo.canAdjustVolume: Boolean
        get() = maxVolume > 0 && (volumeControl == VolumeProvider.VOLUME_CONTROL_ABSOLUTE ||
            volumeControl == VolumeProvider.VOLUME_CONTROL_RELATIVE)

    fun snapshot(context: Context): JSONObject? {
        val player = currentController(context) ?: return null
        val state = player.playbackState ?: return null
        val metadata = player.metadata
        val actions = state.actions
        return JSONObject().apply {
            put("session", sessionId(player))
            put("title", (metadata?.getString(MediaMetadata.METADATA_KEY_TITLE)
                ?: metadata?.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE) ?: "Android media").take(160))
            put("artist", (metadata?.getString(MediaMetadata.METADATA_KEY_ARTIST)
                ?: metadata?.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE) ?: "").take(160))
            metadata?.getString(MediaMetadata.METADATA_KEY_ALBUM)?.trim()
                ?.takeIf { it.isNotEmpty() }?.let { put("album", it.take(160)) }
            if (metadata?.cover() != null) put("artworkKey", metadata.coverKey())
            player.playbackInfo?.takeIf { it.canAdjustVolume }?.let { info ->
                put("volume", JSONObject().apply {
                    put("level", info.currentVolume.coerceIn(0, info.maxVolume))
                    put("maximum", info.maxVolume)
                    put("absolute", info.volumeControl == VolumeProvider.VOLUME_CONTROL_ABSOLUTE)
                })
            }
            put("playing", state.state == PlaybackState.STATE_PLAYING || state.state == PlaybackState.STATE_BUFFERING)
            put("canPlay", actions and (PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PLAY_PAUSE) != 0L)
            put("canPause", actions and (PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE) != 0L)
            put("canPrevious", actions and PlaybackState.ACTION_SKIP_TO_PREVIOUS != 0L)
            put("canNext", actions and PlaybackState.ACTION_SKIP_TO_NEXT != 0L)
        }
    }

    fun volume(context: Context, session: String, command: String, level: Int?): Boolean {
        val player = currentController(context)?.takeIf { sessionId(it) == session } ?: return false
        val info = player.playbackInfo?.takeIf { it.canAdjustVolume } ?: return false
        when (command) {
            "volume" -> {
                if (info.volumeControl != VolumeProvider.VOLUME_CONTROL_ABSOLUTE ||
                    level == null || level !in 0..info.maxVolume) return false
                player.setVolumeTo(level, 0)
            }
            "volume-up" -> player.adjustVolume(AudioManager.ADJUST_RAISE, 0)
            "volume-down" -> player.adjustVolume(AudioManager.ADJUST_LOWER, 0)
            else -> return false
        }
        return true
    }

    fun control(context: Context, session: String, command: String): Boolean {
        val player = currentController(context)?.takeIf { sessionId(it) == session } ?: return false
        val state = player.playbackState ?: return false
        val transport = player.transportControls
        when (command) {
            "previous" -> {
                if (state.actions and PlaybackState.ACTION_SKIP_TO_PREVIOUS == 0L) return false
                transport.skipToPrevious()
            }
            "next" -> {
                if (state.actions and PlaybackState.ACTION_SKIP_TO_NEXT == 0L) return false
                transport.skipToNext()
            }
            "play", "pause" -> {
                val play = command == "play"
                val playing = state.state == PlaybackState.STATE_PLAYING || state.state == PlaybackState.STATE_BUFFERING
                if (play == playing) return true
                val action = if (play) PlaybackState.ACTION_PLAY else PlaybackState.ACTION_PAUSE
                if (state.actions and action != 0L) {
                    if (play) transport.play() else transport.pause()
                } else {
                    if (state.actions and PlaybackState.ACTION_PLAY_PAUSE == 0L) return false
                    val code = KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
                    val handled = player.dispatchMediaButtonEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
                    player.dispatchMediaButtonEvent(KeyEvent(KeyEvent.ACTION_UP, code))
                    return handled
                }
            }
            else -> return false
        }
        return true
    }
}
