package com.macbridge

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.util.Locale

internal fun saveIncomingFile(
    context: Context,
    name: String,
    input: InputStream,
    length: Int,
    canReceive: () -> Boolean
) {
    val resolver = context.contentResolver
    val extension = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
    val values = ContentValues().apply {
        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
        put(MediaStore.MediaColumns.MIME_TYPE,
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream")
        put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/MagicBridge")
        put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
    val uri = checkNotNull(resolver.insert(collection, values))
    try {
        checkNotNull(resolver.openOutputStream(uri, "w")).use { output ->
            copyIncomingFile(input, output, length)
        }
        check(canReceive())
        val published = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
        check(resolver.update(uri, published, null, null) == 1)
    } catch (error: Exception) {
        runCatching { resolver.delete(uri, null, null) }
        throw error
    }
    val savedName = runCatching {
        resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    }.getOrNull() ?: name
    BridgeActivityHistory.add(savedName, "Received from Mac · Downloads/MagicBridge")
}

internal fun copyIncomingFile(input: InputStream, output: OutputStream, length: Int) {
    require(length in 0..AndroidSyncClient.MAX_FILE_BYTES)
    val buffer = ByteArray(32 * 1024)
    var remaining = length
    while (remaining > 0) {
        val count = input.read(buffer, 0, minOf(buffer.size, remaining))
        if (count == -1) throw EOFException("The transfer ended before the whole file arrived.")
        output.write(buffer, 0, count)
        remaining -= count
    }
}
