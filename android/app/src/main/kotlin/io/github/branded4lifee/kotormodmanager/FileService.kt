package io.github.branded4lifee.kotormodmanager

import android.os.Process
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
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

    override fun list(path: String): String = result { out ->
        val dir = File(path)
        if (!dir.exists()) throw IllegalStateException("Not found")
        if (!dir.isDirectory) throw IllegalStateException("Not a folder")
        val files = dir.listFiles() ?: throw IllegalStateException("Folder can't be read")
        val entries = JSONArray()
        files.sortedBy { it.name.lowercase() }.forEach { f ->
            entries.put(
                JSONObject()
                    .put("name", f.name)
                    .put("dir", f.isDirectory)
                    .put("size", if (f.isFile) f.length() else 0L)
            )
        }
        out.put("entries", entries)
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
}
