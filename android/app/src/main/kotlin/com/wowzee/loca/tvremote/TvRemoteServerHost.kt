package com.wowzee.loca.tvremote

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.polo.wire.protobuf.PoloProto
import com.loca_v6.tvremote.proto.RemoteProto
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.math.BigInteger
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/**
 * The TV half of the Android TV Remote protocol v2 -- hosts the pairing
 * server (6467) and remote server (6466) that [TvRemotePairing] /
 * [TvRemoteConnection] normally talk to on a REAL Android TV.
 *
 * Ported from android_tv_cli/cli_tv_simulator.py's Tv/RemoteServer classes
 * (the only previously-working reference implementation of this role),
 * reusing this app's existing protobuf classes and framing
 * (writeDelimitedTo/parseDelimitedFrom) rather than hand-rolling varints.
 *
 * Why this exists: mechanism_androidtvremote2_symmetric_20260914.md marks
 * "same library both apps (TvRemoteServerHost)" as planned/not-built -- the
 * protocol had only been validated against the Python simulator. Without it,
 * a second loca_v6 instance (the "TV") has no server to pair against, so
 * tv.isConnected never goes true on the controlling phone, which is why the
 * surface pad silently does nothing even when streaming works fine over the
 * separate 8440 HTTP channel.
 *
 * Scope of this first pass: the full pairing + remote handshake, trust
 * persistence, and ping keepalive -- everything needed for
 * [TvRemoteConnection.isConnected] to go true against a real device running
 * this APK. Inbound key presses and app-link requests are surfaced via
 * callbacks, not yet wired into kiosk navigation -- that's a separate,
 * follow-on piece.
 */
class TvRemoteServerHost(private val context: Context) {
    companion object {
        private const val TAG = "TvRemoteServerHost"
        const val PAIRING_PORT = 6467
        const val REMOTE_PORT = 6466
        private const val SET_ACTIVE_VALUE = 622
        private const val PING_INTERVAL_MS = 8_000L
        private const val PING_TIMEOUT_MS = PING_INTERVAL_MS * 4 + 5_000L
    }

    private val main = Handler(Looper.getMainLooper())
    private val running = AtomicBoolean(false)

    private var pairingSocket: SSLServerSocket? = null
    private var remoteSocket: SSLServerSocket? = null
    private var pairingThread: Thread? = null
    private var remoteThread: Thread? = null

    /** SHA-256 fingerprint (hex) -> ISO timestamp, persisted across restarts. */
    private val trusted = ConcurrentHashMap<String, String>()
    private val trustFile: File get() = File(context.filesDir, "tv_remote_server_trusted.json")

    var onPinRequired: ((String) -> Unit)? = null
    var onPaired: ((String) -> Unit)? = null
    var onPairingFailed: ((String) -> Unit)? = null
    var onClientConnected: ((String) -> Unit)? = null
    var onClientDisconnected: ((String?) -> Unit)? = null
    var onKeyReceived: ((String, String) -> Unit)? = null // keyName, direction
    var onAppLinkRequested: ((String) -> Unit)? = null
    var onError: ((String) -> Unit)? = null

    val isRunning: Boolean get() = running.get()

    fun start() {
        if (running.getAndSet(true)) return
        TvRemoteServerCert.init(context)
        loadTrusted()
        try {
            val factory = TvRemoteServerCert.sslContext().serverSocketFactory
            pairingSocket = (factory.createServerSocket(PAIRING_PORT) as SSLServerSocket).apply {
                needClientAuth = true
                soTimeout = 500
            }
            remoteSocket = (factory.createServerSocket(REMOTE_PORT) as SSLServerSocket).apply {
                needClientAuth = true
                soTimeout = 500
            }
        } catch (e: Exception) {
            running.set(false)
            Log.e(TAG, "failed to bind server sockets", e)
            main.post { onError?.invoke("Could not start TV remote server: ${e.message}") }
            return
        }
        pairingThread = Thread({ acceptLoop(pairingSocket!!, ::handlePairing) }, "tvremote-pairing-accept")
            .also { it.isDaemon = true; it.start() }
        remoteThread = Thread({ acceptLoop(remoteSocket!!, ::handleRemote) }, "tvremote-remote-accept")
            .also { it.isDaemon = true; it.start() }
        Log.i(TAG, "listening: pairing=:$PAIRING_PORT remote=:$REMOTE_PORT")
    }

