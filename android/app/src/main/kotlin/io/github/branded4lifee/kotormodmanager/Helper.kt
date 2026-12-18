package io.github.branded4lifee.kotormodmanager

import android.content.Context
import android.os.Binder
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.Process
import io.github.muntashirakon.adb.AdbPairingRequiredException
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import kotlin.concurrent.thread
import kotlin.system.exitProcess

/**
 * Framing for talks between the app and its helper: strings are a length
 * and UTF-8 bytes; file data goes in chunks, each a length and bytes,
 * ending with a zero length.
 */
internal object Wire {
    private const val MAX_TEXT = 64 shl 20
    private const val CHUNK = 1 shl 16

    fun writeStr(o: DataOutputStream, s: String) {
        val b = s.toByteArray(Charsets.UTF_8)
        o.writeInt(b.size)
        o.write(b)
    }

    fun readStr(i: DataInputStream): String {
        val n = i.readInt()
        if (n < 0 || n > MAX_TEXT) throw IOException("Bad message length $n")
        val b = ByteArray(n)
        i.readFully(b)
        return String(b, Charsets.UTF_8)
    }

    fun sendChunks(input: InputStream, o: DataOutputStream) {
        val buf = ByteArray(CHUNK)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            if (n == 0) continue
            o.writeInt(n)
            o.write(buf, 0, n)
        }
        o.writeInt(0)
    }

    /** Reads every chunk; [sink] gets them until it throws, after which the rest is read and dropped. */
    fun readChunks(i: DataInputStream, sink: (ByteArray, Int) -> Unit) {
        val buf = ByteArray(CHUNK)
        var ok = true
        while (true) {
            val n = i.readInt()
            if (n == 0) break
            if (n < 0 || n > CHUNK) throw IOException("Bad chunk length $n")
            i.readFully(buf, 0, n)
            if (ok) {
                try {
                    sink(buf, n)
                } catch (_: IOException) {
                    ok = false
                }
            }
        }
    }

    fun error(t: Throwable): String =
        JSONObject().put("ok", false).put("error", "${t.javaClass.simpleName}: ${t.message}").toString()
}

/**
 * The helper process. The app starts it through Wireless debugging with
 * app_process, so it runs with the same shell rights Shizuku gives the
 * file service, and serves [FileService] on a port bound to this phone
 * only. Each connection must start with the token the app passed in.
 */
object HelperMain {
    @JvmStatic
    fun main(args: Array<String>) {
        if (args.size < 3) {
            System.err.println("usage: HelperMain <port> <token> <version>")
            exitProcess(2)
        }
        val port = args[0].toInt()
        val token = args[1].toByteArray()
        val version = args[2]
        val server = try {
            ServerSocket(port, 16, InetAddress.getByName("127.0.0.1"))
        } catch (e: IOException) {
            System.err.println("kmm helper: port $port is busy ($e)")
            exitProcess(1)
        }
        val service = FileService()
        println("kmm helper ready, uid ${Process.myUid()}, port $port")
        while (true) {
            val socket = try {
                server.accept()
            } catch (e: IOException) {
                continue
            }
            thread(isDaemon = true) { handle(socket, service, token, version) }
        }
    }

    private fun handle(socket: Socket, service: FileService, token: ByteArray, version: String) {
        socket.use { s ->
            val i = DataInputStream(BufferedInputStream(s.getInputStream()))
            val o = DataOutputStream(BufferedOutputStream(s.getOutputStream()))
            try {
                s.soTimeout = 15_000
                if (!MessageDigest.isEqual(Wire.readStr(i).toByteArray(), token)) return
                val op = Wire.readStr(i)
                val count = i.readInt()
                if (count !in 0..8) return
                val a = List(count) { Wire.readStr(i) }
                s.soTimeout = 0
                val result = when (op) {
                    "version" -> version
                    "uid" -> Process.myUid().toString()
                    "exit" -> {
                        Wire.writeStr(o, "bye")
                        o.flush()
                        exitProcess(0)
                    }
                    "stat" -> service.stat(a[0])
                    "mkdirs" -> service.mkdirs(a[0])
                    "writeText" -> service.writeText(a[0], a[1])
                    "readText" -> service.readText(a[0])
                    "delete" -> service.delete(a[0])
                    "head" -> service.head(a[0], a[1].toInt())
                    "copyIn" -> receive(i) { service.copyIn(a[0], it) }
                    "copyOut" -> send(o) { service.copyOut(a[0], it) }
                    "zipExtract" -> send(o) { service.zipExtract(a[0], a[1], it) }
                    "listTo" -> send(o) { service.listTo(a[0], it) }
                    "zipListTo" -> send(o) { service.zipListTo(a[0], it) }
                    "readRange" -> send(o) { service.readRange(a[0], a[1].toLong(), a[2].toLong(), it) }
                    "writeRange" -> receive(i) { service.writeRange(a[0], a[1].toLong(), it) }
                    else -> Wire.error(IllegalArgumentException("Unknown call $op"))
                }
                Wire.writeStr(o, result)
                o.flush()
            } catch (_: Throwable) {
            }
        }
    }

