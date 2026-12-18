package io.github.branded4lifee.kotormodmanager

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.net.InetAddress
import java.net.NetworkInterface
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Finds this phone's Wireless debugging ports. Android announces them on
 * the local network (mDNS): one for pairing while the pairing code screen
 * is open, and one for connecting while Wireless debugging is on. Other
 * phones on the same Wi-Fi announce theirs too, so only services whose
 * address belongs to this phone count.
 */
class AdbServiceWatcher(context: Context, private val type: String, private val onPort: (Int) -> Unit) {

    private val nsd = context.applicationContext.getSystemService(NsdManager::class.java)
    private val resolver = Executors.newSingleThreadExecutor()
    private var listener: NsdManager.DiscoveryListener? = null

    fun start() {
        if (listener != null) return
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                runCatching { resolver.execute { resolve(serviceInfo)?.let(onPort) } }
            }
        }
        listener = l
        nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, l)
    }

    fun stop() {
        listener?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        listener = null
        resolver.shutdownNow()
    }

    @Suppress("DEPRECATION")
    private fun resolve(info: NsdServiceInfo): Int? {
        val done = CountDownLatch(1)
        var port: Int? = null
        try {
            nsd.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    done.countDown()
                }

                override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                    val host = serviceInfo.host
                    if (host != null && isThisPhone(host) && serviceInfo.port > 0) port = serviceInfo.port
                    done.countDown()
                }
            })
            done.await(4, TimeUnit.SECONDS)
        } catch (_: Throwable) {
        }
        return port
    }

    companion object {
        fun isThisPhone(host: InetAddress): Boolean {
            if (host.isLoopbackAddress) return true
            val bytes = host.address
            return runCatching {
                NetworkInterface.getNetworkInterfaces().toList().any { nif ->
                    nif.inetAddresses.toList().any { it.address.contentEquals(bytes) }
                }
            }.getOrDefault(false)
        }

        /** The first matching port within [timeoutMs], or null. */
        fun find(context: Context, type: String, timeoutMs: Long): Int? {
            val found = CountDownLatch(1)
            var port: Int? = null
            val watcher = AdbServiceWatcher(context, type) {
                if (port == null) port = it
                found.countDown()
            }
            try {
                watcher.start()
                found.await(timeoutMs, TimeUnit.MILLISECONDS)
            } finally {
                watcher.stop()
            }
            return port
        }

        const val PAIRING = "_adb-tls-pairing._tcp"
        const val CONNECT = "_adb-tls-connect._tcp"
    }
}
