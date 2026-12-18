package io.github.branded4lifee.kotormodmanager

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Downloads mod archives in a foreground service, so they keep going when
 * the user leaves the app, and shows progress in a notification with a
 * Cancel button. Downloads run one at a time in the order they were asked.
 *
 * When the app's screen is still there, the result goes straight back to
 * Flutter. When it isn't, the extracted archive is saved in
 * `finished-downloads.json` and Flutter picks it up with
 * [takeFinished] the next time it starts.
 */
class DownloadService : Service() {

    class Job(
        val id: Int,
        val url: String,
        val name: String,
        val meta: String?,
        @Volatile var callback: ((Result<Map<String, Any>>) -> Unit)?,
    ) {
        @Volatile var cancelled = false
    }

    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val queued = AtomicInteger(0)
    private var lastNote = 0L

    @Volatile private var current: Notification? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_CANCEL -> {
                jobs[intent.getIntExtra(EXTRA_ID, -1)]?.cancelled = true
                return START_NOT_STICKY
            }
            ACTION_START -> {
                val job = jobs[intent.getIntExtra(EXTRA_ID, -1)]
                if (job == null) {
                    if (queued.get() == 0) stopSelf(startId)
                    return START_NOT_STICKY
                }
                // Already busy: keep showing the running download.
                goForeground(current ?: progressNote(job, 0, 0, 0.0))
                queued.incrementAndGet()
                worker.execute { run(job) }
            }
            else -> if (queued.get() == 0) stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun run(job: Job) {
        val outcome = runCatching {
            if (job.cancelled) throw CancelledException()
            val started = System.currentTimeMillis()
            val file = Downloader.download(applicationContext, job.url, job.name, { job.cancelled }) { done, total ->
                val secs = (System.currentTimeMillis() - started) / 1000.0
                val now = System.currentTimeMillis()
                if (now - lastNote > 1000 || (total > 0 && done == total)) {
                    lastNote = now
                    show(progressNote(job, done, total, if (secs > 0) done / secs else 0.0))
                }
                handler.post { progressListener?.invoke(done, total) }
            }
            try {
                show(openingNote(job))
                ModArchive.importArchive(applicationContext, Uri.fromFile(file))
            } finally {
                file.delete()
            }
        }
        handler.post {
            val callback = job.callback
            outcome.onSuccess { archive ->
                if (callback != null) callback(Result.success(archive)) else saveFinished(this, job, archive)
                doneNote(job, "${job.name} downloaded", "Added to your mods.")
            }
            outcome.onFailure { err ->
                callback?.invoke(Result.failure(err))
                if (err is CancelledException) {
                    doneNote(job, "${job.name} cancelled", "The download was stopped.")
                } else {
                    doneNote(job, "${job.name} didn't download", err.message ?: err.javaClass.simpleName)
                }
            }
            jobs.remove(job.id)
            if (queued.decrementAndGet() == 0) {
                current = null
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
    }

    // ---- notifications ----

    private fun channel() {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Mod downloads", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Progress of mod downloads"
                }
            )
        }
    }

    private fun openApp(): PendingIntent = PendingIntent.getActivity(
        this, 0,
        Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun builder(): Notification.Builder {
        channel()
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher)
            .setContentIntent(openApp())
    }

    private fun waiting(): String {
        val more = queued.get() - 1
        return if (more > 0) " · $more more waiting" else ""
    }

    private fun progressNote(job: Job, done: Long, total: Long, speed: Double): Notification {
        val cancel = PendingIntent.getService(
            this, job.id,
            Intent(this, DownloadService::class.java).setAction(ACTION_CANCEL).putExtra(EXTRA_ID, job.id),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val text = when {
            total > 0 -> "${size(done)} of ${size(total)} · ${size(speed.toLong())}/s"
            done > 0 -> "${size(done)} · ${size(speed.toLong())}/s"
            else -> "Starting…"
        } + waiting()
        val b = builder()
            .setContentTitle("Downloading ${job.name}")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(null, "Cancel", cancel).build())
        if (total > 0) b.setProgress(1000, (done * 1000 / total).toInt(), false) else b.setProgress(0, 0, true)
        return b.build()
    }

    private fun openingNote(job: Job): Notification = builder()
        .setContentTitle("Opening ${job.name}")
        .setContentText("Unpacking the archive" + waiting())
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setProgress(0, 0, true)
        .build()

    private fun doneNote(job: Job, title: String, text: String) {
        val n = builder()
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(DONE_BASE + job.id, n)
    }

    private fun show(n: Notification) {
        current = n
        getSystemService(NotificationManager::class.java).notify(NOTE_ID, n)
    }

    private fun goForeground(n: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTE_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTE_ID, n)
        }
    }

    class CancelledException : Exception("Download cancelled")

    companion object {
        private const val CHANNEL_ID = "downloads"
        private const val NOTE_ID = 7301
        private const val DONE_BASE = 7400
        private const val ACTION_START = "start"
        private const val ACTION_CANCEL = "cancel"
        private const val EXTRA_ID = "id"
        private const val FINISHED = "finished-downloads.json"

        private val jobs = ConcurrentHashMap<Int, Job>()
        private val nextId = AtomicInteger(1)

        /** Download progress for the app's screen: bytes done, bytes in all (0 when unknown). */
        @Volatile var progressListener: ((Long, Long) -> Unit)? = null

        /** Queues a download; [callback] runs on the main thread when it ends. */
        fun start(context: Context, url: String, name: String, meta: String?, callback: (Result<Map<String, Any>>) -> Unit) {
            require(url.startsWith("https://")) { "Only secure (https) downloads are allowed" }
            val job = Job(nextId.getAndIncrement(), url, name, meta, callback)
            jobs[job.id] = job
            val intent = Intent(context, DownloadService::class.java).setAction(ACTION_START).putExtra(EXTRA_ID, job.id)
            context.startForegroundService(intent)
        }

        /** The app's screen is closing: results of running downloads are saved instead. */
        fun detach() {
            for (j in jobs.values) j.callback = null
            progressListener = null
        }

        @Synchronized
        private fun saveFinished(context: Context, job: Job, archive: Map<String, Any>) {
            val file = File(context.filesDir, FINISHED)
            val list = if (file.exists()) runCatching { JSONArray(file.readText()) }.getOrDefault(JSONArray()) else JSONArray()
            list.put(JSONObject().put("meta", job.meta ?: JSONObject.NULL).put("archive", JSONObject(archive)))
            val tmp = File(context.filesDir, "$FINISHED.tmp")
            tmp.writeText(list.toString())
            tmp.renameTo(file)
        }

        /** Downloads that finished while the app's screen was gone, as JSON; each handed out once. */
        @Synchronized
        fun takeFinished(context: Context): String {
            val file = File(context.filesDir, FINISHED)
            if (!file.exists()) return "[]"
            val text = file.readText()
            file.delete()
            return text
        }

        private fun size(bytes: Long): String = when {
            bytes >= 1L shl 30 -> String.format("%.2f GB", bytes / (1L shl 30).toDouble())
            bytes >= 1L shl 20 -> String.format("%.1f MB", bytes / (1L shl 20).toDouble())
            bytes >= 1L shl 10 -> String.format("%.0f KB", bytes / (1L shl 10).toDouble())
            else -> "$bytes B"
        }
    }
}
