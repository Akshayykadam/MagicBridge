package com.macbridge

import com.macbridge.core.PairingQRPayload
import com.macbridge.core.FileNameSanitizer
import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.util.Size
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.io.File
import java.io.InputStream
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.TimeUnit

object AndroidSyncClient {
    data class SyncStatus(val online: Boolean, val message: String, val needsPairing: Boolean = false)
    private data class Peer(val host: String, val port: Int, val token: String)
    private val syncLock = Mutex()
    const val MAX_FILE_BYTES = 18_000_000
    const val PREFS = "macbridge_ftue"
    const val SESSION = "nearspan_session"
    const val SHARE_MEDIA = "share_media"
    const val SHARE_NOTIFICATIONS = "share_notifications"

    private val client = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .callTimeout(30, TimeUnit.SECONDS)
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(10, TimeUnit.SECONDS)
        .writeTimeout(15, TimeUnit.SECONDS)
        .build()

    @Volatile
    var connectionActive = false
        private set

    private val mediaLock = Any()
    private var mediaServer: ServerSocket? = null
    private var mediaKey: String? = null
    private val photoServerExecutor = ThreadPoolExecutor(
        5, 5, 0, TimeUnit.SECONDS, ArrayBlockingQueue(16)
    )

    fun setConnectionActive(active: Boolean) = synchronized(mediaLock) {
        connectionActive = active
        if (!active) stopSharingMedia()
    }

    private fun stopSharingMedia() = synchronized(mediaLock) {
        mediaKey = null
        mediaServer?.close()
        mediaServer = null
    }

    private fun mediaURL(context: Context, ip: String): String? = synchronized(mediaLock) {
        if (!connectionActive || macEndpoint(context) == null) return null
        if (mediaServer == null) {
            val server = runCatching { ServerSocket(0) }.getOrNull() ?: return null
            val key = UUID.randomUUID().toString()
            mediaServer = server
            mediaKey = key
            val app = context.applicationContext
            photoServerExecutor.execute {
                while (!server.isClosed) {
                    val socket = runCatching { server.accept() }.getOrNull() ?: break
                    try {
                        photoServerExecutor.execute {
                            runCatching {
                                socket.use {
                                    it.soTimeout = 3_000
                                    serveMedia(app, it, key, server)
                                }
                            }
                        }
                    } catch (_: java.util.concurrent.RejectedExecutionException) {
                        socket.close()
                    }
                }
            }
        }
        "http://$ip:${mediaServer?.localPort}/$mediaKey"
    }

