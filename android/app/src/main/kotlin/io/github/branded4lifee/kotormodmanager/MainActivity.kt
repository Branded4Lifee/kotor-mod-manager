package io.github.branded4lifee.kotormodmanager

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

/**
 * Bridges Flutter to Shizuku over the "kmm/shizuku" method channel.
 *
 * File calls are forwarded to [FileService], which Shizuku runs with shell
 * or root rights. They run on a background thread and answer on the main
 * thread, as Flutter requires.
 */
class MainActivity : FlutterActivity() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()

    /** Short checks and Wireless debugging steps, kept off the main thread and out of the file queue. */
    private val bg = Executors.newCachedThreadPool()
    private var pendingNotify: MethodChannel.Result? = null

    private var fileService: IFileService? = null
    private var pendingPermission: MethodChannel.Result? = null
    private val pendingBinds = mutableListOf<MethodChannel.Result>()
    private var pendingImport: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    /** A Nexus link or a shared or opened archive, waiting for Flutter to ask for it. */
    private var incoming: Map<String, String>? = null

    private val permissionListener =
        Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
            if (requestCode == PERMISSION_REQUEST) {
                val result = pendingPermission
                pendingPermission = null
                mainHandler.post { result?.success(grantResult == PackageManager.PERMISSION_GRANTED) }
            }
        }

    private val serviceArgs by lazy {
        Shizuku.UserServiceArgs(ComponentName(packageName, FileService::class.java.name))
            .daemon(false)
            .processNameSuffix("fs")
            .debuggable(false)
            .version(SERVICE_VERSION)
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            if (binder != null && binder.pingBinder()) {
                val service = IFileService.Stub.asInterface(binder)
                fileService = service
                val uid = runCatching { service.uid() }.getOrDefault(-1)
                finishBinds { it.success(uid) }
            } else {
                finishBinds { it.error("BIND_FAILED", "The file service didn't start", null) }
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            if (fileService !is HelperClient) fileService = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Shizuku.addRequestPermissionResultListener(permissionListener)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .also { it.setMethodCallHandler(::onCall) }
        keepIncoming(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (keepIncoming(intent)) channel?.invokeMethod("incoming", null)
    }

    /** Keeps a Nexus link or an archive from [intent] until Flutter takes it. */
    private fun keepIncoming(intent: Intent?): Boolean {
        intent ?: return false
        val found: Map<String, String>? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { uri ->
                if (uri.scheme.equals("nxm", ignoreCase = true)) mapOf("kind" to "nxm", "url" to uri.toString())
                else mapOf("kind" to "file", "uri" to uri.toString())
            }
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                val uri = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                uri?.let { mapOf("kind" to "file", "uri" to it.toString()) }
            }
            else -> null
        }
        if (found == null) return false
        incoming = found
        // Handled once: a later restart of the activity shouldn't import it again.
        intent.action = Intent.ACTION_MAIN
        intent.data = null
        return true
    }

    override fun onDestroy() {
        DownloadService.detach()
        Shizuku.removeRequestPermissionResultListener(permissionListener)
        if (fileService != null && fileService !is HelperClient) {
            runCatching { Shizuku.unbindUserService(serviceArgs, connection, true) }
        }
        io.shutdown()
        bg.shutdown()
        super.onDestroy()
    }

    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> background(result) { status() }
            "helperStart" -> background(result) { Helper.start(applicationContext) }
            "helperStop" -> background(result) {
                Helper.stop(applicationContext)
                if (fileService is HelperClient) fileService = null
                true
            }
            "pairStart" -> pairStart(result)
            "pairManual" -> {
                val port = call.argument<Int>("port")
                val code = call.argument<String>("code")
                if (port == null || code == null) result.error("BAD_ARGS", "port and code are required", null)
                else background(result) {
                    val ok = AdbManager.get(applicationContext).pair("127.0.0.1", port, code.filter { it.isDigit() })
                    if (!ok) throw IllegalStateException("That code didn't work")
                    Helper.markPaired(applicationContext, true)
                    true
                }
            }
            "openDeveloperOptions" -> {
                val opened = listOf(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS, Settings.ACTION_DEVICE_INFO_SETTINGS)
                    .any { runCatching { startActivity(Intent(it)) }.isSuccess }
                result.success(opened)
            }
            "requestPermission" -> requestPermission(result)
            "bind" -> bind(result)
            "packages" -> result.success(packages(call.argument<List<String>>("names") ?: emptyList()))
            "apkInfo" -> result.success(apkInfo(call.argument<String>("name") ?: ""))
            "list", "zipList" -> {
                val path = call.argument<String>("path")
                if (path == null) result.error("BAD_ARGS", "path is required", null)
                else fileCall(result) { svc ->
                    if (call.method == "list") listed { svc.listTo(path, it) } else listed { svc.zipListTo(path, it) }
                }
            }
            "stat", "mkdirs", "readText", "delete" -> {
                val path = call.argument<String>("path")
                if (path == null) result.error("BAD_ARGS", "path is required", null)
                else fileCall(result) { svc ->
                    when (call.method) {
                        "stat" -> svc.stat(path)
                        "mkdirs" -> svc.mkdirs(path)
                        "readText" -> svc.readText(path)
                        else -> svc.delete(path)
                    }
                }
            }
            "writeText" -> {
                val path = call.argument<String>("path")
                val text = call.argument<String>("text")
                if (path == null || text == null) result.error("BAD_ARGS", "path and text are required", null)
                else fileCall(result) { svc -> svc.writeText(path, text) }
            }
            "copyIn" -> {
                val dest = call.argument<String>("dest")
                val src = call.argument<String>("src")
                if (dest == null || src == null) result.error("BAD_ARGS", "dest and src are required", null)
                else fileCall(result) { svc ->
                    ParcelFileDescriptor.open(File(src), ParcelFileDescriptor.MODE_READ_ONLY)
                        .use { svc.copyIn(dest, it) }
                }
            }
            "copyOut" -> {
                val src = call.argument<String>("src")
                val dest = call.argument<String>("dest")
                if (dest == null || src == null) result.error("BAD_ARGS", "dest and src are required", null)
                else fileCall(result) { svc ->
                    val target = File(dest)
                    target.parentFile?.mkdirs()
                    val mode = ParcelFileDescriptor.MODE_WRITE_ONLY or
                        ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE
                    ParcelFileDescriptor.open(target, mode).use { svc.copyOut(src, it) }
                }
            }
            "readRange" -> {
                val path = call.argument<String>("path")
                val dest = call.argument<String>("dest")
                val offset = call.argument<Number>("offset")?.toLong()
                val length = call.argument<Number>("length")?.toLong()
                if (path == null || dest == null || offset == null || length == null) {
                    result.error("BAD_ARGS", "path, dest, offset and length are required", null)
                } else fileCall(result) { svc ->
                    val target = File(dest)
                    target.parentFile?.mkdirs()
                    val mode = ParcelFileDescriptor.MODE_WRITE_ONLY or
                        ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE
                    ParcelFileDescriptor.open(target, mode).use { svc.readRange(path, offset, length, it) }
                }
            }
            "writeRange" -> {
                val path = call.argument<String>("path")
                val src = call.argument<String>("src")
                val offset = call.argument<Number>("offset")?.toLong()
                if (path == null || src == null || offset == null) result.error("BAD_ARGS", "path, src and offset are required", null)
                else fileCall(result) { svc ->
                    ParcelFileDescriptor.open(File(src), ParcelFileDescriptor.MODE_READ_ONLY).use { svc.writeRange(path, offset, it) }
                }
            }
            "head" -> {
                val path = call.argument<String>("path")
                if (path == null) result.error("BAD_ARGS", "path is required", null)
                else fileCall(result) { svc -> svc.head(path, call.argument<Int>("count") ?: 16) }
            }
            "zipExtract" -> {
                val zip = call.argument<String>("zip")
                val entry = call.argument<String>("entry")
                val dest = call.argument<String>("dest")
                if (zip == null || entry == null || dest == null) result.error("BAD_ARGS", "zip, entry and dest are required", null)
                else fileCall(result) { svc ->
                    val target = File(dest)
                    target.parentFile?.mkdirs()
                    val mode = ParcelFileDescriptor.MODE_WRITE_ONLY or
                        ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE
                    ParcelFileDescriptor.open(target, mode).use { svc.zipExtract(zip, entry, it) }
                }
            }
            "appDir" -> result.success(filesDir.absolutePath)
            "launchGame" -> {
                val launch = call.argument<String>("package")?.let { packageManager.getLaunchIntentForPackage(it) }
                if (launch == null) {
                    result.success(false)
                } else {
                    launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try {
                        startActivity(launch)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
            }
            "shareText" -> {
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, call.argument<String>("text") ?: "")
                    putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("subject") ?: "")
                }
                try {
                    startActivity(Intent.createChooser(send, call.argument<String>("subject") ?: "Share"))
                    result.success(null)
                } catch (e: ActivityNotFoundException) {
                    result.error("NO_APP", "No app can share text", null)
                }
            }
            "importArchive" -> pickArchive(result)
            "takeIncoming" -> {
                result.success(incoming)
                incoming = null
            }
            "importUri" -> {
                val uri = call.argument<String>("uri")
                if (uri == null) result.error("BAD_ARGS", "uri is required", null)
                else importIn(result) { ModArchive.importArchive(applicationContext, Uri.parse(uri)) }
            }
            "downloadAndImport" -> {
                val url = call.argument<String>("url")
                val name = call.argument<String>("name") ?: "mod.zip"
                val meta = call.argument<String>("meta")
                if (url == null || !url.startsWith("https://")) {
                    result.error("BAD_ARGS", "A secure (https) address is required", null)
                } else {
                    askNotifications()
                    DownloadService.progressListener = { done, total ->
                        channel?.invokeMethod("downloadProgress", mapOf("done" to done, "total" to total))
                    }
                    DownloadService.start(applicationContext, url, name, meta) { outcome ->
                        outcome.fold(
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("IMPORT_FAILED", it.message ?: it.javaClass.simpleName, null) },
                        )
                    }
                }
            }
            "takeFinishedDownloads" -> background(result) { DownloadService.takeFinished(applicationContext) }
            "openUrl" -> {
                val url = call.argument<String>("url") ?: ""
                if (!url.startsWith("https://")) {
                    result.success(false)
                } else {
                    val opened = runCatching {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }.isSuccess
                    result.success(opened)
                }
            }
            "privateDir" -> result.success(noBackupFilesDir.absolutePath)
            else -> result.notImplemented()
        }
    }

    /** Download progress shows in a notification; Android 13 and later ask first. */
    private fun askNotifications() {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), DOWNLOAD_NOTIFY_REQUEST)
        }
    }

    private fun pickArchive(result: MethodChannel.Result) {
        if (pendingImport != null) {
            result.error("BUSY", "The file picker is already open", null)
            return
        }
        // Many file managers label .7z and .rar as plain binary files, so
        // allow any file and check the contents after picking.
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
        try {
            pendingImport = result
            startActivityForResult(intent, IMPORT_REQUEST)
        } catch (e: ActivityNotFoundException) {
            pendingImport = null
            result.error("NO_PICKER", "No file picker is available", null)
        }
    }

    /** Runs an import on the file queue and answers with what [ModArchive.importArchive] returned. */
    private fun importIn(result: MethodChannel.Result, block: () -> Map<String, Any>) {
        io.execute {
            val outcome = runCatching { block() }
            mainHandler.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("IMPORT_FAILED", it.message ?: it.javaClass.simpleName, null) },
                )
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != IMPORT_REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pendingImport ?: return
        pendingImport = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        io.execute {
            val outcome = runCatching { ModArchive.importArchive(applicationContext, uri) }
            mainHandler.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("IMPORT_FAILED", it.message ?: it.javaClass.simpleName, null) },
                )
            }
        }
    }

    /** Runs [block] on [bg] and answers on the main thread; a thrown message goes to Dart as the error text. */
    private fun background(result: MethodChannel.Result, block: () -> Any?) {
        bg.execute {
            val outcome = runCatching { block() }
            mainHandler.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("FAILED", it.message ?: it.javaClass.simpleName, null) },
                )
            }
        }
    }

    private fun pairStart(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingNotify != null) {
                result.error("BUSY", "A permission request is already open", null)
                return
            }
            pendingNotify = result
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFY_REQUEST)
            return
        }
        startPairing(result, true)
    }

    private fun startPairing(result: MethodChannel.Result, notifications: Boolean) {
        try {
            PairingService.start(this)
            result.success(notifications)
        } catch (t: Throwable) {
            result.error("PAIR_FAILED", t.message, null)
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFY_REQUEST) return
        val result = pendingNotify ?: return
        pendingNotify = null
        startPairing(result, grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
    }

    private fun status(): Map<String, Any?> {
        val helper = Helper.running(applicationContext)
        val wireless = runCatching { Settings.Global.getInt(contentResolver, "adb_wifi_enabled", 0) == 1 }.getOrDefault(false)
        val running = runCatching { Shizuku.pingBinder() }.getOrDefault(false)
        val preV11 = running && runCatching { Shizuku.isPreV11() }.getOrDefault(false)
        val granted = running && !preV11 && runCatching {
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)
        return mapOf(
            "shizukuInstalled" to isInstalled(SHIZUKU_PACKAGE),
            "running" to running,
            "preV11" to preV11,
            "version" to if (running) runCatching { Shizuku.getVersion() }.getOrDefault(-1) else -1,
            "serverUid" to if (running) runCatching { Shizuku.getUid() }.getOrDefault(-1) else -1,
            "granted" to granted,
            "serviceBound" to (if (fileService is HelperClient) helper else fileService?.asBinder()?.pingBinder() == true),
            "helperRunning" to helper,
            "adbPaired" to Helper.paired(applicationContext),
            "wirelessDebugging" to wireless,
            "sdkInt" to Build.VERSION.SDK_INT,
            "androidVersion" to Build.VERSION.RELEASE,
            "device" to "${Build.MANUFACTURER} ${Build.MODEL}",
        )
    }

    private fun requestPermission(result: MethodChannel.Result) {
        try {
            when {
                !Shizuku.pingBinder() -> result.error("NOT_RUNNING", "Shizuku isn't running", null)
                Shizuku.isPreV11() -> result.error("TOO_OLD", "Shizuku is too old; update it", null)
                Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED -> result.success(true)
                Shizuku.shouldShowRequestPermissionRationale() -> result.success(false)
                pendingPermission != null -> result.error("BUSY", "A permission request is already open", null)
                else -> {
                    pendingPermission = result
                    Shizuku.requestPermission(PERMISSION_REQUEST)
                }
            }
        } catch (t: Throwable) {
            pendingPermission = null
            result.error("PERMISSION_FAILED", t.message, null)
        }
    }

    private fun bind(result: MethodChannel.Result) {
        // The app's own helper comes first when it's running; Shizuku otherwise.
        bg.execute {
            val helper = if (Helper.running(applicationContext)) Helper.client(applicationContext) else null
            val uid = helper?.let { runCatching { it.uid() }.getOrNull() }
            mainHandler.post {
                if (helper != null && uid != null) {
                    fileService = helper
                    result.success(uid)
                } else {
                    if (fileService is HelperClient) fileService = null
                    bindShizuku(result)
                }
            }
        }
    }

    private fun bindShizuku(result: MethodChannel.Result) {
        val existing = fileService
        if (existing != null && existing.asBinder().pingBinder()) {
            result.success(runCatching { existing.uid() }.getOrDefault(-1))
            return
        }
        fileService = null
        pendingBinds.add(result)
        if (pendingBinds.size > 1) return
        try {
            Shizuku.bindUserService(serviceArgs, connection)
        } catch (t: Throwable) {
            finishBinds { it.error("BIND_FAILED", t.message, null) }
        }
    }

    private fun finishBinds(action: (MethodChannel.Result) -> Unit) {
        mainHandler.post {
            val waiting = pendingBinds.toList()
            pendingBinds.clear()
            waiting.forEach(action)
        }
    }

    /**
     * Runs a list call that writes its entries into a temporary file in the
     * app's cache, then hands Dart the usual reply with "entries" added.
     */
    private fun listed(call: (ParcelFileDescriptor) -> String): String {
        val tmp = File.createTempFile("list", ".json", cacheDir)
        try {
            val mode = ParcelFileDescriptor.MODE_WRITE_ONLY or ParcelFileDescriptor.MODE_TRUNCATE
            val status = JSONObject(ParcelFileDescriptor.open(tmp, mode).use { call(it) })
            if (status.optBoolean("ok")) status.put("entries", JSONArray(tmp.readText()))
            return status.toString()
        } finally {
            tmp.delete()
        }
    }

    private fun fileCall(result: MethodChannel.Result, block: (IFileService) -> String) {
        val service = fileService
        if (service == null) {
            result.error("NOT_BOUND", "The file service isn't connected", null)
            return
        }
        io.execute {
            val outcome = runCatching { block(service) }
            mainHandler.post {
                outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("REMOTE_FAILED", it.message, null) },
                )
            }
        }
    }

    private fun packages(names: List<String>): Map<String, String?> =
        names.associateWith { name ->
            runCatching {
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    packageManager.getPackageInfo(name, PackageManager.PackageInfoFlags.of(0))
                } else {
                    @Suppress("DEPRECATION")
                    packageManager.getPackageInfo(name, 0)
                }
                info.versionName ?: "installed"
            }.getOrNull()
        }

    /** Where an installed app's APK files and native libraries are, for reading only. */
    private fun apkInfo(name: String): Map<String, Any?>? =
        runCatching {
            val app = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getApplicationInfo(name, PackageManager.ApplicationInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                packageManager.getApplicationInfo(name, 0)
            }
            mapOf(
                "sourceDir" to app.sourceDir,
                "splitSourceDirs" to (app.splitSourceDirs?.toList() ?: emptyList<String>()),
                "nativeLibraryDir" to app.nativeLibraryDir,
            )
        }.getOrNull()

    private fun isInstalled(name: String): Boolean = packages(listOf(name))[name] != null

    companion object {
        private const val CHANNEL = "kmm/shizuku"
        private const val PERMISSION_REQUEST = 4201
        private const val IMPORT_REQUEST = 4202
        private const val NOTIFY_REQUEST = 4203
        private const val DOWNLOAD_NOTIFY_REQUEST = 4204
        private const val SERVICE_VERSION = 5
        private const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
    }
}
