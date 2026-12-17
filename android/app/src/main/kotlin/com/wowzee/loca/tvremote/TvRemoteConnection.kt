package com.wowzee.loca.tvremote

import android.os.Handler
import android.os.Looper
import android.util.Log
import com.loca_v6.tvremote.proto.RemoteProto
import java.io.InputStream
import java.io.OutputStream
import java.net.URI
import javax.net.ssl.SSLSocket

/**
 * Control half of the Android TV Remote protocol v2 (port 6466).
 *
 * Ported from tronikos/androidtvremote2 (Apache-2.0), remote.py.
 *
 * Only usable once [TvRemotePairing] has succeeded for this TV -- the TV
 * recognises us by the client certificate stored during pairing. The connection
 * is long-lived: the TV sends periodic pings we must answer, and pushes state
 * changes (foreground app, power, volume) which we surface to Dart.
 *
 * [launchApp] is the workhorse for the Wowzee bootstrap flow. Pass a URL and the
 * TV opens it in its browser (that is the "Install app" step, pointing at the
 * phone's /share endpoint); pass an app id and the TV foregrounds that app
 * (the "Launch app" step). Same call, different argument.
 */
class TvRemoteConnection(
    private val host: String,
    private val port: Int = 6466,
    private val deviceModel: String = "Wowzee",
    private val deviceVendor: String = "loca_v6",
    private val packageName: String = "com.example.loca_v6",
    private val appVersion: String = "1.0.0",
) {
    companion object {
        private const val TAG = "TvRemoteConnection"
        private const val SET_ACTIVE_VALUE = 622
    }

    private val main = Handler(Looper.getMainLooper())

    private var socket: SSLSocket? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private var worker: Thread? = null

    // "connected" means the TLS socket is up. "ready" means the control
    // handshake (configure -> set_active -> start) has completed and the TV
    // will actually act on keys. The surface pad must gate on ready, not on
    // the raw socket -- otherwise it flips to "connected" the instant TLS is
    // up, the UI enters the trackpad, and if the handshake then fails the pad
    // drops straight back to "Not paired".
    @Volatile private var connected = false
    @Volatile private var ready = false
    @Volatile private var readyFired = false

    var onConnected: (() -> Unit)? = null
    var onDisconnected: ((String?) -> Unit)? = null
    var onCurrentApp: ((String) -> Unit)? = null
    var onVolume: ((Int, Int, Boolean) -> Unit)? = null
    var onPowerState: ((Boolean) -> Unit)? = null
    var onError: ((String) -> Unit)? = null

    // Report "connected" only once the control handshake is complete, so the
    // surface pad lights up (and stays up) only when the TV is really driving.
    val isConnected: Boolean get() = connected && ready

    private fun markReady() {
        ready = true
        if (!readyFired) {
            readyFired = true
            main.post { onConnected?.invoke() }
        }
    }

    fun connect() {
        worker = Thread {
            try {
                val factory = TvRemoteCert.sslContext().socketFactory
                var handshakeError: Exception? = null
                for (protocols in listOf(
                    arrayOf("TLSv1.2", "TLSv1.3"),
                    arrayOf("TLSv1.2"),
                )) {
                    val s = try {
                        factory.createSocket(host, port) as SSLSocket
                    } catch (e: Exception) {
                        handshakeError = e
                        continue
                    }
                    try {
                        TvRemoteCert.configureSocket(s, protocols)
                        s.useClientMode = true
                        s.startHandshake()
                        s.soTimeout = 0
                        socket = s
                        break
                    } catch (e: Exception) {
                        handshakeError = e
                        Log.w(TAG, "handshake failed on ${protocols.joinToString()} — retrying", e)
                        try { s.close() } catch (_: Exception) {}
                    }
                }
                val s = socket
                    ?: throw handshakeError ?: IllegalStateException("TLS handshake failed")
                s.soTimeout = 0
                input = s.inputStream
                output = s.outputStream
                connected = true
                // onConnected is deferred to markReady() — after the control
                // handshake, not here on the bare TLS socket.
                readLoop()
            } catch (e: Exception) {
                Log.e(TAG, "connect failed", e)
                connected = false
                main.post { onError?.invoke("Connection failed: ${e.message}") }
                main.post { onDisconnected?.invoke(e.message) }
            }
        }.also { it.isDaemon = true; it.start() }
    }

    private fun send(msg: RemoteProto.RemoteMessage) {
        val out = output ?: throw IllegalStateException("Not connected")
        synchronized(out) {
            msg.writeDelimitedTo(out)
            out.flush()
        }
    }

    private fun readLoop() {
        val stream = input ?: return
        try {
            while (true) {
                val msg = RemoteProto.RemoteMessage.parseDelimitedFrom(stream) ?: break

                when {
                    msg.hasRemoteConfigure() -> {
                        // Identify ourselves, then the TV expects set_active.
                        send(
                            RemoteProto.RemoteMessage.newBuilder().setRemoteConfigure(
                                RemoteProto.RemoteConfigure.newBuilder()
                                    .setCode1(622)
                                    .setDeviceInfo(
                                        RemoteProto.RemoteDeviceInfo.newBuilder()
                                            .setModel(deviceModel)
                                            .setVendor(deviceVendor)
                                            .setUnknown1(1)
                                            .setUnknown2("1")
                                            .setPackageName(packageName)
                                            .setAppVersion(appVersion)
                                    )
                            ).build()
                        )
                    }

                    msg.hasRemoteSetActive() -> {
                        send(
                            RemoteProto.RemoteMessage.newBuilder().setRemoteSetActive(
                                RemoteProto.RemoteSetActive.newBuilder().setActive(SET_ACTIVE_VALUE)
                            ).build()
                        )
                        // configure + set_active round-tripped: the session is
                        // live and the TV will act on keys from here.
                        markReady()
                    }

                    msg.hasRemotePingRequest() -> {
                        // Keepalive. Missing these drops the session.
                        send(
                            RemoteProto.RemoteMessage.newBuilder().setRemotePingResponse(
                                RemoteProto.RemotePingResponse.newBuilder()
                                    .setVal1(msg.remotePingRequest.val1)
                            ).build()
                        )
                    }

                    msg.hasRemoteImeKeyInject() -> {
                        val app = msg.remoteImeKeyInject.appInfo.appPackage
                        if (app.isNotEmpty()) main.post { onCurrentApp?.invoke(app) }
                    }

                    msg.hasRemoteSetVolumeLevel() -> {
                        val v = msg.remoteSetVolumeLevel
                        main.post { onVolume?.invoke(v.volumeLevel, v.volumeMax, v.volumeMuted) }
                    }

                    msg.hasRemoteStart() -> {
                        // Our kiosk's server sends Start after set_active; some
                        // real TVs send it as the ready signal. Either way it
                        // confirms the session is live.
                        if (msg.remoteStart.started) markReady()
                        main.post { onPowerState?.invoke(msg.remoteStart.started) }
                    }

                    msg.hasRemoteError() -> {
                        main.post { onError?.invoke("TV reported a protocol error") }
                    }
                }
            }
            disconnected(null)
        } catch (e: Exception) {
            Log.w(TAG, "read loop ended", e)
            disconnected(e.message)
        }
    }

    private fun disconnected(reason: String?) {
        connected = false
        ready = false
        main.post { onDisconnected?.invoke(reason) }
    }

    /** Sends a key press. [keyCode] is a RemoteKeyCode enum number. */
    fun sendKey(keyCode: Int, longPress: Boolean = false) {
        val direction = if (longPress) {
            RemoteProto.RemoteDirection.START_LONG
        } else {
            RemoteProto.RemoteDirection.SHORT
        }
        send(
            RemoteProto.RemoteMessage.newBuilder().setRemoteKeyInject(
                RemoteProto.RemoteKeyInject.newBuilder()
                    .setKeyCode(RemoteProto.RemoteKeyCode.forNumber(keyCode))
                    .setDirection(direction)
            ).build()
        )
    }

    /**
     * Opens a URL or foregrounds an app on the TV.
     *
     * A http(s) URL is handed to the TV's default browser -- this is how the
     * phone points the TV at its own /share endpoint to sideload the APK.
     * An app id foregrounds that app instead.
     */
    fun launchApp(appLinkOrId: String) {
        // URLs/deep links pass through. Bare package ids (sideloaded kiosk) are
        // sent as the package name first — market://launch fails when the app
        // was never on Play. Some firmwares still accept market:// as fallback
        // only when the caller passes an explicit market URI.
        val appLink = when {
            hasUriScheme(appLinkOrId) -> appLinkOrId
            else -> appLinkOrId.trim()
        }
        send(
            RemoteProto.RemoteMessage.newBuilder().setRemoteAppLinkLaunchRequest(
                RemoteProto.RemoteAppLinkLaunchRequest.newBuilder().setAppLink(appLink)
            ).build()
        )
    }

    private fun hasUriScheme(value: String): Boolean =
        try {
            URI(value).scheme != null
        } catch (_: Exception) {
            false
        }

    fun close() {
        try { socket?.close() } catch (_: Exception) {}
        socket = null
        input = null
        output = null
        connected = false
    }
}
