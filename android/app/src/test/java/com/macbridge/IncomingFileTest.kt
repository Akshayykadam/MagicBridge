package com.macbridge

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.EOFException

class IncomingFileTest {
    @Test
    fun copiesExactlyTheDeclaredBodyAcrossMultipleReads() {
        val bytes = ByteArray(70_000) { it.toByte() }
        val input = (bytes + byteArrayOf(9)).inputStream()
        val output = ByteArrayOutputStream()

        copyIncomingFile(input, output, bytes.size)

        assertArrayEquals(bytes, output.toByteArray())
        assertArrayEquals(byteArrayOf(9), input.readBytes())
    }

    @Test
    fun rejectsTruncatedAndOversizedTransfers() {
        assertThrows(EOFException::class.java) {
            copyIncomingFile(byteArrayOf(1).inputStream(), ByteArrayOutputStream(), 2)
        }
        assertThrows(IllegalArgumentException::class.java) {
            copyIncomingFile(byteArrayOf().inputStream(), ByteArrayOutputStream(), AndroidSyncClient.MAX_FILE_BYTES + 1)
        }
    }
}
