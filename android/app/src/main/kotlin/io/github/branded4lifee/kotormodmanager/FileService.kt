package io.github.branded4lifee.kotormodmanager

import android.os.ParcelFileDescriptor
import android.os.Process
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.zip.ZipFile
import kotlin.system.exitProcess

/**
 * File operations that run in the Shizuku user-service process.
 *
 * Shizuku starts this class by name in a separate process with shell (ADB)
 * or root rights, which is what lets it read and write other apps'
 * Android/data folders on Android 11 and later.
 */
class FileService : IFileService.Stub() {

    override fun destroy() {
        exitProcess(0)
    }

    override fun uid(): Int = Process.myUid()

    override fun listTo(path: String, dest: ParcelFileDescriptor): String = result { out ->
        val dir = File(path)
        if (!dir.exists()) throw IllegalStateException("Not found")
        if (!dir.isDirectory) throw IllegalStateException("Not a folder")
        val files = dir.listFiles() ?: throw IllegalStateException("Folder can't be read")
        writeEntries(dest) { entry ->
            files.sortedBy { it.name.lowercase() }.forEach { f ->
                entry(f.name, f.isDirectory, if (f.isFile) f.length() else 0L)
            }
        }
        out.put("count", files.size)
    }

    override fun stat(path: String): String = result { out ->
        val f = File(path)
        out.put("exists", f.exists())
        out.put("dir", f.isDirectory)
        out.put("size", if (f.isFile) f.length() else 0L)
        out.put("canRead", f.canRead())
        out.put("canWrite", f.canWrite())
    }

    override fun mkdirs(path: String): String = result { out ->
        val f = File(path)
        out.put("created", f.mkdirs())
        out.put("exists", f.isDirectory)
    }

    override fun writeText(path: String, text: String): String = result { out ->
        val f = File(path)
        f.writeText(text)
        out.put("size", f.length())
    }

    override fun readText(path: String): String = result { out ->
        out.put("text", File(path).readText())
    }

    override fun delete(path: String): String = result { out ->
        val f = File(path)
        if (f.isDirectory) throw IllegalStateException("Refusing to delete a folder")
        out.put("deleted", f.delete())
    }

    override fun copyIn(dest: String, src: ParcelFileDescriptor): String = result { out ->
        val target = File(dest)
        val parent = target.parentFile ?: throw IllegalStateException("Bad path")
        parent.mkdirs()
        // Write next to the target, then swap, so the game never sees half a file.
        val tmp = File(parent, ".${target.name}.kmm-tmp")
        ParcelFileDescriptor.AutoCloseInputStream(src).use { input ->
            tmp.outputStream().use { input.copyTo(it, BUFFER) }
        }
        if (target.exists() && !target.delete()) {
            tmp.delete()
            throw IllegalStateException("Can't replace the old file")
        }
        if (!tmp.renameTo(target)) {
            tmp.delete()
            throw IllegalStateException("Can't move the file into place")
        }
        out.put("size", target.length())
    }

    override fun copyOut(src: String, dest: ParcelFileDescriptor): String = result { out ->
        val f = File(src)
        if (!f.isFile) {
            dest.close()
            throw IllegalStateException("Not found")
        }
        ParcelFileDescriptor.AutoCloseOutputStream(dest).use { output ->
            f.inputStream().use { it.copyTo(output, BUFFER) }
        }
        out.put("size", f.length())
    }

    override fun readRange(path: String, offset: Long, length: Long, dest: ParcelFileDescriptor): String = result { out ->
        val f = File(path)
        if (!f.isFile) {
            dest.close()
            throw IllegalStateException("Not found")
        }
        if (offset < 0 || length < 0 || offset + length > f.length()) {
            dest.close()
            throw IllegalArgumentException("Outside the file")
        }
        ParcelFileDescriptor.AutoCloseOutputStream(dest).use { output ->
            java.io.RandomAccessFile(f, "r").use { raf ->
                raf.seek(offset)
                val buf = ByteArray(BUFFER)
                var left = length
                while (left > 0) {
                    val n = raf.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                    if (n < 0) throw IllegalStateException("The file ends early")
                    output.write(buf, 0, n)
                    left -= n
                }
            }
        }
        out.put("size", length)
    }

    override fun writeRange(path: String, offset: Long, src: ParcelFileDescriptor): String = result { out ->
        val f = File(path)
        if (!f.isFile || offset < 0) {
            src.close()
            throw IllegalArgumentException("Can't write there")
        }
        // Read everything first, so a broken transfer never leaves half a write.
        val tmp = File(f.parentFile, ".${f.name}.kmm-part")
        ParcelFileDescriptor.AutoCloseInputStream(src).use { input -> tmp.outputStream().use { input.copyTo(it, BUFFER) } }
        try {
            val size = f.length()
            if (offset + tmp.length() > size) throw IllegalArgumentException("That would make the file bigger")
            java.io.RandomAccessFile(f, "rw").use { raf ->
                raf.seek(offset)
                tmp.inputStream().use { input ->
                    val buf = ByteArray(BUFFER)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        raf.write(buf, 0, n)
                    }
                }
                raf.fd.sync()
            }
            if (f.length() != size) throw IllegalStateException("The file size changed")
        } finally {
            tmp.delete()
        }
        out.put("size", f.length())
    }

    override fun head(path: String, count: Int): String = result { out ->
        val f = File(path)
        if (!f.isFile) throw IllegalStateException("Not found")
        val buf = ByteArray(count.coerceIn(1, 64))
        val n = f.inputStream().use { it.read(buf) }.coerceAtLeast(0)
        out.put("hex", buf.take(n).joinToString("") { "%02x".format(it) })
        out.put("size", f.length())
    }

    override fun zipListTo(path: String, dest: ParcelFileDescriptor): String = result { out ->
        var count = 0
        ZipFile(File(path)).use { zip ->
            writeEntries(dest) { entry ->
                for (e in zip.entries()) {
                    if (e.isDirectory) continue
                    entry(e.name, false, e.size)
                    count++
                }
            }
        }
        out.put("count", count)
    }

    override fun zipExtract(zip: String, entry: String, dest: ParcelFileDescriptor): String = result { out ->
        ParcelFileDescriptor.AutoCloseOutputStream(dest).use { output ->
            ZipFile(File(zip)).use { z ->
                val e = z.getEntry(entry) ?: throw IllegalStateException("Entry not found")
                z.getInputStream(e).use { it.copyTo(output, BUFFER) }
                out.put("size", e.size)
            }
        }
    }

    /** Streams entries as a JSON array, one at a time, so a long list never sits in memory as one string. */
    private inline fun writeEntries(dest: ParcelFileDescriptor, body: ((String, Boolean, Long) -> Unit) -> Unit) {
        ParcelFileDescriptor.AutoCloseOutputStream(dest).bufferedWriter(Charsets.UTF_8).use { w ->
            w.write("[")
            var first = true
            body { name, dir, size ->
                if (!first) w.write(",")
                first = false
                w.write("{\"name\":")
                w.write(JSONObject.quote(name))
                w.write(",\"dir\":$dir,\"size\":$size}")
            }
            w.write("]")
        }
    }

    private inline fun result(block: (JSONObject) -> Unit): String {
        val out = JSONObject()
        try {
            block(out)
            out.put("ok", true)
        } catch (t: Throwable) {
            out.put("ok", false)
            out.put("error", "${t.javaClass.simpleName}: ${t.message}")
        }
        return out.toString()
    }

    private companion object {
        const val BUFFER = 1 shl 16
    }
}
