package io.github.branded4lifee.kotormodmanager

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.github.junrar.Archive
import net.sf.sevenzipjbinding.ArchiveFormat
import net.sf.sevenzipjbinding.ExtractOperationResult
import net.sf.sevenzipjbinding.PropID
import net.sf.sevenzipjbinding.SevenZip
import net.sf.sevenzipjbinding.SevenZipException
import net.sf.sevenzipjbinding.impl.RandomAccessFileInStream
import org.apache.commons.compress.archivers.sevenz.SevenZFile
import java.io.File
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.charset.Charset
import java.security.MessageDigest
import java.util.zip.ZipFile

/**
 * Copies an archive the user picked into app storage and extracts it to
 * `files/mods/<id>/files/`. Supports .zip, .7z and .rar (RAR 4 and RAR 5) archives.
 */
object ModArchive {

    fun importArchive(context: Context, uri: Uri): Map<String, Any> {
        val displayName = displayName(context, uri) ?: "mod"
        val id = "${System.currentTimeMillis().toString(36)}${(1000..9999).random()}"
        val modDir = File(context.filesDir, "mods/$id")
        val outDir = File(modDir, "files")
        val tmp = File(context.cacheDir, "import-$id")
        try {
            val input = context.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("Can't open the file")
            input.use { i -> tmp.outputStream().use { i.copyTo(it, BUFFER) } }
            outDir.mkdirs()
            // Marks the folder as still being filled, so the app never takes it for a lost mod.
            val busy = File(modDir, ".importing").apply { writeText("") }
            extract(tmp, outDir)
            openInner(outDir)
            val files = mutableListOf<Map<String, Any>>()
            outDir.walkTopDown().filter { it.isFile }.forEach { f ->
                files.add(
                    mapOf(
                        "path" to f.relativeTo(outDir).invariantSeparatorsPath,
                        "size" to f.length(),
                        "sha1" to sha1(f),
                    )
                )
            }
            if (files.isEmpty()) throw IllegalStateException("The archive is empty")
            files.sortBy { (it["path"] as String).lowercase() }
            val name = displayName.substringBeforeLast('.').ifBlank { displayName }
            File(modDir, "info.json").writeText(
                org.json.JSONObject().put("name", name).put("source", displayName).toString()
            )
            busy.delete()
            return mapOf(
                "id" to id,
                "name" to displayName.substringBeforeLast('.').ifBlank { displayName },
                "source" to displayName,
                "files" to files,
            )
        } catch (t: Throwable) {
            modDir.deleteRecursively()
            throw t
        } finally {
            tmp.delete()
        }
    }

    private enum class Format { ZIP, SEVEN_ZIP, RAR4, RAR5, UNKNOWN }

    private fun extract(file: File, outDir: File) {
        when (detect(file)) {
            Format.ZIP -> unzip(file, outDir)
            Format.SEVEN_ZIP -> try {
                un7z(file, outDir)
            } catch (e: Exception) {
                // commons-compress can't read some 7z coders (such as BCJ2,
                // "multi input/output stream coders"); 7-Zip itself can.
                outDir.listFiles()?.forEach { it.deleteRecursively() }
                with7zip(file, outDir, ArchiveFormat.SEVEN_ZIP)
            }
            Format.RAR4 -> try {
                unrar(file, outDir)
            } catch (e: Exception) {
                if (e is IllegalArgumentException && e.message?.contains("Password") == true) throw e
                outDir.listFiles()?.forEach { it.deleteRecursively() }
                with7zip(file, outDir, ArchiveFormat.RAR)
            }
            Format.RAR5 -> with7zip(file, outDir, ArchiveFormat.RAR5)
            Format.UNKNOWN -> throw IllegalArgumentException("Only .zip, .7z and .rar files can be imported")
        }
    }

    private val innerTypes = setOf("zip", "7z", "rar")

    /**
     * Many mods pack their options as archives inside the archive. Each one
     * is opened into a folder of the same name next to it (up to three
     * levels deep), and the inner archive is removed. One that can't be
     * opened stays as it is.
     */
    private fun openInner(outDir: File) {
        repeat(3) {
            val inner = outDir.walkTopDown()
                .filter { it.isFile && it.extension.lowercase() in innerTypes && detect(it) != Format.UNKNOWN }
                .toList()
            if (inner.isEmpty()) return
            var opened = 0
            for (f in inner) {
                var target = File(f.parentFile, f.nameWithoutExtension)
                var n = 1
                while (target.exists()) target = File(f.parentFile, "${f.nameWithoutExtension}_${n++}")
                try {
                    target.mkdirs()
                    extract(f, target)
                    f.delete()
                    opened++
                } catch (t: Throwable) {
                    target.deleteRecursively()
                }
            }
            if (opened == 0) return
        }
    }

