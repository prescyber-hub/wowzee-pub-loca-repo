package com.wowzee.loca

import android.Manifest
import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

class SimInfoPlugin : FlutterPlugin, MethodChannel.MethodCallHandler,
    ActivityAware, PluginRegistry.RequestPermissionsResultListener {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private val PHONE_PERMISSION_REQUEST = 0xF10A  // arbitrary, unique to this plugin

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "com.loca_v6/sim_info")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getSimInfo" -> {
                try {
                    val simInfo = getSimInformation()
                    result.success(simInfo)
                } catch (e: Exception) {
                    result.error("SIM_ERROR", e.message, null)
                }
            }
            "requestPhonePermissions" -> {
                // Requests READ_PHONE_STATE + READ_PHONE_NUMBERS natively.
                // permission_handler cannot request READ_PHONE_NUMBERS (it maps
                // Permission.phone to READ_PHONE_STATE only), so the plugin owns
                // this. Returns a map of {permission: granted-bool} once the
                // system dialog resolves.
                requestPhonePermissions(result)
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    private val phonePermissions = arrayOf(
        Manifest.permission.READ_PHONE_STATE,
        Manifest.permission.READ_PHONE_NUMBERS
    )

    private fun requestPhonePermissions(result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            result.error("NO_ACTIVITY", "Plugin not attached to an Activity", null)
            return
        }
        // Already granted? Return immediately without a dialog.
        val allGranted = phonePermissions.all {
            ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
        }
        if (allGranted) {
            result.success(phonePermissions.associateWith { true })
            return
        }
        if (pendingPermissionResult != null) {
            result.error("ALREADY_PENDING", "A phone-permission request is already in progress", null)
            return
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(act, phonePermissions, PHONE_PERMISSION_REQUEST)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != PHONE_PERMISSION_REQUEST) return false
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        if (pending != null) {
            val map = HashMap<String, Boolean>()
            for (i in permissions.indices) {
                map[permissions[i]] =
                    (i < grantResults.size && grantResults[i] == PackageManager.PERMISSION_GRANTED)
            }
            pending.success(map)
        }
        return true  // handled
    }

    // ── ActivityAware ────────────────────────────────────────────────────────
    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    private fun getSimInformation(): Map<String, Any> {
        val info = mutableMapOf<String, Any>()

        try {
            val telephonyManager = context.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager

            // Check permissions
            val hasPhoneStatePermission = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.READ_PHONE_STATE
            ) == PackageManager.PERMISSION_GRANTED

            if (!hasPhoneStatePermission) {
                info["error"] = "READ_PHONE_STATE permission not granted"
                info["carrierName"] = "Permission Required"
                info["simState"] = "PERMISSION_DENIED"
                return info
            }

            // Get carrier information
            val carrierName = telephonyManager.networkOperatorName ?: "Unknown"
            val networkOperator = telephonyManager.networkOperator
            val isNetworkRoaming = telephonyManager.isNetworkRoaming

            info["carrierName"] = carrierName
            info["isNetworkRoaming"] = isNetworkRoaming

            // Parse network operator for MCC/MNC
            if (networkOperator != null && networkOperator.length >= 5) {
                info["mobileCountryCode"] = networkOperator.substring(0, 3)
                info["mobileNetworkCode"] = networkOperator.substring(3)
            } else {
                info["mobileCountryCode"] = ""
                info["mobileNetworkCode"] = ""
            }

            // Get SIM state
            val simState = when (telephonyManager.simState) {
                TelephonyManager.SIM_STATE_ABSENT -> "ABSENT"
                TelephonyManager.SIM_STATE_NETWORK_LOCKED -> "NETWORK_LOCKED"
                TelephonyManager.SIM_STATE_PIN_REQUIRED -> "PIN_REQUIRED"
                TelephonyManager.SIM_STATE_PUK_REQUIRED -> "PUK_REQUIRED"
                TelephonyManager.SIM_STATE_READY -> "READY"
                TelephonyManager.SIM_STATE_NOT_READY -> "NOT_READY"
                TelephonyManager.SIM_STATE_PERM_DISABLED -> "PERM_DISABLED"
                TelephonyManager.SIM_STATE_CARD_IO_ERROR -> "CARD_IO_ERROR"
                TelephonyManager.SIM_STATE_CARD_RESTRICTED -> "CARD_RESTRICTED"
                else -> "UNKNOWN"
            }
            info["simState"] = simState

            // Get country ISO
            val countryIso = telephonyManager.networkCountryIso ?: ""
            info["countryIso"] = countryIso

            // SIM phone number (MSISDN) — brute-forced across every available
            // source, since no single API is reliable. Many SIMs (esp. Kenyan
            // prepaid) never store the MSISDN at all, in which case ALL paths
            // return empty and the app falls back to the stable device id.
            // Order: (1) TelephonyManager.line1Number, (2) SubscriptionInfo
            // .number per active sub, (3) per-subscription TelephonyManager
            // .line1Number. First non-empty wins.
            info["line1Number"] = bruteForceSimNumber(telephonyManager)

            // Try to get more detailed SIM info using SubscriptionManager (API 22+)
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.LOLLIPOP_MR1) {
                try {
                    val subscriptionManager = context.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as SubscriptionManager
                    if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
                        val subscriptionInfo = subscriptionManager.activeSubscriptionInfoList
                        if (subscriptionInfo != null && subscriptionInfo.isNotEmpty()) {
                            val simInfo = subscriptionInfo[0]
                            info["detailedCarrierName"] = simInfo.carrierName ?: carrierName
                            info["simSlotIndex"] = simInfo.simSlotIndex
                            info["subscriptionId"] = simInfo.subscriptionId
                        }
                    }
                } catch (e: Exception) {
                    // SubscriptionManager not available or permission denied
                    info["subscriptionError"] = e.message ?: "SubscriptionManager unavailable"
                }
            }

        } catch (e: Exception) {
            info["error"] = "Failed to get SIM info: ${e.message}"
            info["carrierName"] = "Error"
            info["simState"] = "ERROR"
        }

        return info
    }

    /**
     * Brute-force the SIM phone number (MSISDN) across every available source.
     * No single API is reliable on modern Android, so we try in order and take
     * the first non-empty result. Returns "" if none yield a number (common:
     * many prepaid SIMs never store the MSISDN, so there is simply nothing to
     * read and the app falls back to the stable device id).
     */
    private fun bruteForceSimNumber(tm: TelephonyManager): String {
        // Permission gate: line1Number needs READ_PHONE_NUMBERS on API 30+.
        val hasPhoneState = ContextCompat.checkSelfPermission(
            context, Manifest.permission.READ_PHONE_STATE
        ) == PackageManager.PERMISSION_GRANTED
        val hasPhoneNumbers = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
            ContextCompat.checkSelfPermission(
                context, Manifest.permission.READ_PHONE_NUMBERS
            ) == PackageManager.PERMISSION_GRANTED
        } else true
        if (!hasPhoneState) return ""

        fun clean(s: String?): String = s?.trim().orEmpty()

        // Path 1: TelephonyManager.line1Number (the classic call).
        if (hasPhoneNumbers) {
            try {
                @Suppress("DEPRECATION")
                val n = clean(tm.line1Number)
                if (n.isNotEmpty()) return n
            } catch (_: Exception) {}
        }

        // Paths 2 & 3 use SubscriptionManager (API 22+).
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.LOLLIPOP_MR1) {
            try {
                val sm = context.getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as SubscriptionManager
                val subs = sm.activeSubscriptionInfoList ?: emptyList()
                for (sub in subs) {
                    // Path 2: SubscriptionInfo.number — a DIFFERENT source than
                    // line1Number; sometimes populated when line1Number isn't.
                    try {
                        @Suppress("DEPRECATION")
                        val n = clean(sub.number)
                        if (n.isNotEmpty()) return n
                    } catch (_: Exception) {}

                    // Path 3: per-subscription TelephonyManager.line1Number,
                    // which checks each SIM slot individually (dual-SIM cases).
                    if (hasPhoneNumbers && android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.N) {
                        try {
                            @Suppress("DEPRECATION")
                            val n = clean(tm.createForSubscriptionId(sub.subscriptionId).line1Number)
                            if (n.isNotEmpty()) return n
                        } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {}
        }

        return ""  // nothing stored on this device -> caller falls back to device id
    }
}