    fun stop() {
        if (!running.getAndSet(false)) return
        try { pairingSocket?.close() } catch (_: Exception) {}
        try { remoteSocket?.close() } catch (_: Exception) {}
        pairingSocket = null
        remoteSocket = null
        pairingThread = null
        remoteThread = null
    }

    // ---- accept loops -------------------------------------------------------

    private fun acceptLoop(server: ServerSocket, handler: (SSLSocket) -> Unit) {
        while (running.get()) {
            val socket = try {
                server.accept() as SSLSocket
            } catch (e: java.net.SocketTimeoutException) {
                continue
            } catch (e: Exception) {
                if (running.get()) Log.w(TAG, "accept failed", e)
                return
            }
            Thread({
                try {
                    socket.startHandshake()
                    handler(socket)
                } catch (e: Exception) {
                    Log.w(TAG, "connection handler failed", e)
                    main.post { onError?.invoke(e.message ?: "TV remote connection error") }
                } finally {
                    try { socket.close() } catch (_: Exception) {}
                }
            }, "tvremote-conn").also { it.isDaemon = true; it.start() }
        }
    }

    private fun peerCert(socket: SSLSocket): X509Certificate? =
        try { socket.session.peerCertificates.firstOrNull() as? X509Certificate } catch (_: Exception) { null }

    private fun fingerprint(cert: X509Certificate): String =
        MessageDigest.getInstance("SHA-256").digest(cert.encoded).joinToString("") { "%02x".format(it) }

    // ---- pairing (6467) -------------------------------------------------------

