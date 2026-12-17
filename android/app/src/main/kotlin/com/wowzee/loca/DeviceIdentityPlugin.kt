package com.wowzee.loca

import android.content.Context
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.Signature

class DeviceIdentityPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private val KEY_ALIAS = "wowza_admin_key"
    private val KEYSTORE = "AndroidKeyStore"

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.loca_v6/device_identity")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getHardwareId"    -> result.success(getHardwareId())
            "getPublicKeyPem"  -> result.success(getOrCreatePublicKeyPem())
            "signChallenge"    -> {
                val nonce = call.argument<String>("nonce") ?: ""
                result.success(signChallenge(nonce))
            }
            else -> result.notImplemented()
        }
    }

    /** SHA-256 of ANDROID_ID → stable 64-char hex, unique per device+signing-key */
    private fun getHardwareId(): String {
        val androidId = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID) ?: "unknown"
        val digest = MessageDigest.getInstance("SHA-256")
        val hash = digest.digest(androidId.toByteArray(Charsets.UTF_8))
        return hash.joinToString("") { "%02x".format(it) }
    }

    /** Returns the PEM public key, generating a keypair first if none exists. */
    private fun getOrCreatePublicKeyPem(): String {
        val ks = KeyStore.getInstance(KEYSTORE).also { it.load(null) }
        if (!ks.containsAlias(KEY_ALIAS)) {
            val spec = KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY
            )
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
                .setKeySize(2048)
                .build()
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, KEYSTORE)
                .also { it.initialize(spec) }
                .generateKeyPair()
        }
        val pub = ks.getCertificate(KEY_ALIAS).publicKey
        val b64 = Base64.encodeToString(pub.encoded, Base64.DEFAULT)
        return "-----BEGIN PUBLIC KEY-----\n$b64-----END PUBLIC KEY-----\n"
    }

    /** Signs the nonce string with the Keystore private key. Returns Base64 signature. */
    private fun signChallenge(nonce: String): String {
        val ks = KeyStore.getInstance(KEYSTORE).also { it.load(null) }
        val privateKey = ks.getKey(KEY_ALIAS, null) ?: error("No key in Keystore")
        val sig = Signature.getInstance("SHA256withRSA")
        sig.initSign(privateKey as java.security.PrivateKey)
        sig.update(nonce.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(sig.sign(), Base64.DEFAULT)
    }
}
