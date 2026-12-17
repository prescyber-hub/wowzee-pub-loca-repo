package com.wowzee.loca.tvremote

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import android.util.Log

/**
 * Advertises this device as a Wowzee peer over mDNS.
 *
 * Registered by the TV running in kiosk mode so a phone can find it directly,
 * without any vendor protocol and without the browser share-page handshake.
 * That matters because the panels we have do not ship Google's Android TV
 * Remote stack -- Cast and AirPlay are the only standard services they expose,
 * and neither can serve a locally downloaded file. Announcing our own service
 * sidesteps the whole question: once the phone sees _wowzee._tcp it can post
 * straight to the kiosk's microserver.
 *
 * Uses NsdManager, which takes the multicast lock for us.
 */
class TvRemoteAdvertiser(private val context: Context) {

    companion object {
        private const val TAG = "TvRemoteAdvertiser"
        const val SERVICE_TYPE = "_wowzee._tcp."
    }

    private var nsdManager: NsdManager? = null
    private var listener: NsdManager.RegistrationListener? = null
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var registeredName: String? = null
    val currentName: String? get() = registeredName

    fun register(
        port: Int,
        serviceName: String,
        onRegistered: (String) -> Unit,
        onError: (String) -> Unit,
    ) {
        unregister()

        val manager = context.getSystemService(Context.NSD_SERVICE) as? NsdManager
        if (manager == null) {
            onError("NSD service unavailable on this device")
            return
        }
        nsdManager = manager

        val info = NsdServiceInfo().apply {
            this.serviceName = serviceName
            this.serviceType = SERVICE_TYPE
            this.port = port
        }

        val regListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) {
                // Android appends a suffix on name collision, so report back the
                // name that was actually taken rather than the one requested.
                val actual = info.serviceName ?: serviceName
                registeredName = actual
                Log.i(TAG, "registered $actual on $port")
                main.post { onRegistered(actual) }
            }

            override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "registration failed: $errorCode")
                main.post { onError("Registration failed (code $errorCode)") }
            }

            override fun onServiceUnregistered(info: NsdServiceInfo) {
                registeredName = null
            }

            override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "unregistration failed: $errorCode")
            }
        }
        listener = regListener

        try {
            manager.registerService(info, NsdManager.PROTOCOL_DNS_SD, regListener)
        } catch (e: Exception) {
            onError("Registration failed: ${e.message}")
        }
    }

    fun unregister() {
        val manager = nsdManager
        val current = listener
        if (manager != null && current != null) {
            try {
                manager.unregisterService(current)
            } catch (_: Exception) {
                // Already gone; nothing to unwind.
            }
        }
        listener = null
        nsdManager = null
        registeredName = null
    }
}