    /** Runs [op] writing into a pipe, and streams what it writes to the app. */
    private fun send(o: DataOutputStream, op: (ParcelFileDescriptor) -> String): String {
        val (read, write) = ParcelFileDescriptor.createPipe()
        var result = ""
        val worker = thread {
            result = try {
                op(write)
            } catch (t: Throwable) {
                Wire.error(t)
            } finally {
                runCatching { write.close() }
            }
        }
        ParcelFileDescriptor.AutoCloseInputStream(read).use { Wire.sendChunks(it, o) }
        worker.join()
        return result
    }

    /** Runs [op] reading from a pipe that gets the data the app streams in. */
    private fun receive(i: DataInputStream, op: (ParcelFileDescriptor) -> String): String {
        val (read, write) = ParcelFileDescriptor.createPipe()
        var result = ""
        val worker = thread {
            result = try {
                op(read)
            } catch (t: Throwable) {
                Wire.error(t)
            } finally {
                runCatching { read.close() }
            }
        }
        val out = ParcelFileDescriptor.AutoCloseOutputStream(write)
        try {
            Wire.readChunks(i) { buf, n -> out.write(buf, 0, n) }
        } finally {
            runCatching { out.close() }
        }
        worker.join()
        return result
    }
}

/**
 * The app's side of the helper: the same calls as the Shizuku file
 * service, sent over the helper's port. Each call uses its own connection.
 */
class HelperClient(private val port: Int, private val token: String) : IFileService {

    private val binder = Binder()

    override fun asBinder(): IBinder = binder

    private fun <T> call(op: String, vararg args: String, timeoutMs: Int = 0, body: (DataInputStream, DataOutputStream) -> T): T =
        Socket().use { s ->
            s.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 2_000)
            s.soTimeout = timeoutMs
            val i = DataInputStream(BufferedInputStream(s.getInputStream()))
            val o = DataOutputStream(BufferedOutputStream(s.getOutputStream()))
            Wire.writeStr(o, token)
            Wire.writeStr(o, op)
            o.writeInt(args.size)
            args.forEach { Wire.writeStr(o, it) }
            o.flush()
            body(i, o)
        }

    private fun simple(op: String, vararg args: String): String = call(op, *args) { i, _ -> Wire.readStr(i) }

    private fun receiveTo(i: DataInputStream, dest: ParcelFileDescriptor): String {
        val out = ParcelFileDescriptor.AutoCloseOutputStream(dest)
        try {
            Wire.readChunks(i) { buf, n -> out.write(buf, 0, n) }
        } finally {
            runCatching { out.close() }
        }
        return Wire.readStr(i)
    }

    /** The running helper's version, or null when none answers. */
    fun version(): String? = runCatching { call("version", timeoutMs = 3_000) { i, _ -> Wire.readStr(i) } }.getOrNull()

    override fun destroy() {
        runCatching { call("exit", timeoutMs = 3_000) { i, _ -> Wire.readStr(i) } }
    }

    override fun uid(): Int = simple("uid").toInt()
    override fun stat(path: String): String = simple("stat", path)
    override fun mkdirs(path: String): String = simple("mkdirs", path)
    override fun writeText(path: String, text: String): String = simple("writeText", path, text)
    override fun readText(path: String): String = simple("readText", path)
    override fun delete(path: String): String = simple("delete", path)
    override fun head(path: String, count: Int): String = simple("head", path, count.toString())

    override fun copyIn(dest: String, src: ParcelFileDescriptor): String = call("copyIn", dest) { i, o ->
        ParcelFileDescriptor.AutoCloseInputStream(src).use { Wire.sendChunks(it, o) }
        o.flush()
        Wire.readStr(i)
    }

    override fun copyOut(src: String, dest: ParcelFileDescriptor): String =
        call("copyOut", src) { i, _ -> receiveTo(i, dest) }

    override fun zipExtract(zip: String, entry: String, dest: ParcelFileDescriptor): String =
        call("zipExtract", zip, entry) { i, _ -> receiveTo(i, dest) }

    override fun listTo(path: String, dest: ParcelFileDescriptor): String =
        call("listTo", path) { i, _ -> receiveTo(i, dest) }

    override fun zipListTo(path: String, dest: ParcelFileDescriptor): String =
        call("zipListTo", path) { i, _ -> receiveTo(i, dest) }

    override fun readRange(path: String, offset: Long, length: Long, dest: ParcelFileDescriptor): String =
        call("readRange", path, offset.toString(), length.toString()) { i, _ -> receiveTo(i, dest) }

    override fun writeRange(path: String, offset: Long, src: ParcelFileDescriptor): String =
        call("writeRange", path, offset.toString()) { i, o ->
            ParcelFileDescriptor.AutoCloseInputStream(src).use { Wire.sendChunks(it, o) }
            o.flush()
            Wire.readStr(i)
        }
}

