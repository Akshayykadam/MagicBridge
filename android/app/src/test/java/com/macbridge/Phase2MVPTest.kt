package com.macbridge

import com.macbridge.core.*
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

class Phase2MVPTest {

    @Test
    fun chunkedTransferResumeAndChecksum() {
        val dir = Files.createTempDirectory("macbridge-android-tx").toFile()
        try {
            val payload = ByteArray(250_000) { (it % 251).toByte() }
            val expectedHash = MessageDigest.getInstance("SHA-256")
                .digest(payload)
                .joinToString("") { "%02x".format(it) }

            val manager = FileTransferManager(dir)
            val offer = TransferOffer(
                transferId = "tx-1",
                fileName = "video.mp4",
                byteSize = payload.size.toLong(),
                sha256 = expectedHash
            )
            manager.acceptIncomingOffer(offer, fromPeerAuthorized = true)

            val part1 = payload.copyOfRange(0, 100_000)
            val r1 = manager.appendChunk("tx-1", 0L, part1)
            assertEquals(100_000L, r1.bytesTransferred)

            manager.pauseTransfer("tx-1")
            val resumeAt = manager.resumeOffset("tx-1")
            assertEquals(100_000L, resumeAt)

            val part2 = payload.copyOfRange(resumeAt.toInt(), payload.size)
            manager.appendChunk("tx-1", resumeAt, part2)

            val completed = manager.finalizeIncoming("tx-1")
            assertEquals(TransferState.COMPLETED, completed.state)
            assertArrayEquals(payload, completed.destinationFile!!.readBytes())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun rejectsTraversalUnauthorizedSpaceAndBadChecksum() {
        val dir = Files.createTempDirectory("macbridge-android-sec").toFile()
        try {
            val manager = FileTransferManager(dir) { 1_000L }

            assertThrows(TransferException.PathTraversalDetected::class.java) {
                manager.acceptIncomingOffer(
                    TransferOffer("t1", "../../etc/passwd", 10L, "abc"),
                    fromPeerAuthorized = true
                )
            }
            assertThrows(TransferException.UnauthorizedPeer::class.java) {
                manager.acceptIncomingOffer(
                    TransferOffer("t2", "note.txt", 10L, "abc"),
                    fromPeerAuthorized = false
                )
            }
            assertThrows(TransferException.InsufficientDiskSpace::class.java) {
                manager.acceptIncomingOffer(
                    TransferOffer("t3", "big.bin", 5_000L, "abc"),
                    fromPeerAuthorized = true
                )
            }

            manager.acceptIncomingOffer(TransferOffer("t4", "doc.txt", 5L, "deadbeef"), fromPeerAuthorized = true)
            manager.appendChunk("t4", 0L, "hello".toByteArray())
            assertThrows(TransferException.ChecksumMismatch::class.java) {
                manager.finalizeIncoming("t4")
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun clipboardDeduplicationAndUrlValidation() {
        val coordinator = ClipboardCoordinator()
        assertFalse(coordinator.historyEnabled)

        assertNotNull(coordinator.receiveOffer("o1", "https://example.com", isSensitive = false))
        assertTrue(coordinator.items.isEmpty())
        assertNull(coordinator.receiveOffer("o1", "https://example.com", isSensitive = false))

        coordinator.setHistoryEnabled(true)
        coordinator.receiveOffer("o2", "otp-9999", isSensitive = true)
        assertTrue(coordinator.items.isEmpty())

        coordinator.receiveOffer("o3", "hello", isSensitive = false)
        assertEquals(1, coordinator.items.size)

        assertNotNull(LinkValidator.validateExternalUrl("https://android.com"))
        assertNull(LinkValidator.validateExternalUrl("javascript:alert(1)"))
        assertNull(LinkValidator.validateExternalUrl("file:///etc/passwd"))
    }
}
