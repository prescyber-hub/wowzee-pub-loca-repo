package com.wowzee.loca.tvremote

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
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
import java.security.interfaces.RSAPublicKey
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Date
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * Client identity for the Android TV Remote protocol v2.
 *
 * Ported from tronikos/androidtvremote2 (Apache-2.0), certificate_generator.py.
 *
 * v1/v2/v3 history (all AndroidKeyStore-backed, hardware/TEE keys):
 *  - v1: PKCS1-only padding -> TLS 1.3 CertificateVerify fails, Conscrypt
 *    error:04000044 ("internal error") against kirkwood/Google TV Streamer.
 *  - v2: added RSA-PSS padding -> still 04000044 for devices that had already
 *    minted the v2 key before SHA-384/512 digests were added to the spec.
 *  - v3: added SHA-384/512 digests to the KeyGenParameterSpec, alias bumped so
 *    stale v2 keys are discarded -> STILL 04000044 on retest.
 *
 * Root cause of the v3 failure: KeyGenParameterSpec.Builder happily *accepts*
 * PSS + SHA-384/512 at generation time -- that validation is done in software
 * by the AndroidKeyStore provider, not by the underlying hardware keymaster.
 * Whether the TEE can actually *produce* an RSA-PSS signature over a
 * SHA-384/512 digest is a hardware/keymaster-implementation detail, and on
 * this phone generation it can't: the sign operation inside the TEE fails,
 * and Conscrypt reports that as the same generic OPENSSL_internal error at
 * TLS handshake time, indistinguishable from the padding-mismatch failure
 * that started this. No KeyGenParameterSpec change can fix a hardware
 * limitation.
 *
 * Fix: stop asking the TEE to do RSA-PSS/SHA-384/512 signing at all. Generate
 * a plain software RSA keypair (java.security, not "AndroidKeyStore") --
 * Conscrypt's software signature path supports every PSS/digest combination
 * TLS 1.2/1.3 can negotiate, matching the upstream Python original (which
 * also uses an exportable software key; see class doc history above). The
 * private key is still not stored in the clear: it's persisted wrapped with
 * an AES-GCM key that *is* AndroidKeyStore-backed, since AES-GCM wrap/unwrap
 * has none of RSA-PSS's hardware coverage gaps. This keeps most of the
 * at-rest protection the TEE was originally used for, without depending on
 * it for the operation that was actually failing.
 */
object TvRemoteCert {
    private const val TAG = "TvRemoteCert"
    private const val KEYSTORE = "AndroidKeyStore"
    private const val WRAP_ALIAS = "wowzee_tv_remote_wrap"
    private const val CERT_FILE = "tv_remote_cert.der"
    private const val KEY_FILE = "tv_remote_key.enc"
    private const val IV_FILE = "tv_remote_key.iv"

    // Prior hardware-backed aliases (v1/v2/v3), all superseded by the
    // software key above. Cleared on first run under this scheme so no dead
    // TEE-backed key lingers in the keystore.
    private val LEGACY_KEYSTORE_ALIASES = listOf(
        "wowzee_tv_remote",
        "wowzee_tv_remote_v2",
        "wowzee_tv_remote_v3",
    )

    private lateinit var appContext: Context
    private var cachedCert: X509Certificate? = null
    private var cachedKey: PrivateKey? = null

    /** Must be called once (e.g. FlutterPlugin#onAttachedToEngine) before any
     *  other method -- persistence needs an application Context. Safe to call
     *  more than once; only the application context is retained. */
    fun init(context: Context) {
        appContext = context.applicationContext
    }

