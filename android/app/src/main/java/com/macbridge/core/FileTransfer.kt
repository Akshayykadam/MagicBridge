package com.macbridge.core

import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID

sealed class TransferException(message: String) : Exception(message) {
    class InvalidFileName(name: String) : TransferException("Invalid file name: $name")
    class PathTraversalDetected(name: String) : TransferException("Path traversal detected: $name")
    class InvalidByteSize(size: Long) : TransferException("Invalid byte size: $size")
    class InsufficientDiskSpace(val required: Long, val available: Long) : TransferException("Insufficient disk space")
    class ChecksumMismatch(val expected: String, val actual: String) : TransferException("Checksum mismatch")
    class TransferNotFound(id: String) : TransferException("Transfer not found: $id")
    class TransferCancelled(id: String) : TransferException("Transfer cancelled: $id")
    class UnauthorizedPeer(id: String) : TransferException("Unauthorized peer: $id")
    class InvalidOffset(offset: Long) : TransferException("Invalid offset: $offset")
}

enum class TransferDirection { INCOMING, OUTGOING }
enum class TransferState { PENDING, ACTIVE, PAUSED, COMPLETED, CANCELLED, FAILED }

data class TransferOffer(
    val transferId: String = UUID.randomUUID().toString(),
    val fileName: String,
    val byteSize: Long,
    val sha256: String,
    val mimeType: String = "application/octet-stream",
    val chunkSize: Int = 65_536
)

data class TransferRecord(
    val id: String,
    val fileName: String,
    val byteSize: Long,
    val bytesTransferred: Long,
    val direction: TransferDirection,
    val state: TransferState,
    val destinationFile: File? = null,
    val errorReason: String? = null
)

object FileNameSanitizer {
    fun sanitize(rawName: String): String {
        if (rawName.contains('\u0000') || rawName.contains("..") || rawName.contains('/') || rawName.contains('\\')) {
            throw TransferException.PathTraversalDetected(rawName)
        }
        val cleaned = rawName.trim().filter { !it.isISOControl() }
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
            throw TransferException.InvalidFileName(rawName)
        }
        return cleaned
    }

    fun uniqueDestinationFile(directory: File, fileName: String): File {
        val safeName = sanitize(fileName)
        val baseCanonical = directory.canonicalFile
        var candidate = File(baseCanonical, safeName).canonicalFile
        if (!candidate.path.startsWith(baseCanonical.path + File.separator)) {
            throw TransferException.PathTraversalDetected(fileName)
        }
        if (!candidate.exists()) return candidate

        val dotIndex = safeName.lastIndexOf('.')
        val stem = if (dotIndex > 0) safeName.substring(0, dotIndex) else safeName
        val ext = if (dotIndex > 0) safeName.substring(dotIndex) else ""
        var index = 1
        while (true) {
            candidate = File(baseCanonical, "$stem ($index)$ext").canonicalFile
            if (!candidate.exists()) return candidate
            index++
        }
    }
}

class FileTransferManager(
    private val downloadDirectory: File,
    private val freeSpaceProvider: (File) -> Long = { it.usableSpace }
) {
    private val records = linkedMapOf<String, TransferRecord>()
    private val partFiles = mutableMapOf<String, File>()
    private val finalFiles = mutableMapOf<String, File>()
    private val expectedHashes = mutableMapOf<String, String>()

    fun acceptIncomingOffer(offer: TransferOffer, fromPeerAuthorized: Boolean): TransferRecord {
        if (!fromPeerAuthorized) throw TransferException.UnauthorizedPeer(offer.transferId)
        if (offer.byteSize < 0) throw TransferException.InvalidByteSize(offer.byteSize)

        if (!downloadDirectory.exists()) downloadDirectory.mkdirs()
        val available = freeSpaceProvider(downloadDirectory)
        if (offer.byteSize > available) {
            throw TransferException.InsufficientDiskSpace(offer.byteSize, available)
        }

        val finalFile = FileNameSanitizer.uniqueDestinationFile(downloadDirectory, offer.fileName)
        val partFile = File(downloadDirectory, ".${offer.transferId}.part")
        if (!partFile.exists()) partFile.createNewFile()

        val record = TransferRecord(
            id = offer.transferId,
            fileName = finalFile.name,
            byteSize = offer.byteSize,
            bytesTransferred = 0L,
            direction = TransferDirection.INCOMING,
            state = TransferState.ACTIVE
        )
        records[offer.transferId] = record
        partFiles[offer.transferId] = partFile
        finalFiles[offer.transferId] = finalFile
        expectedHashes[offer.transferId] = offer.sha256.lowercase()
        return record
    }

    fun appendChunk(transferId: String, offset: Long, bytes: ByteArray): TransferRecord {
        val record = records[transferId] ?: throw TransferException.TransferNotFound(transferId)
        val partFile = partFiles[transferId] ?: throw TransferException.TransferNotFound(transferId)
        if (record.state == TransferState.CANCELLED) throw TransferException.TransferCancelled(transferId)
        if (offset != record.bytesTransferred) throw TransferException.InvalidOffset(offset)

        FileOutputStream(partFile, true).use { it.write(bytes) }
        val updated = record.copy(
            bytesTransferred = record.bytesTransferred + bytes.size,
            state = TransferState.ACTIVE
        )
        records[transferId] = updated
        return updated
    }

    fun pauseTransfer(transferId: String): TransferRecord {
        val record = records[transferId] ?: throw TransferException.TransferNotFound(transferId)
        val updated = record.copy(state = TransferState.PAUSED)
        records[transferId] = updated
        return updated
    }

    fun resumeOffset(transferId: String): Long =
        records[transferId]?.bytesTransferred ?: throw TransferException.TransferNotFound(transferId)

    fun cancelTransfer(transferId: String) {
        val record = records[transferId] ?: throw TransferException.TransferNotFound(transferId)
        records[transferId] = record.copy(state = TransferState.CANCELLED)
        partFiles[transferId]?.delete()
    }

    fun finalizeIncoming(transferId: String): TransferRecord {
        val record = records[transferId] ?: throw TransferException.TransferNotFound(transferId)
        val partFile = partFiles[transferId] ?: throw TransferException.TransferNotFound(transferId)
        val finalFile = finalFiles[transferId] ?: throw TransferException.TransferNotFound(transferId)
        val expected = expectedHashes[transferId] ?: throw TransferException.TransferNotFound(transferId)

        val actual = computeSha256(partFile)
        if (actual != expected) {
            records[transferId] = record.copy(state = TransferState.FAILED, errorReason = "Checksum mismatch")
            partFile.delete()
            throw TransferException.ChecksumMismatch(expected, actual)
        }

        if (finalFile.exists()) finalFile.delete()
        if (!partFile.renameTo(finalFile)) {
            partFile.copyTo(finalFile, overwrite = true)
            partFile.delete()
        }
        val completed = record.copy(state = TransferState.COMPLETED, destinationFile = finalFile)
        records[transferId] = completed
        return completed
    }

    fun history(): List<TransferRecord> = records.values.toList()

    companion object {
        fun computeSha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(65_536)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    digest.update(buffer, 0, read)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
