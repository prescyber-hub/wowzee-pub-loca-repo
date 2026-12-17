package com.wowzee.loca.tvremote

import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.polo.wire.protobuf.PoloProto
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.security.cert.X509Certificate
import javax.net.ssl.SSLSocket

/**
 * Pairing half of the Android TV Remote protocol v2 (port 6467).
 *
 * Ported from tronikos/androidtvremote2 (Apache-2.0), pairing.py.
 *
 * Sequence: pairing_request -> ack -> options -> configuration -> ack, at which
 * point the TV puts a 6-character hex code on screen. The caller collects that
 * code from the user and calls [submitCode], which derives the shared secret and
 * completes the exchange. A successful secret_ack means the TV has stored our
 * client certificate and will accept us on port 6466 from now on.
 */
class TvRemotePairing(
    private val host: String,
    private val port: Int = 6467,
    private val clientName: String = "Wowzee",
    private val serviceName: String = "atvremote",
) {
    companion object {
        private const val TAG = "TvRemotePairing"
    }

    private val main = Handler(Looper.getMainLooper())

    private var socket: SSLSocket? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private var serverCert: X509Certificate? = null
    private var worker: Thread? = null

    @Volatile private var awaitingCode = false

    private var onCodeRequested: (() -> Unit)? = null
    private var onStage: ((String) -> Unit)? = null
    private var onPaired: (() -> Unit)? = null
    private var onFailure: ((String) -> Unit)? = null

    fun start(
        onCodeRequested: () -> Unit,
        onStage: (String) -> Unit,
        onPaired: () -> Unit,
        onFailure: (String) -> Unit,
    ) {
        this.onCodeRequested = onCodeRequested
        this.onStage = onStage
        this.onPaired = onPaired
        this.onFailure = onFailure

        worker = Thread {
            try {
                stage("tls_connecting")
                val factory = TvRemoteCert.sslContext().socketFactory
                var handshakeError: Exception? = null
                // Conscrypt + a hardware AndroidKeyStore key can still produce
                // error:04000044 on TLS 1.3 client-auth with some TV firmware
                // (kirkwood/Google TV Streamer). The identity and PIN handshake
                // are protocol-agnostic, so retry the same session on plain
                // TLS 1.2 before giving up.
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
                val proto = try { s.session.protocol } catch (_: Exception) { "?" }
                val cipher = try { s.session.cipherSuite } catch (_: Exception) { "?" }
                Log.d(TAG, "tls negotiated proto=$proto cipher=$cipher host=$host")
                stage("tls_connected")
                socket = s
                input = s.inputStream
                output = s.outputStream
                serverCert = s.session.peerCertificates.firstOrNull() as? X509Certificate
                    ?: throw IllegalStateException("TV presented no certificate")

                sendPairingRequest()
                stage("pairing_request_sent")
                readLoop()
            } catch (e: Exception) {
                Log.e(TAG, "pairing failed", e)
                fail("Pairing failed: ${e.message}")
            }
        }.also { it.isDaemon = true; it.start() }
    }

    private fun message(): PoloProto.OuterMessage.Builder =
        PoloProto.OuterMessage.newBuilder()
            .setProtocolVersion(2)
            .setStatus(PoloProto.OuterMessage.Status.STATUS_OK)

    private fun send(msg: PoloProto.OuterMessage) {
        val out = output ?: throw IllegalStateException("Not connected")
        synchronized(out) {
            msg.writeDelimitedTo(out)
            out.flush()
        }
    }

    private fun sendPairingRequest() {
        send(
            message().setPairingRequest(
                PoloProto.PairingRequest.newBuilder()
                    .setServiceName(serviceName)
                    .setClientName(clientName)
            ).build()
        )
    }

    private fun sendOptions() {
        val hex = PoloProto.Options.Encoding.newBuilder()
            .setType(PoloProto.Options.Encoding.EncodingType.ENCODING_TYPE_HEXADECIMAL)
            .setSymbolLength(6)
        send(
            message().setOptions(
                PoloProto.Options.newBuilder()
                    .addInputEncodings(hex)
                    .addOutputEncodings(hex)
                    .setPreferredRole(PoloProto.Options.RoleType.ROLE_TYPE_INPUT)
            ).build()
        )
    }

    private fun sendConfiguration() {
        send(
            message().setConfiguration(
                PoloProto.Configuration.newBuilder()
                    .setEncoding(
                        PoloProto.Options.Encoding.newBuilder()
                            .setType(PoloProto.Options.Encoding.EncodingType.ENCODING_TYPE_HEXADECIMAL)
                            .setSymbolLength(6)
                    )
                    .setClientRole(PoloProto.Options.RoleType.ROLE_TYPE_INPUT)
            ).build()
        )
    }

    /**
     * Completes pairing with the code shown on the TV.
     *
     * The secret is SHA-256 over client modulus/exponent, server
     * modulus/exponent, and the last four hex characters of the code. The first
     * two characters are a checksum over that digest -- if they disagree the
     * user mistyped, and we say so rather than sending a doomed secret.
     */
    fun submitCode(code: String) {
        val trimmed = code.trim()
        if (!awaitingCode) {
            fail("Not waiting for a pairing code")
            return
        }
        if (trimmed.length < 4 || !trimmed.matches(Regex("[0-9a-fA-F]+"))) {
            fail("Pairing code must be hexadecimal")
            return
        }
        Thread {
            try {
                val client = TvRemoteCert.clientCertificate()
                val server = serverCert ?: throw IllegalStateException("No TV certificate")
                val (cMod, cExp) = TvRemoteCert.modulusAndExponent(client)
                val (sMod, sExp) = TvRemoteCert.modulusAndExponent(server)

                val digest = MessageDigest.getInstance("SHA-256").apply {
                    update(hexToBytes(cMod.toString(16).uppercase()))
                    update(hexToBytes("0" + cExp.toString(16).uppercase()))
                    update(hexToBytes(sMod.toString(16).uppercase()))
                    update(hexToBytes("0" + sExp.toString(16).uppercase()))
                    update(hexToBytes(trimmed.substring(2)))
                }.digest()

                val checksum = trimmed.substring(0, 2).toInt(16)
                if ((digest[0].toInt() and 0xFF) != checksum) {
                    stage("pin_rejected")
                    fail("Pairing code did not match — check the code on the TV")
                    return@Thread
                }

                stage("pin_accepted")
                send(
                    message().setSecret(
                        PoloProto.Secret.newBuilder()
                            .setSecret(com.google.protobuf.ByteString.copyFrom(digest))
                    ).build()
                )
                stage("secret_sent")
                awaitingCode = false
            } catch (e: Exception) {
                Log.e(TAG, "submitCode failed", e)
                fail("Could not complete pairing: ${e.message}")
            }
        }.also { it.isDaemon = true }.start()
    }

    private fun readLoop() {
        val stream = input ?: return
        while (true) {
            val msg = PoloProto.OuterMessage.parseDelimitedFrom(stream) ?: break

            if (msg.status != PoloProto.OuterMessage.Status.STATUS_OK) {
                fail("TV rejected pairing (${msg.status})")
                return
            }

            when {
                msg.hasPairingRequestAck() -> {
                    stage("pairing_request_ack")
                    sendOptions()
                    stage("options_sent")
                }
                msg.hasOptions() -> {
                    stage("options_received")
                    sendConfiguration()
                    stage("configuration_sent")
                }
                msg.hasConfigurationAck() -> {
                    awaitingCode = true
                    stage("pin_required")
                    main.post { onCodeRequested?.invoke() }
                }
                msg.hasSecretAck() -> {
                    stage("secret_ack")
                    main.post { onPaired?.invoke() }
                    close()
                    return
                }
            }
        }
    }

    private fun hexToBytes(hex: String): ByteArray {
        // Python's bytes.fromhex requires even length; BigInteger can produce an
        // odd-length string for values whose top nibble is zero, so pad first.
        val padded = if (hex.length % 2 == 0) hex else "0$hex"
        return ByteArray(padded.length / 2) { i ->
            padded.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }

    private fun fail(reason: String) {
        main.post { onFailure?.invoke(reason) }
        close()
    }

    fun close() {
        try { socket?.close() } catch (_: Exception) {}
        socket = null
        input = null
        output = null
        awaitingCode = false
    }

    private fun stage(value: String) {
        Log.d(TAG, "pairing stage=$value host=$host")
        main.post { onStage?.invoke(value) }
    }
}
