package com.wowzee.loca.tvremote

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper

/**
 * Finds Android TVs advertising the remote service on the local network.
 *
 * Uses the framework's NsdManager, so there is no third-party mDNS dependency.
 * Service type matches what androidtvremote2 discovers: _androidtvremote2._tcp.
 */
class TvRemoteDiscovery(
    private val context: Context,
    /** Defaults to Android TV Remote v2; pass _wowzee._tcp. to find our own
     *  kiosks, which is the only path that works on panels without Google's
     *  remote stack. */
    private val serviceType: String = SERVICE_TYPE,
) {

    companion object {
        const val SERVICE_TYPE = "_androidtvremote2._tcp."
    }

    data class Discovered(val name: String, val host: String, val port: Int)

    private var nsdManager: NsdManager? = null
    private var listener: NsdManager.DiscoveryListener? = null
    private val main = Handler(Looper.getMainLooper())
    private val found = mutableMapOf<String, Discovered>()

    fun start(onFound: (Discovered) -> Unit, onError: (String) -> Unit) {
        stop()
        found.clear()
        val manager = context.getSystemService(Context.NSD_SERVICE) as? NsdManager
        if (manager == null) {
            onError("NSD service unavailable on this device")
            return
        }
        nsdManager = manager

        val discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                resolve(manager, serviceInfo, onFound)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                found.remove(serviceInfo.serviceName)
            }

            override fun onDiscoveryStopped(serviceType: String) {}

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                main.post { onError("Discovery failed to start (code $errorCode)") }
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        listener = discoveryListener

        try {
            manager.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
        } catch (e: Exception) {
            onError("Discovery failed: ${e.message}")
        }
    }

    private fun resolve(
        manager: NsdManager,
        info: NsdServiceInfo,
        onFound: (Discovered) -> Unit,
    ) {
        // resolveService is deprecated on API 34+ in favour of registerServiceInfoCallback,
        // but remains functional and is the only option below 34. Kept for compatibility
        // across the TV fleet, which skews to older Android TV builds.
        @Suppress("DEPRECATION")
        manager.resolveService(info, object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}

            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                val host = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    serviceInfo.hostAddresses.firstOrNull()?.hostAddress
                } else {
                    @Suppress("DEPRECATION")
                    serviceInfo.host?.hostAddress
                } ?: return

                val item = Discovered(
                    name = serviceInfo.serviceName ?: host,
                    host = host,
                    port = serviceInfo.port,
                )
                if (found.put(item.name, item) == null) {
                    main.post { onFound(item) }
                }
            }
        })
    }

    fun stop() {
        val manager = nsdManager
        val current = listener
        if (manager != null && current != null) {
            try {
                manager.stopServiceDiscovery(current)
            } catch (_: Exception) {
                // Already stopped; nothing to unwind.
            }
        }
        listener = null
        nsdManager = null
    }
}
