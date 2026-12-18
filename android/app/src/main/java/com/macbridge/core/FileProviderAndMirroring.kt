package com.macbridge.core

sealed class FileProviderException(message: String) : Exception(message) {
    data object DeviceOffline : FileProviderException("Device offline")
    class ItemNotFound(id: String) : FileProviderException("Item not found: $id")
    class VersionConflict(val expected: String, val actual: String) : FileProviderException("Version conflict")
    data object ReadOnlyMode : FileProviderException("Read-only mode")
}

data class RemoteFileItem(
    val id: String,
    val parentId: String,
    val name: String,
    val isFolder: Boolean,
    val byteSize: Long,
    val contentVersion: String,
    val isCachedLocally: Boolean = false
)

class FileProviderDomainManager {
    var isPhoneOnline: Boolean = false
        private set
    var readOnly: Boolean = true
        private set
    private val items = linkedMapOf<String, RemoteFileItem>()

    fun setPhoneOnline(online: Boolean) {
        isPhoneOnline = online
    }

    fun setReadOnly(value: Boolean) {
        readOnly = value
    }

    fun indexRemoteItems(newItems: List<RemoteFileItem>) {
        newItems.forEach { items[it.id] = it }
    }

    fun enumerateChildren(parentId: String): List<RemoteFileItem> {
        if (!isPhoneOnline) {
            val cached = items.values.filter { it.parentId == parentId && it.isCachedLocally }
            if (cached.isEmpty()) throw FileProviderException.DeviceOffline
            return cached.sortedBy { it.name }
        }
        return items.values.filter { it.parentId == parentId }.sortedBy { it.name }
    }

    fun updateItem(id: String, expectedVersion: String, newVersion: String): RemoteFileItem {
        if (readOnly) throw FileProviderException.ReadOnlyMode
        if (!isPhoneOnline) throw FileProviderException.DeviceOffline
        val existing = items[id] ?: throw FileProviderException.ItemNotFound(id)
        if (existing.contentVersion != expectedVersion) {
            throw FileProviderException.VersionConflict(expectedVersion, existing.contentVersion)
        }
        val updated = existing.copy(contentVersion = newVersion)
        items[id] = updated
        return updated
    }
}

sealed class MirrorSessionState {
    data object Idle : MirrorSessionState()
    data object WaitingForApproval : MirrorSessionState()
    data class Streaming(val width: Int, val height: Int, val fps: Int, val bitrateKbps: Int) : MirrorSessionState()
    data class Interrupted(val reason: String) : MirrorSessionState()
    data object Stopped : MirrorSessionState()
}

class MirroringCoordinator {
    var state: MirrorSessionState = MirrorSessionState.Idle
        private set
    val viewOnly: Boolean = true

    fun requestMirror() {
        state = MirrorSessionState.WaitingForApproval
    }

    fun onUserConsentGranted() {
        if (state != MirrorSessionState.WaitingForApproval) return
        state = MirrorSessionState.Streaming(1080, 2400, 30, 6_000)
    }

    fun onUserConsentDenied() {
        state = MirrorSessionState.Stopped
    }

    fun adaptQuality(p95LatencyMs: Int, droppedFrames: Int) {
        if (state !is MirrorSessionState.Streaming) return
        state = if (p95LatencyMs > 250 || droppedFrames > 5) {
            MirrorSessionState.Streaming(720, 1600, 24, 2_500)
        } else {
            MirrorSessionState.Streaming(1080, 2400, 30, 6_000)
        }
    }

    fun stop() {
        state = MirrorSessionState.Stopped
    }
}