    /** Generates the keypair + self-signed cert on first use; persisted and
     *  reused afterwards so the TV doesn't need re-pairing on every app
     *  restart. */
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
            } catch (e: Exception) {
                // Wrap key was cleared (app data wipe touched AndroidKeyStore
                // but not filesDir, factory reset escrow, etc.) or the stored
                // files are otherwise unreadable. Fall through and mint a
                // fresh identity -- TV will need re-pair, same as any other
                // identity-loss case below.
                Log.w(TAG, "stored TV remote identity unreadable, regenerating", e)
            }
        }

        dropLegacyHardwareKeys()
        return generateAndPersist(certFile, keyFile, ivFile)
    }

    private fun dropLegacyHardwareKeys() {
        try {
            val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
            for (old in LEGACY_KEYSTORE_ALIASES) {
                try {
                    if (ks.containsAlias(old)) ks.deleteEntry(old)
                } catch (_: Exception) {}
            }
        } catch (_: Exception) {}
    }

    private fun generateAndPersist(certFile: File, keyFile: File, ivFile: File): X509Certificate {
        val keyPair: KeyPair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()

        val notBefore = Date()
        val notAfter = Date(notBefore.time + 10L * 365 * 24 * 60 * 60 * 1000)
        val subject = X500Name("CN=atvremote")
        val certBuilder = JcaX509v3CertificateBuilder(
            subject,
            BigInteger.valueOf(System.currentTimeMillis()),
            notBefore,
            notAfter,
            subject,
            keyPair.public,
        )
        // Signature algorithm on the self-signed cert itself is unrelated to
        // what gets negotiated for TLS's CertificateVerify later -- SHA256 is
        // universally supported and keeps this step simple.
        val signer = JcaContentSignerBuilder("SHA256WithRSA").build(keyPair.private)
        val cert = JcaX509CertificateConverter().getCertificate(certBuilder.build(signer))

        // AndroidKeyStore AES/GCM keys default to randomized encryption
        // required, which *forbids* a caller-provided IV on ENCRYPT_MODE
        // ("Caller-provided IV not permitted"). Let the provider generate the
        // IV, then persist the one it actually used so DECRYPT_MODE can supply
        // it back (decrypt still requires the caller to pass the IV).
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

    /** AES-GCM key used only to wrap/unwrap the software RSA private key at
     *  rest. Unlike RSA-PSS signing, AES-GCM encrypt/decrypt has no known
     *  hardware-coverage gaps, so it's safe to keep this part TEE-backed. */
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

    fun clientCertificate(): X509Certificate = ensureKeyPair()

    /**
     * TLS context presenting our client cert.
     *
     * The trust manager accepts any server cert: Android TVs present a
     * self-signed certificate no CA will ever vouch for, so chain validation is
     * not available to us. Authentication of the TV comes from the pairing
     * handshake -- the PIN proves the human can see that specific screen -- not
     * from PKI. Scope is a single LAN socket to a user-selected device; do not
     * reuse this context for anything internet-facing.
     */
    fun sslContext(): SSLContext {
        val cert = ensureKeyPair()
        val key = cachedKey ?: error("TvRemoteCert: key not initialised after ensureKeyPair()")
        val ks = KeyStore.getInstance("PKCS12").apply { load(null, null) }
        ks.setKeyEntry("client", key, CharArray(0), arrayOf(cert))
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

    /** Configures a freshly-created TV socket: explicit protocol floor/ceiling
     *  so kirkwood boxes negotiate TLS 1.2 or 1.3 deterministically, plus
     *  handshake timeout so failures surface as stage errors, not hangs.
     *  [protocols] is usually left at the default full set — the pairing and
     *  connection callers retry with TLSv1.2-only on a 04000044 failure. */
    fun configureSocket(
        s: SSLSocket,
        protocols: Array<String> = arrayOf("TLSv1.2", "TLSv1.3"),
        handshakeTimeoutMs: Int = 10_000,
    ) {
        try { s.enabledProtocols = protocols } catch (_: Exception) {}
        try { s.soTimeout = handshakeTimeoutMs } catch (_: Exception) {}
    }

    /** Modulus/exponent pair feeding the pairing secret hash. */
    fun modulusAndExponent(cert: X509Certificate): Pair<BigInteger, BigInteger> {
        val pub = cert.publicKey as RSAPublicKey
        return Pair(pub.modulus, pub.publicExponent)
    }
}
