package com.macbridge.core

import java.security.MessageDigest
import java.time.Instant

sealed class PhotoMediaException(message: String) : Exception(message) {
    data object AccessRevoked : PhotoMediaException("Photo access revoked")
    class AssetNotFound(id: String) : PhotoMediaException("Asset not found: $id")
    data object ExportChecksumMismatch : PhotoMediaException("Exported original checksum mismatch")
    class UnsupportedMediaCommand(cmd: String) : PhotoMediaException("Unsupported media command: $cmd")
}

data class PhotoAsset(
    val id: String,
    val fileName: String,
    val mimeType: String,
    val byteSize: Long,
    val sha256: String,
    val capturedAt: Instant,
    val sourceDevice: String
)

class PhotoGalleryManager {
    var accessGranted: Boolean = true
        private set
    private val assets = linkedMapOf<String, PhotoAsset>()

    fun setAccessGranted(granted: Boolean) {
        accessGranted = granted
        if (!granted) assets.clear()
    }

    fun registerAssets(items: List<PhotoAsset>) {
        if (!accessGranted) return
        items.forEach { assets[it.id] = it.copy(sha256 = it.sha256.lowercase()) }
    }

    fun listAssets(): List<PhotoAsset> {
        if (!accessGranted) return emptyList()
        return assets.values.sortedByDescending { it.capturedAt }
    }

    fun verifyExportedOriginal(assetId: String, data: ByteArray): PhotoAsset {
        if (!accessGranted) throw PhotoMediaException.AccessRevoked
        val asset = assets[assetId] ?: throw PhotoMediaException.AssetNotFound(assetId)
        val actual = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
        if (actual != asset.sha256) throw PhotoMediaException.ExportChecksumMismatch
        return asset
    }
}

enum class MediaCommand { PLAY, PAUSE, NEXT, PREVIOUS }

data class MediaSessionState(
    val packageName: String,
    val appName: String,
    val title: String,
    val artist: String,
    val isPlaying: Boolean,
    val supportsPlayPause: Boolean = true,
    val supportsSkip: Boolean = true
)

class MediaControlManager {
    var currentSession: MediaSessionState? = null
        private set

    fun updateSession(session: MediaSessionState?) {
        currentSession = session
    }

    fun validateCommand(command: MediaCommand): MediaCommand {
        val session = currentSession ?: throw PhotoMediaException.UnsupportedMediaCommand(command.name)
        when (command) {
            MediaCommand.PLAY, MediaCommand.PAUSE -> if (!session.supportsPlayPause) {
                throw PhotoMediaException.UnsupportedMediaCommand(command.name)
            }
            MediaCommand.NEXT, MediaCommand.PREVIOUS -> if (!session.supportsSkip) {
                throw PhotoMediaException.UnsupportedMediaCommand(command.name)
            }
        }
        return command
    }
}
