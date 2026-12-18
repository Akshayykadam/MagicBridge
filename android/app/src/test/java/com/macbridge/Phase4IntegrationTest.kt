package com.macbridge

import com.macbridge.core.*
import org.junit.Assert.*
import org.junit.Test

class Phase4IntegrationTest {

    @Test
    fun fileProviderOfflineCacheAndVersionConflicts() {
        val fp = FileProviderDomainManager()
        fp.indexRemoteItems(
            listOf(
                RemoteFileItem("f1", "DCIM", "IMG_1.jpg", false, 1024L, "v1", isCachedLocally = true),
                RemoteFileItem("f2", "DCIM", "IMG_2.jpg", false, 2048L, "v1", isCachedLocally = false)
            )
        )

        assertEquals(listOf("f1"), fp.enumerateChildren("DCIM").map { it.id })

        fp.setPhoneOnline(true)
        assertEquals(2, fp.enumerateChildren("DCIM").size)

        assertThrows(FileProviderException.ReadOnlyMode::class.java) {
            fp.updateItem("f1", "v1", "v2")
        }

        fp.setReadOnly(false)
        val updated = fp.updateItem("f1", "v1", "v2")
        assertEquals("v2", updated.contentVersion)

        assertThrows(FileProviderException.VersionConflict::class.java) {
            fp.updateItem("f1", "v1", "v3")
        }
    }

    @Test
    fun mirroringConsentAndAdaptiveQuality() {
        val mirror = MirroringCoordinator()
        assertTrue(mirror.viewOnly)

        mirror.onUserConsentGranted()
        assertEquals(MirrorSessionState.Idle, mirror.state)

        mirror.requestMirror()
        assertEquals(MirrorSessionState.WaitingForApproval, mirror.state)

        mirror.onUserConsentGranted()
        assertEquals(MirrorSessionState.Streaming(1080, 2400, 30, 6_000), mirror.state)

        mirror.adaptQuality(p95LatencyMs = 300, droppedFrames = 7)
        assertEquals(MirrorSessionState.Streaming(720, 1600, 24, 2_500), mirror.state)

        mirror.stop()
        assertEquals(MirrorSessionState.Stopped, mirror.state)
    }
}