    private fun handlePairing(socket: SSLSocket) {
        val client = peerCert(socket) ?: run {
            Log.w(TAG, "pairing connection presented no client certificate")
            return
        }
        val input = socket.inputStream
        val output = socket.outputStream
        val serverCert = TvRemoteServerCert.ensureKeyPair()

        fun send(msg: PoloProto.OuterMessage) = synchronized(output) {
            msg.writeDelimitedTo(output); output.flush()
        }
        fun ok() = PoloProto.OuterMessage.newBuilder()
            .setProtocolVersion(2).setStatus(PoloProto.OuterMessage.Status.STATUS_OK)
        fun expect(timeoutMs: Int): PoloProto.OuterMessage? {
            socket.soTimeout = timeoutMs
            return PoloProto.OuterMessage.parseDelimitedFrom(input)
        }

        val request = expect(10_000) ?: return
        if (!request.hasPairingRequest()) return
        send(ok().setPairingRequestAck(
            PoloProto.PairingRequestAck.newBuilder().setServerName("Wowzee TV")
        ).build())

        val options = expect(10_000) ?: return
        if (!options.hasOptions()) return
        send(ok().setOptions(
            PoloProto.Options.newBuilder()
                .addInputEncodings(PoloProto.Options.Encoding.newBuilder()
                    .setType(PoloProto.Options.Encoding.EncodingType.ENCODING_TYPE_HEXADECIMAL).setSymbolLength(6))
                .addOutputEncodings(PoloProto.Options.Encoding.newBuilder()
                    .setType(PoloProto.Options.Encoding.EncodingType.ENCODING_TYPE_HEXADECIMAL).setSymbolLength(6))
                .setPreferredRole(PoloProto.Options.RoleType.ROLE_TYPE_OUTPUT)
        ).build())

        val configuration = expect(10_000) ?: return
        if (!configuration.hasConfiguration()) return
        send(ok().setConfigurationAck(PoloProto.ConfigurationAck.newBuilder()).build())

        // Same digest formula as TvRemotePairing.submitCode, roles reversed:
        // checksum is the first digest byte over a provisional "00<suffix>"
        // pin, same as cli_tv_simulator.py's pairing_digest().
        val suffix = ByteArray(2).also { SecureRandom().nextBytes(it) }
            .joinToString("") { "%02X".format(it) }
        val (cMod, cExp) = modulusAndExponent(client)
        val (sMod, sExp) = modulusAndExponent(serverCert)
        fun digestFor(pinTail: String): ByteArray =
            MessageDigest.getInstance("SHA-256").apply {
                update(hexToBytes(cMod.toString(16).uppercase()))
                update(hexToBytes("0" + cExp.toString(16).uppercase()))
                update(hexToBytes(sMod.toString(16).uppercase()))
                update(hexToBytes("0" + sExp.toString(16).uppercase()))
                update(hexToBytes(pinTail))
            }.digest()
        val checksum = digestFor(suffix)[0].toInt() and 0xFF
        val pin = "%02X".format(checksum) + suffix
        Log.i(TAG, "pairing PIN ready (shown on-screen, not logged in full)")
        main.post { onPinRequired?.invoke(pin) }

        val secretMsg = expect(60_000) ?: run {
            main.post { onPairingFailed?.invoke("Pairing code was not entered in time") }
            return
        }
        if (!secretMsg.hasSecret()) return
        // The secret hashes the 4-char tail only, never the checksum byte --
        // TvRemotePairing.submitCode() hashes code.substring(2). Hashing the
        // full 6-char pin here made every correct code fail as
        // STATUS_BAD_SECRET (seen on the Vitron kiosk, 2026-10-15).
        val expected = digestFor(suffix)
        val got = secretMsg.secret.secret.toByteArray()
        if (!expected.contentEquals(got)) {
            send(PoloProto.OuterMessage.newBuilder()
                .setProtocolVersion(2).setStatus(PoloProto.OuterMessage.Status.STATUS_BAD_SECRET).build())
            main.post { onPairingFailed?.invoke("Pairing code did not match") }
            return
        }
        trustClient(client)
        send(ok().setSecretAck(
            PoloProto.SecretAck.newBuilder().setSecret(com.google.protobuf.ByteString.copyFrom(expected))
        ).build())
        main.post { onPaired?.invoke(fingerprint(client).take(12)) }
    }

    // ---- remote control (6466) -----------------------------------------------

