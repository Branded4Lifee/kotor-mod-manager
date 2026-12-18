package io.github.branded4lifee.kotormodmanager

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import java.util.concurrent.Executors

/**
 * Pairs the app with Wireless debugging. The pairing code screen in
 * Settings closes when you leave it, so the code is typed into this
 * service's notification while that screen stays open. Once paired it
 * starts the helper right away.
 */
class PairingService : Service() {

    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var watcher: AdbServiceWatcher? = null

    @Volatile
    private var pairPort: Int? = null

    @Volatile
    private var pairing = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                goForeground(ask(null))
                watch()
                handler.removeCallbacksAndMessages(null)
                handler.postDelayed({ finish(null) }, TIMEOUT_MS)
            }
            ACTION_CODE -> {
                val code = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(KEY_CODE)?.toString()
                    ?.filter { it.isDigit() }
                goForeground(if (code.isNullOrEmpty()) ask("Type the 6-digit code.") else progress("Pairing…"))
                watch()
                if (!code.isNullOrEmpty()) pair(code)
            }
            ACTION_STOP -> finish(null)
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        watcher?.stop()
        watcher = null
        handler.removeCallbacksAndMessages(null)
        worker.shutdown()
        super.onDestroy()
    }

    private fun watch() {
        if (watcher != null) return
        watcher = AdbServiceWatcher(this, AdbServiceWatcher.PAIRING) { port ->
            val first = pairPort == null
            pairPort = port
            if (first && !pairing) show(ask(null))
        }.also { it.start() }
    }

    private fun pair(code: String) {
        if (pairing) return
        pairing = true
        worker.execute {
            try {
                var port = pairPort
                val deadline = System.currentTimeMillis() + 10_000
                while (port == null && System.currentTimeMillis() < deadline) {
                    Thread.sleep(250)
                    port = pairPort
                }
                if (port == null) {
                    show(ask("I can't see the pairing code screen. Keep it open, then type the code again."))
                    return@execute
                }
                val ok = runCatching { AdbManager.get(this).pair("127.0.0.1", port, code) }
                if (ok.getOrDefault(false) != true) {
                    val why = ok.exceptionOrNull()?.message?.let { " ($it)" } ?: ""
                    pairPort = null
                    show(ask("That code didn't work$why. If the code on screen changed, type the new one."))
                    return@execute
                }
                Helper.markPaired(this, true)
                show(progress("Paired. Turning on game file access…"))
                val started = runCatching { Helper.start(this) }
                finish(
                    if (started.isSuccess) "Paired, and game file access is on. You can go back to KOTOR Mod Manager."
                    else "Paired. Open KOTOR Mod Manager and tap Turn on access. ${started.exceptionOrNull()?.message ?: ""}",
                )
            } finally {
                pairing = false
            }
        }
    }

    private fun finish(message: String?) {
        handler.post {
            watcher?.stop()
            watcher = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
            if (message != null) {
                manager().notify(DONE_ID, base().setContentTitle("Wireless debugging").setContentText(message)
                    .setStyle(Notification.BigTextStyle().bigText(message)).setAutoCancel(true).build())
            }
            stopSelf()
        }
    }

    private fun manager(): NotificationManager {
        val m = getSystemService(NotificationManager::class.java)
        if (m.getNotificationChannel(CHANNEL) == null) {
            m.createNotificationChannel(
                NotificationChannel(CHANNEL, "Wireless debugging pairing", NotificationManager.IMPORTANCE_HIGH),
            )
        }
        return m
    }

    private fun base(): Notification.Builder {
        manager()
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_launcher)
            .setContentIntent(open)
    }

    private fun ask(note: String?): Notification {
        val found = pairPort != null
        val text = note ?: if (found) {
            "Pairing screen found. Tap Enter code and type the 6-digit code shown in Settings."
        } else {
            "In Developer options, open Wireless debugging and tap Pair device with pairing code. " +
                "Then tap Enter code here."
        }
        val reply = PendingIntent.getService(
            this, 1, Intent(this, PairingService::class.java).setAction(ACTION_CODE),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
        )
        val stop = PendingIntent.getService(
            this, 2, Intent(this, PairingService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val icon = Icon.createWithResource(this, R.drawable.ic_launcher)
        return base()
            .setContentTitle(if (found) "Enter the pairing code" else "Pair with Wireless debugging")
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(
                Notification.Action.Builder(icon, "Enter code", reply)
                    .addRemoteInput(RemoteInput.Builder(KEY_CODE).setLabel("6-digit pairing code").build())
                    .build(),
            )
            .addAction(Notification.Action.Builder(icon, "Cancel", stop).build())
            .build()
    }

    private fun progress(text: String): Notification =
        base().setContentTitle("Wireless debugging").setContentText(text).setOngoing(true).setProgress(0, 0, true).build()

    private fun show(n: Notification) {
        manager().notify(ID, n)
    }

    private fun goForeground(n: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(ID, n)
        }
    }

    companion object {
        private const val CHANNEL = "pairing"
        private const val ID = 7301
        private const val DONE_ID = 7302
        private const val KEY_CODE = "code"
        private const val TIMEOUT_MS = 10 * 60_000L
        const val ACTION_START = "kmm.pair.START"
        private const val ACTION_CODE = "kmm.pair.CODE"
        private const val ACTION_STOP = "kmm.pair.STOP"

        fun start(context: Context) {
            context.startForegroundService(Intent(context, PairingService::class.java).setAction(ACTION_START))
        }
    }
}
