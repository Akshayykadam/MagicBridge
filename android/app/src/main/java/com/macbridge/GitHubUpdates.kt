package com.macbridge

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

internal object GitHubUpdates {
    const val APK_TYPE = "application/vnd.android.package-archive"
    private const val REPO = "Akshayykadam/MagicBridge"
    private const val APK_NAME = "MagicBridge-android.apk"
    private const val MAX_APK_BYTES = 100L * 1024 * 1024
    private const val MAX_RESPONSE_BYTES = 1024L * 1024
    private val versionPattern = Regex("""v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)""")
    private val downloadHosts = setOf("github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com")
    private val client = OkHttpClient.Builder()
        .followSslRedirects(false)
        .callTimeout(2, TimeUnit.MINUTES)
        .addNetworkInterceptor { chain ->
            val url = chain.request().url
            if (!url.isHttps || url.port != 443 || (url.host != "api.github.com" && url.host !in downloadHosts)) {
                throw IOException("Unexpected update download location")
            }
            chain.proceed(chain.request())
        }
        .build()

    data class Release(val version: String, val url: HttpUrl, val size: Long, val sha256: String)

    internal fun isNewer(candidate: String, installed: String): Boolean {
        fun parts(version: String) = versionPattern.matchEntire(version)?.groupValues?.drop(1)
            ?.mapNotNull(String::toIntOrNull)?.takeIf { it.size == 3 }
        val incoming = parts(candidate) ?: return false
        val current = parts(installed) ?: return false
        for ((a, b) in incoming.zip(current)) {
            if (a != b) return a > b
        }
        return false
    }

    internal fun parseRelease(json: JSONObject, installed: String): Release? {
        val tag = json.getString("tag_name")
        if (json.getBoolean("draft") || json.getBoolean("prerelease") || !isNewer(tag, installed)) return null
        val assets = json.getJSONArray("assets")
        val apk = (0 until assets.length()).map(assets::getJSONObject)
            .singleOrNull { it.optString("name") == APK_NAME }
            ?: throw IOException("The release is missing its Android APK")
        val url = apk.getString("browser_download_url").toHttpUrlOrNull()
        val digest = apk.optString("digest")
        val size = apk.optLong("size")
        if (url == null || !url.isHttps || url.host != "github.com" || url.port != 443 || url.query != null ||
            url.encodedPath != "/$REPO/releases/download/$tag/$APK_NAME" ||
            size !in 1..MAX_APK_BYTES || !Regex("sha256:[0-9a-f]{64}").matches(digest)) {
            throw IOException("Invalid Android release metadata")
        }
        return Release(tag.removePrefix("v"), url, size, digest.removePrefix("sha256:"))
    }

    @Suppress("DEPRECATION")
    fun installedVersion(context: Context): String =
        context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty()

    suspend fun latest(context: Context): Release? = withContext(Dispatchers.IO) {
        val request = Request.Builder().url("https://api.github.com/repos/$REPO/releases/latest")
            .header("Accept", "application/vnd.github+json").build()
        client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) throw IOException("GitHub Releases returned HTTP ${response.code}")
            val source = response.body?.source() ?: throw IOException("No release metadata")
            if (source.request(MAX_RESPONSE_BYTES + 1)) throw IOException("Release metadata too large")
            parseRelease(JSONObject(source.readUtf8()), installedVersion(context))
        }
    }

    suspend fun download(context: Context, release: Release): File = withContext(Dispatchers.IO) {
        val directory = File(context.cacheDir, "updates").apply { mkdirs() }
        val file = File.createTempFile("update-", ".apk", directory)
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            client.newCall(Request.Builder().url(release.url).build()).execute().use { response ->
                val body = response.body
                if (!response.isSuccessful || body == null) throw IOException("Update download failed")
                val length = body.contentLength()
                if (length >= 0 && length != release.size) throw IOException("Unexpected APK size")
                body.byteStream().use { input ->
                    file.outputStream().use { output ->
                        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                        var total = 0L
                        while (true) {
                            ensureActive()
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            if (total > release.size) throw IOException("Unexpected APK size")
                            digest.update(buffer, 0, count)
                            output.write(buffer, 0, count)
                        }
                        if (total != release.size) throw IOException("Incomplete update")
                    }
                }
            }
            val checksum = digest.digest().joinToString("") { "%02x".format(it) }
            if (checksum != release.sha256) throw IOException("Update checksum mismatch")
            verifyApk(context, file, release)
            val apk = File(directory, "MagicBridge-${release.version}.apk")
            java.nio.file.Files.move(file.toPath(), apk.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING)
            directory.listFiles()?.filter { it != apk && it.extension == "apk" }?.forEach { it.delete() }
            apk
        } finally {
            file.delete()
        }
    }

    @Suppress("DEPRECATION")
    private fun verifyApk(context: Context, file: File, release: Release) {
        val manager = context.packageManager
        val installed = manager.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        val apk = manager.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES)
            ?: throw IOException("Invalid update APK")
        val installedSigners = installed.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        val updateSigners = apk.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        if (apk.packageName != context.packageName || apk.versionName != release.version ||
            apk.longVersionCode <= installed.longVersionCode || installedSigners.isEmpty() ||
            updateSigners != installedSigners) {
            throw IOException("The APK is not a signed MagicBridge update")
        }
    }

    fun installIntent(context: Context, file: File): Intent = Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(FileProvider.getUriForFile(context, "${context.packageName}.updates", file), APK_TYPE)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
}