    private fun handleRemote(socket: SSLSocket) {
        val client = peerCert(socket) ?: return
        val fp = fingerprint(client)
        if (!trusted.containsKey(fp)) {
            Log.w(TAG, "rejecting untrusted client $fp on remote port")
            return
        }
        val input = socket.inputStream
        val output = socket.outputStream
        fun send(msg: RemoteProto.RemoteMessage) = synchronized(output) {
            msg.writeDelimitedTo(output); output.flush()
        }

        send(RemoteProto.RemoteMessage.newBuilder().setRemoteConfigure(
            RemoteProto.RemoteConfigure.newBuilder().setCode1(SET_ACTIVE_VALUE)
                .setDeviceInfo(RemoteProto.RemoteDeviceInfo.newBuilder()
                    .setModel("Wowzee TV").setVendor("loca_v6").setUnknown1(1).setUnknown2("1")
                    .setPackageName("com.example.loca_v6").setAppVersion("1.0.0"))
        ).build())
        socket.soTimeout = 8_000
        val configureReply = RemoteProto.RemoteMessage.parseDelimitedFrom(input)
        if (configureReply == null || !configureReply.hasRemoteConfigure()) return

        send(RemoteProto.RemoteMessage.newBuilder().setRemoteSetActive(
            RemoteProto.RemoteSetActive.newBuilder().setActive(SET_ACTIVE_VALUE)
        ).build())
        val activeReply = RemoteProto.RemoteMessage.parseDelimitedFrom(input)
        if (activeReply == null || !activeReply.hasRemoteSetActive()) return

        send(RemoteProto.RemoteMessage.newBuilder().setRemoteStart(
            RemoteProto.RemoteStart.newBuilder().setStarted(true)
        ).build())
        main.post { onClientConnected?.invoke(fp.take(12)) }

        var pingN = 0
        var lastPingSentAt = System.currentTimeMillis()
        var awaitingPong = false
        socket.soTimeout = 1_000
        var disconnectReason: String? = null
        try {
            while (running.get()) {
                val now = System.currentTimeMillis()
                if (!awaitingPong && now - lastPingSentAt >= PING_INTERVAL_MS) {
                    pingN++
                    send(RemoteProto.RemoteMessage.newBuilder().setRemotePingRequest(
                        RemoteProto.RemotePingRequest.newBuilder().setVal1(pingN)
                    ).build())
                    lastPingSentAt = now
                    awaitingPong = true
                } else if (awaitingPong && now - lastPingSentAt > PING_TIMEOUT_MS) {
                    disconnectReason = "ping timeout (a real TV would drop the connection here)"
                    break
                }
                // soTimeout is 1s so we can send pings; some Android SSL stacks
                // throw IOException("Read timed out") instead of
                // SocketTimeoutException — both must stay in the loop or the
                // UI flaps Connected ↔ "Remote dropped / Read timed out".
                val msg = try {
                    RemoteProto.RemoteMessage.parseDelimitedFrom(input)
                } catch (e: java.net.SocketTimeoutException) {
                    null
                } catch (e: java.io.IOException) {
                    val m = e.message ?: ""
                    if (m.contains("timed out", ignoreCase = true) ||
                        m.contains("Timeout", ignoreCase = true)) {
                        null
                    } else {
                        throw e
                    }
                }
                if (msg == null) continue
                when {
                    msg.hasRemotePingResponse() -> awaitingPong = false
                    msg.hasRemotePingRequest() -> send(RemoteProto.RemoteMessage.newBuilder()
                        .setRemotePingResponse(RemoteProto.RemotePingResponse.newBuilder()
                            .setVal1(msg.remotePingRequest.val1)).build())
                    msg.hasRemoteKeyInject() -> {
                        val name = msg.remoteKeyInject.keyCode.name
                        val direction = msg.remoteKeyInject.direction.name
                        main.post { onKeyReceived?.invoke(name, direction) }
                    }
                    msg.hasRemoteAppLinkLaunchRequest() ->
                        main.post { onAppLinkRequested?.invoke(msg.remoteAppLinkLaunchRequest.appLink) }
                    msg.hasRemoteError() ->
                        main.post { onError?.invoke("Remote peer reported a protocol error") }
                }
            }
        } catch (e: Exception) {
            disconnectReason = e.message
        }
        main.post { onClientDisconnected?.invoke(disconnectReason) }
    }

    // ---- trust persistence ----------------------------------------------------

    private fun trustClient(cert: X509Certificate) {
        val fp = fingerprint(cert)
        trusted[fp] = java.time.Instant.now().toString()
        saveTrusted()
    }

    private fun loadTrusted() {
        try {
            if (!trustFile.exists()) return
            val arr = JSONArray(trustFile.readText())
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                trusted[o.getString("fingerprint")] = o.optString("at", "")
            }
        } catch (_: Exception) {
            // Corrupt/unreadable trust store: start empty, clients re-pair.
        }
    }

    private fun saveTrusted() {
        try {
            val arr = JSONArray()
            for ((fp, at) in trusted) {
                arr.put(JSONObject().put("fingerprint", fp).put("at", at))
            }
            trustFile.writeText(arr.toString())
        } catch (e: Exception) {
            Log.w(TAG, "could not persist trusted clients", e)
        }
    }

    // ---- shared helpers ---------------------------------------------------

    private fun modulusAndExponent(cert: X509Certificate): Pair<BigInteger, BigInteger> {
        val pub = cert.publicKey as java.security.interfaces.RSAPublicKey
        return Pair(pub.modulus, pub.publicExponent)
    }

    private fun hexToBytes(hex: String): ByteArray {
        val padded = if (hex.length % 2 == 0) hex else "0$hex"
        return ByteArray(padded.length / 2) { i -> padded.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
    }
}
