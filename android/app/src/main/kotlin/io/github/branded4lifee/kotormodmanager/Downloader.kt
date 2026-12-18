package io.github.branded4lifee.kotormodmanager

import android.content.Context
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/** Downloads a mod archive to the app's cache, over HTTPS only. */
object Downloader {

    fun download(
        context: Context,
        url: String,
        name: String,
        cancelled: () -> Boolean = { false },
        progress: (Long, Long) -> Unit,
    ): File {
        require(url.startsWith("https://")) { "Only secure (https) downloads are allowed" }
        // Keep only a plain file name, so a name can't point outside the cache folder.
        val safe = name.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[^A-Za-z0-9 ._()\\[\\]-]"), "_").trim('.', ' ').ifBlank { "mod.zip" }
        val dir = File(context.cacheDir, "downloads").apply { mkdirs() }
        val out = File(dir, safe)
        var connection = URL(url).openConnection() as HttpURLConnection
        var redirects = 0
        while (true) {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 20_000
            connection.readTimeout = 60_000
            connection.setRequestProperty("User-Agent", "KOTOR Mod Manager")
            val code = connection.responseCode
            if (code in 300..399 && redirects < 5) {
                val next = connection.getHeaderField("Location") ?: break
                val target = URL(URL(connection.url, next).toString())
                connection.disconnect()
                require(target.protocol == "https") { "The download moved to an address that isn't secure" }
                connection = target.openConnection() as HttpURLConnection
                redirects++
                continue
            }
            if (code !in 200..299) {
                connection.disconnect()
                throw IllegalStateException("The download failed (server answered $code)")
            }
            break
        }
        try {
            val total = connection.contentLengthLong
            var done = 0L
            var lastReport = 0L
            connection.inputStream.use { input ->
                out.outputStream().use { output ->
                    val buffer = ByteArray(1 shl 16)
                    while (true) {
                        if (cancelled()) throw DownloadService.CancelledException()
                        val n = input.read(buffer)
                        if (n < 0) break
                        output.write(buffer, 0, n)
                        done += n
                        val now = System.currentTimeMillis()
                        if (now - lastReport > 250) {
                            lastReport = now
                            progress(done, total)
                        }
                    }
                }
            }
            progress(done, total)
            if (total > 0 && done != total) throw IllegalStateException("The download stopped early")
            return out
        } catch (t: Throwable) {
            out.delete()
            throw t
        } finally {
            connection.disconnect()
        }
    }
}
