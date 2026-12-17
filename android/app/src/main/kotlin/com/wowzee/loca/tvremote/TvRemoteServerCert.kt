package com.wowzee.loca.tvremote

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder
import java.io.File
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Date
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * Server identity for [TvRemoteServerHost] (ports 6467/6466) -- the TV side
 * of the Android TV Remote protocol v2, as opposed to [TvRemoteCert], which is
 * the client identity used when this device pairs AGAINST a real TV.
 *
 * Kept as a separate keypair/file set (not a shared object) because the two
 * roles are logically distinct identities even when, as in our case, both can
 * run on the same physical device at different times. Mirrors
 * android_tv_cli/cli_tv_simulator.py's ensure_server_identity() and
 * TvRemoteCert's own at-rest wrapping scheme.
 */
object TvRemoteServerCert {
    private const val KEYSTORE = "AndroidKeyStore"
    private const val WRAP_ALIAS = "wowzee_tv_remote_server_wrap"
    private const val CERT_FILE = "tv_remote_server_cert.der"
    private const val KEY_FILE = "tv_remote_server_key.enc"
    private const val IV_FILE = "tv_remote_server_key.iv"

    private lateinit var appContext: Context
    private var cachedCert: X509Certificate? = null
    private var cachedKey: PrivateKey? = null

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    @Synchronized
    fun ensureKeyPair(): X509Certificate {
        cachedCert?.let { return it }

        val certFile = File(appContext.filesDir, CERT_FILE)
        val keyFile = File(appContext.filesDir, KEY_FILE)
        val ivFile = File(appContext.filesDir, IV_FILE)
        if (certFile.exists() && keyFile.exists() && ivFile.exists()) {
            try {
                val cert = CertificateFactory.getInstance("X.509")
                    .generateCertificate(certFile.inputStream()) as X509Certificate
                val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                    init(Cipher.DECRYPT_MODE, wrapKey(), GCMParameterSpec(128, ivFile.readBytes()))
                }
                val pkcs8 = cipher.doFinal(keyFile.readBytes())
                val priv = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(pkcs8))
                cachedCert = cert
                cachedKey = priv
                return cert
            } catch (_: Exception) {
                // Fall through and mint a fresh identity, same policy as
                // TvRemoteCert: any already-paired clients simply re-pair.
            }
        }
        return generateAndPersist(certFile, keyFile, ivFile)
    }

    private fun generateAndPersist(certFile: File, keyFile: File, ivFile: File): X509Certificate {
        val keyPair: KeyPair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()

        val notBefore = Date()
        val notAfter = Date(notBefore.time + 10L * 365 * 24 * 60 * 60 * 1000)
        val subject = X500Name("CN=atvremote/Wowzee TV Server")
        val certBuilder = JcaX509v3CertificateBuilder(
            subject,
            BigInteger.valueOf(System.currentTimeMillis()),
            notBefore,
            notAfter,
            subject,
            keyPair.public,
        )
        val signer = JcaContentSignerBuilder("SHA256WithRSA").build(keyPair.private)
        val cert = JcaX509CertificateConverter().getCertificate(certBuilder.build(signer))

        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, wrapKey())
        }
        val wrappedKey = cipher.doFinal(keyPair.private.encoded)
        val iv = cipher.iv

        certFile.writeBytes(cert.encoded)
        keyFile.writeBytes(wrappedKey)
        ivFile.writeBytes(iv)

        cachedCert = cert
        cachedKey = keyPair.private
        return cert
    }

    private fun wrapKey(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        if (!ks.containsAlias(WRAP_ALIAS)) {
            val spec = KeyGenParameterSpec.Builder(
                WRAP_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
            KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).apply {
                init(spec)
                generateKey()
            }
        }
        return ks.getKey(WRAP_ALIAS, null) as SecretKey
    }

    /**
     * Server-mode TLS context: presents our server cert, and -- critically --
     * must be used with [javax.net.ssl.SSLServerSocket.setNeedClientAuth] so
     * the peer's (client's) certificate is actually requested and available
     * to the pairing handshake's digest math.
     *
     * Trusts any client cert at the TLS layer, same rationale as
     * TvRemoteCert.sslContext(): authentication is the PIN/secret exchange,
     * not PKI.
     */
    fun sslContext(): SSLContext {
        val cert = ensureKeyPair()
        val key = cachedKey ?: error("TvRemoteServerCert: key not initialised after ensureKeyPair()")
        val ks = KeyStore.getInstance("PKCS12").apply { load(null, null) }
        ks.setKeyEntry("server", key, CharArray(0), arrayOf(cert))
        val kmf = KeyManagerFactory.getInstance("X509").apply { init(ks, CharArray(0)) }
        val trustAny = arrayOf<TrustManager>(object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        })
        return SSLContext.getInstance("TLS").apply {
            init(kmf.keyManagers, trustAny, SecureRandom())
        }
    }
}