/** Starting, checking and stopping the helper, and what the app remembers about pairing. */
object Helper {
    /** Bump when the talk between app and helper changes. */
    private const val PROTOCOL = 2
    private const val PORT = 41877
    private const val LOG = "/data/local/tmp/kmm_helper.log"

    private fun prefs(context: Context) = context.getSharedPreferences("helper", Context.MODE_PRIVATE)

    private fun token(context: Context): String {
        val p = prefs(context)
        p.getString("token", null)?.let { return it }
        val bytes = ByteArray(24).also { SecureRandom().nextBytes(it) }
        val made = bytes.joinToString("") { "%02x".format(it) }
        p.edit().putString("token", made).apply()
        return made
    }

    /** Changes with every app update, so an old helper is replaced by the new code. */
    private fun version(context: Context): String {
        @Suppress("DEPRECATION")
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return "$PROTOCOL-${info.lastUpdateTime}"
    }

    fun client(context: Context) = HelperClient(PORT, token(context))

    fun paired(context: Context) = prefs(context).getBoolean("paired", false)

    fun markPaired(context: Context, value: Boolean) {
        prefs(context).edit().putBoolean("paired", value).apply()
    }

    /** True when this app's current helper answers. Don't call on the main thread. */
    fun running(context: Context): Boolean = client(context).version() == version(context)

    fun stop(context: Context) = client(context).destroy()

    private fun quote(s: String) = "'" + s.replace("'", "'\\''") + "'"

    /**
     * Connects to Wireless debugging and starts the helper. Throws
     * [IllegalStateException] with a message for the user when it can't.
     * Don't call on the main thread.
     */
    fun start(context: Context): String {
        val c = client(context)
        val want = version(context)
        val have = c.version()
        if (have == want) return "Game file access is already on."
        if (have != null) {
            c.destroy()
            Thread.sleep(400)
        }
        val port = AdbServiceWatcher.find(context, AdbServiceWatcher.CONNECT, 8_000)
            ?: throw IllegalStateException(
                "Wireless debugging isn't on. Turn it on in Developer options, with Wi-Fi connected, then try again.",
            )
        val adb = AdbManager.get(context)
        runCatching { adb.disconnect() }
        try {
            if (!adb.connect("127.0.0.1", port)) throw IllegalStateException("Wireless debugging didn't accept the connection.")
        } catch (e: AdbPairingRequiredException) {
            markPaired(context, false)
            throw IllegalStateException("Wireless debugging doesn't know this app yet. Pair it again with a pairing code.")
        }
        markPaired(context, true)
        val apk = context.applicationInfo.sourceDir
        val cmd = "CLASSPATH=${quote(apk)} \$(command -v setsid) /system/bin/app_process /system/bin " +
            "--nice-name=kmm_helper ${HelperMain::class.java.name} $PORT ${token(context)} ${quote(want)} " +
            "</dev/null >$LOG 2>&1 &"
        shell(adb, cmd, 5_000)
        val deadline = System.currentTimeMillis() + 8_000
        while (System.currentTimeMillis() < deadline) {
            if (c.version() == want) return "Game file access is on."
            Thread.sleep(300)
        }
        val log = runCatching { shell(adb, "tail -n 20 $LOG", 4_000) }.getOrDefault("").trim()
        throw IllegalStateException("The helper didn't start.${if (log.isEmpty()) "" else "\n$log"}")
    }

    private fun shell(adb: AdbManager, cmd: String, timeoutMs: Long): String {
        val stream = adb.openStream("shell:$cmd")
        var text = ""
        val reader = thread {
            text = runCatching { stream.openInputStream().readBytes().toString(Charsets.UTF_8) }.getOrDefault("")
        }
        reader.join(timeoutMs)
        runCatching { stream.close() }
        return text
    }
}