    private fun serveMedia(context: Context, socket: Socket, key: String, server: ServerSocket) {
        val input = socket.getInputStream().buffered()
        val request = input.readHttpLine(8_192)?.split(" ") ?: return
        val prefix = "/$key/"
        val target = request.getOrNull(1).orEmpty()
        if (request.size != 3 || request[2] != "HTTP/1.1" || !target.startsWith(prefix) ||
            server.isClosed || !RequiredAccess.granted(context)) return
        val peer = macEndpoint(context) ?: return
        val path = target.removePrefix(prefix)
        fun canControlFromMac(): Boolean =
            connectionActive && !server.isClosed && macEndpoint(context) == peer && RequiredAccess.granted(context) &&
                socket.inetAddress.hostAddress == peer.host

        if (path == "playback" || path.startsWith("playback/")) {
            val out = socket.getOutputStream()
            if (!canControlFromMac()) {
                out.sendEmptyResponse("403 Forbidden")
                return
            }
            servePlayback(context, out, request[0], path)
            return
        }
        if (request[0] == "POST" && path.startsWith("receive?name=")) {
            serveIncomingUpload(context, socket, input, path.substringAfter('='), ::canControlFromMac)
            return
        }
        if (request[0] != "GET" || !prefs(context).getBoolean(SHARE_MEDIA, false)) return
        val pathParameter = path.substringAfter("?path=", "").let { URLDecoder.decode(it, "UTF-8").trim('/') }
        val out = socket.getOutputStream()
        fun stream(type: String, input: InputStream) {
            input.use {
                out.write("HTTP/1.1 200 OK\r\nContent-Type: $type\r\nConnection: close\r\n\r\n".toByteArray())
                it.copyTo(out)
                out.flush()
            }
        }
        when (path.substringBefore('?').substringBefore('/')) {
            "thumb", "photo" -> {
                val id = path.substringAfter('/').toLongOrNull()
                val uri = id?.let { ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, it) }
                if (uri != null) {
                    if (path.startsWith("thumb/")) {
                        createThumbnailBytes(context, uri)?.let { stream("image/jpeg", it.inputStream()); return }
                    } else {
                        context.contentResolver.openInputStream(uri)?.let { stream("application/octet-stream", it); return }
                    }
                }
            }
            "browse" -> {
                stream("application/json", browseDirectoryJson(pathParameter).byteInputStream())
                return
            }
            "file" -> {
                val root = Environment.getExternalStorageDirectory().canonicalFile
                val file = sharedPath(root, pathParameter)
                if (file?.isFile == true) {
                    stream("application/octet-stream", file.inputStream())
                    return
                }
            }
        }
        out.sendEmptyResponse("404 Not Found")
    }

    private fun servePlayback(context: Context, output: OutputStream, method: String, path: String) {
        val command = path.substringBefore('?').substringAfter('/')
        val parameters = path.substringAfter('?', "").split('&')
        fun parameter(name: String): String = runCatching {
            val value = parameters.firstOrNull { it.startsWith("$name=") }?.substringAfter('=').orEmpty()
            URLDecoder.decode(value, "UTF-8")
        }.getOrDefault("")

        fun respond(type: String, bytes: ByteArray) {
            output.write("HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: ${bytes.size}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".toByteArray())
            output.write(bytes)
            output.flush()
        }

        when {
            method == "GET" && path == "playback" -> {
                val snapshot = PhonePlayback.snapshot(context)?.toString()?.toByteArray(Charsets.UTF_8)
                if (snapshot == null) output.sendEmptyResponse("204 No Content")
                else respond("application/json", snapshot)
            }
            method == "GET" && command == "artwork" -> {
                val artwork = runCatching {
                    PhonePlayback.artwork(context, parameter("session"), parameter("artwork"))
                }.getOrNull()
                if (artwork == null) output.sendEmptyResponse("404 Not Found")
                else respond("image/jpeg", artwork)
            }
            method == "POST" && path.startsWith("playback/") -> {
                val success = runCatching {
                    val session = parameter("session")
                    when (command) {
                        "volume", "volume-up", "volume-down" ->
                            PhonePlayback.volume(context, session, command, parameter("level").toIntOrNull())
                        else -> PhonePlayback.control(context, session, command)
                    }
                }.getOrDefault(false)
                output.sendEmptyResponse(if (success) "204 No Content" else "409 Conflict")
            }
            else -> output.sendEmptyResponse("404 Not Found")
        }
    }

    private fun serveIncomingUpload(
        context: Context, socket: Socket, input: InputStream, encodedName: String, canReceive: () -> Boolean
    ) {
        val output = socket.getOutputStream()
        if (!canReceive()) {
            output.sendEmptyResponse("403 Forbidden")
            return
        }
        val headers = readUploadHeaders(input)
        val length = headers?.get("content-length")?.toIntOrNull()
        val name = runCatching {
            val decoded = URLDecoder.decode(encodedName, "UTF-8")
            FileNameSanitizer.sanitize(decoded).takeIf { it.toByteArray(Charsets.UTF_8).size <= 255 }
        }.getOrNull()
        if (headers == null || length == null || length < 0 || headers.containsKey("transfer-encoding") || name == null) {
            output.sendEmptyResponse("400 Bad Request")
            return
        }
        if (length > MAX_FILE_BYTES) {
            output.sendEmptyResponse("413 Payload Too Large")
            return
        }

        if (headers["expect"]?.equals("100-continue", ignoreCase = true) == true) {
            output.write("HTTP/1.1 100 Continue\r\n\r\n".toByteArray())
            output.flush()
        }
        val saved = runCatching { saveIncomingFile(context, name, input, length, canReceive) }.isSuccess
        output.sendEmptyResponse(if (saved) "201 Created" else "500 Internal Server Error")
    }

    private fun readUploadHeaders(input: InputStream): Map<String, String>? {
        val headers = mutableMapOf<String, String>()
        var remaining = 8_192
        while (remaining > 2) {
            val line = input.readHttpLine(remaining) ?: return null
            if (line.isEmpty()) return headers
            remaining -= line.length + 2
            val parts = line.split(':', limit = 2)
            if (parts.size != 2 || headers.put(parts[0].trim().lowercase(), parts[1].trim()) != null) return null
        }
        return null
    }

    private fun InputStream.readHttpLine(limit: Int): String? {
        val line = StringBuilder()
        repeat(limit) {
            val byte = read()
            if (byte == -1) return null
            if (byte == 10) return line.toString().removeSuffix("\r")
            line.append(byte.toChar())
        }
        return null
    }

    private fun OutputStream.sendEmptyResponse(status: String) {
        write("HTTP/1.1 $status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
        flush()
    }

    private val sharedRoots = setOf("DCIM", "Pictures", "Download", "Documents")

    private fun sharedPath(root: File, path: String): File? {
        val parts = path.split('/')
        if (parts.firstOrNull() !in sharedRoots || parts.any { it.isEmpty() || it.startsWith('.') }) return null
        val target = File(root, path).canonicalFile
        return target.takeIf { it.toRelativeString(root).substringBefore('/') in sharedRoots }
    }

    private fun browseDirectoryJson(relPath: String): String {
        val rootDir = Environment.getExternalStorageDirectory()?.canonicalFile
        val entries = JSONArray()
        if (rootDir != null) {
            val target = if (relPath.isEmpty()) rootDir else sharedPath(rootDir, relPath)
            if (target != null) {
                val children = target.listFiles()
                    ?.filter { !it.name.startsWith(".") && (relPath.isNotEmpty() || it.name in sharedRoots) }
                    ?.sortedWith(compareBy<File> { !it.isDirectory }.thenBy { it.name.lowercase() })
                    ?: emptyList()
                for (child in children.take(150)) {
                    val childRel = if (relPath.isEmpty()) child.name else "$relPath/${child.name}"
                    entries.put(JSONObject().apply {
                        put("name", child.name)
                        put("relativePath", childRel)
                        put("isFolder", child.isDirectory)
                        put("byteSize", if (child.isFile) child.length() else 0L)
                    })
                }
            }
        }
        return JSONObject().apply {
            put("path", relPath)
            put("items", entries)
        }.toString()
    }

    private fun localAddressFor(peer: Peer): String? = runCatching {
        DatagramSocket().use { socket ->
            socket.connect(InetAddress.getByName(peer.host), peer.port)
            (socket.localAddress as? Inet4Address)?.takeUnless { it.isAnyLocalAddress }?.hostAddress
        }
    }.getOrNull()

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun macEndpoint(context: Context): Peer? {
        val prefs = prefs(context)
        val token = prefs.getString(SESSION, null) ?: return null
        val host = prefs.getString("paired_mac_endpoint", null) ?: return null
        return Peer(host, prefs.getInt("paired_mac_port", 0), token)
    }

    private fun request(host: String, port: Int, path: String, json: String, token: String? = null): Request {
        val url = HttpUrl.Builder().scheme("http").host(host).port(port).encodedPath(path).build()
        return Request.Builder().url(url)
            .apply { if (token != null) header("Authorization", "Bearer $token") }
            .post(json.toRequestBody("application/json".toMediaType())).build()
    }

    suspend fun pair(context: Context, invitation: PairingQRPayload): Result<Unit> = withContext(Dispatchers.IO) {
        runCatching {
            check(RequiredAccess.granted(context)) { "Allow photo and notification access before pairing." }
            val payload = JSONObject().apply {
                put("token", invitation.token)
                put("deviceId", Build.DEVICE)
                put("deviceName", Build.MODEL)
            }.toString()
            val pairingRequest = request(invitation.endpoint, invitation.port, "/pair", payload)
            val token = client.newCall(pairingRequest).execute().use { response ->
                if (response.code == 403) error("That code expired or was used. Refresh it on your Mac.")
                if (!response.isSuccessful) error("The Mac didn’t accept the pairing request.")
                val session = JSONObject(response.body?.string().orEmpty()).optString("session")
                check(session.isNotBlank()) { "Update MagicBridge on your Mac and try again." }
                session
            }
            stopSharingMedia()
            prefs(context).edit().putString("paired_mac_name", invitation.deviceName)
                .putString("paired_mac_endpoint", invitation.endpoint).putInt("paired_mac_port", invitation.port)
                .putString(SESSION, token).putBoolean(SHARE_MEDIA, false)
                .putBoolean(SHARE_NOTIFICATIONS, false).putBoolean("ftue_completed", true).apply()
        }
    }

    suspend fun unpair(context: Context): Boolean = withContext(Dispatchers.IO) {
        val peer = macEndpoint(context)
        prefs(context).edit().remove(SESSION).remove("paired_mac_name").remove("paired_mac_endpoint")
            .remove("paired_mac_port").remove("ftue_completed").remove(SHARE_MEDIA).remove(SHARE_NOTIFICATIONS).apply()
        stopSharingMedia()
        val outcome = peer?.let { post(it, "/unpair", "{}") }
        outcome != null && (outcome == 401 || outcome in 200..299)
    }

    private fun post(peer: Peer, path: String, json: String): Int = runCatching {
        val outbound = request(peer.host, peer.port, path, json, peer.token)
        client.newCall(outbound).execute().use { it.code }
    }.getOrDefault(0)

    fun postJson(context: Context, path: String, json: String): Boolean =
        macEndpoint(context)?.let { post(it, path, json) in 200..299 } ?: false

    suspend fun sendText(context: Context, text: String): Boolean = withContext(Dispatchers.IO) {
        postJson(context, "/clipboard", JSONObject().put("text", text).toString())
    }

    suspend fun syncAll(context: Context): SyncStatus = withContext(Dispatchers.IO) {
        syncLock.withLock { syncPeer(context) }
    }

    private fun syncPeer(context: Context): SyncStatus {
        val peer = macEndpoint(context) ?: return SyncStatus(false, "Pair with a Mac to start.")
        val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val battery = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)?.coerceIn(0, 100) ?: 0
        val charging = bm?.isCharging ?: false

        val shareMedia = prefs(context).getBoolean(SHARE_MEDIA, false)
        val mediaBase = localAddressFor(peer)?.let { mediaURL(context, it) }
        val fileBaseUrl = mediaBase.takeIf { shareMedia }

        val statusJson = JSONObject().apply {
            put("deviceId", Build.DEVICE ?: "android-device")
            put("deviceName", Build.MODEL ?: "Android Phone")
            put("battery", battery)
            put("charging", charging)
            put("fileBaseUrl", fileBaseUrl ?: JSONObject.NULL)
            put("receiveBaseUrl", mediaBase ?: JSONObject.NULL)
        }.toString()
        return when (post(peer, "/status", statusJson)) {
            in 200..299 -> {
                if (fileBaseUrl == null || syncRecentPhotos(context, peer, fileBaseUrl)) {
                    SyncStatus(true, "Connected over Wi-Fi")
                } else {
                    SyncStatus(true, "Connected · Photo refresh failed")
                }
            }
            401 -> {
                stopSharingMedia()
                SyncStatus(false, "Pair again using a fresh code on your Mac.", needsPairing = true)
            }
            else -> SyncStatus(false, "Mac unavailable. Open MagicBridge and check Wi-Fi.")
        }
    }

    private fun syncRecentPhotos(context: Context, peer: Peer, fileBaseUrl: String): Boolean {
        val photosArray = JSONArray()
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME
        )
        val sortOrder = "${MediaStore.Images.Media.DATE_ADDED} DESC"
        try {
            context.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                null,
                null,
                sortOrder
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
                val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
                val bucketCol = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
                while (photosArray.length() < 150 && cursor.moveToNext()) {
                    val id = cursor.getLong(idCol)
                    val name = cursor.getString(nameCol) ?: "photo_$id.jpg"
                    val mime = cursor.getString(mimeCol) ?: "image/jpeg"
                    val size = cursor.getLong(sizeCol)
                    val bucket = if (bucketCol >= 0) (cursor.getString(bucketCol) ?: "Other") else "Other"
                    photosArray.put(JSONObject().apply {
                        put("id", id.toString())
                        put("fileName", name)
                        put("mimeType", mime)
                        put("byteSize", size)
                        put("bucketName", bucket)
                    })
                }
            }
        } catch (_: SecurityException) {
            // File sharing can be on while Android photo access is off.
        } catch (_: RuntimeException) {
            return false
        }

        val payload = JSONObject().put("photoBaseUrl", fileBaseUrl).put("photos", photosArray)
        return post(peer, "/photos", payload.toString()) in 200..299
    }

    private fun createThumbnailBytes(context: Context, uri: Uri): ByteArray? = runCatching {
        val image = context.contentResolver.loadThumbnail(uri, Size(400, 400), null)
        try {
            ByteArrayOutputStream().use {
                check(image.compress(Bitmap.CompressFormat.JPEG, 82, it))
                it.toByteArray()
            }
        } finally {
            image.recycle()
        }
    }.getOrNull()

    private fun readUpload(input: InputStream): ByteArray {
        val buffer = ByteArray(32 * 1024)
        val output = ByteArrayOutputStream()
        var total = 0
        while (true) {
            val count = input.read(buffer, 0, minOf(buffer.size, MAX_FILE_BYTES - total + 1))
            if (count == -1) return output.toByteArray()
            total += count
            require(total <= MAX_FILE_BYTES) { "Choose a file up to 18 MB." }
            output.write(buffer, 0, count)
        }
    }

    suspend fun uploadUriToMac(context: Context, uri: Uri): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val peer = macEndpoint(context) ?: error("Pair with a Mac first.")
            var fileName = "shared_file"
            context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIdx >= 0 && cursor.moveToFirst()) {
                    fileName = cursor.getString(nameIdx) ?: fileName
                }
            }
            val bytes = context.contentResolver.openInputStream(uri)?.use(::readUpload)
                ?: error("Couldn’t read the selected file.")
            val payload = JSONObject().apply {
                put("fileName", fileName)
                put("dataBase64", Base64.encodeToString(bytes, Base64.NO_WRAP))
            }.toString()
            if (post(peer, "/files/upload", payload) !in 200..299) {
                error("The file couldn’t be saved. Check the Mac and try again.")
            }
            fileName
        }
    }
}