    private fun detect(file: File): Format {
        val head = ByteArray(8)
        val n = file.inputStream().use { it.read(head) }
        fun starts(vararg bytes: Int) = n >= bytes.size && bytes.indices.all { head[it] == bytes[it].toByte() }
        return when {
            starts(0x50, 0x4B, 0x03, 0x04) || starts(0x50, 0x4B, 0x05, 0x06) -> Format.ZIP
            starts(0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C) -> Format.SEVEN_ZIP
            starts(0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00) -> Format.RAR5
            starts(0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00) -> Format.RAR4
            else -> Format.UNKNOWN
        }
    }

    /** Old zips use the DOS code page for names; newer ones use UTF-8. */
    private fun unzip(file: File, outDir: File) {
        openZip(file).use { z ->
            for (entry in z.entries()) {
                if (entry.isDirectory) continue
                val target = safeTarget(outDir, entry.name) ?: continue
                z.getInputStream(entry).use { write(it, target) }
            }
        }
    }

    private fun openZip(file: File): ZipFile {
        val utf8 = ZipFile(file, Charsets.UTF_8)
        return try {
            utf8.entries().toList()
            utf8
        } catch (e: IllegalArgumentException) {
            // A name that isn't valid UTF-8.
            utf8.close()
            ZipFile(file, Charset.forName("IBM437"))
        }
    }

    private fun un7z(file: File, outDir: File) {
        SevenZFile.builder().setFile(file).get().use { sz ->
            var entry = sz.nextEntry
            while (entry != null) {
                if (!entry.isDirectory && entry.hasStream()) {
                    val target = safeTarget(outDir, entry.name)
                    if (target != null) sz.getInputStream(entry).use { write(it, target) }
                }
                entry = sz.nextEntry
            }
        }
    }

    private fun unrar(file: File, outDir: File) {
        Archive(file).use { rar ->
            if (rar.isEncrypted) throw IllegalArgumentException("Password-protected archives can't be opened")
            for (header in rar.fileHeaders) {
                if (header.isDirectory) continue
                val target = safeTarget(outDir, header.fileName) ?: continue
                target.parentFile?.mkdirs()
                target.outputStream().use { rar.extractFile(header, it) }
            }
        }
    }

    /** Opens RAR 5, and RAR 4 or 7z that the other readers can't, with 7-Zip itself. */
    private fun with7zip(file: File, outDir: File, format: ArchiveFormat) {
        RandomAccessFile(file, "r").use { raf ->
            val archive = try {
                SevenZip.openInArchive(format, RandomAccessFileInStream(raf))
            } catch (e: SevenZipException) {
                throw IllegalArgumentException("This archive can't be opened (${e.message}). Repack it as .zip.")
            }
            try {
                for (i in 0 until archive.numberOfItems) {
                    if (archive.getProperty(i, PropID.IS_FOLDER) == true) continue
                    val path = archive.getProperty(i, PropID.PATH) as? String ?: continue
                    val target = safeTarget(outDir, path) ?: continue
                    target.parentFile?.mkdirs()
                    val result = target.outputStream().use { out ->
                        archive.extractSlow(i) { data ->
                            out.write(data)
                            data.size
                        }
                    }
                    if (result != ExtractOperationResult.OK) {
                        throw IllegalArgumentException(
                            if (archive.getProperty(i, PropID.ENCRYPTED) == true) "Password-protected archives can't be opened"
                            else "$path in the archive is damaged ($result)"
                        )
                    }
                }
            } finally {
                archive.close()
            }
        }
    }

    /** Refuses names that would land outside [root], such as `../x`. */
    private fun safeTarget(root: File, name: String): File? {
        val clean = name.replace('\\', '/').trimStart('/')
        if (clean.isEmpty() || clean.split('/').any { it == ".." }) return null
        val target = File(root, clean)
        val rootPath = root.canonicalPath + File.separator
        return if (target.canonicalPath.startsWith(rootPath)) target else null
    }

    private fun write(input: InputStream, target: File) {
        target.parentFile?.mkdirs()
        target.outputStream().use { input.copyTo(it, BUFFER) }
    }

    private fun sha1(file: File): String {
        val digest = MessageDigest.getInstance("SHA-1")
        val buffer = ByteArray(BUFFER)
        file.inputStream().use { input ->
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun displayName(context: Context, uri: Uri): String? =
        runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/')

    private const val BUFFER = 1 shl 16
}
