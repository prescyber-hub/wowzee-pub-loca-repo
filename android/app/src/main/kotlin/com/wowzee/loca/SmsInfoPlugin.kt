package com.wowzee.loca

import android.Manifest
import android.content.BroadcastReceiver
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class SmsInfoPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var context: Context
    private var incomingSink: EventChannel.EventSink? = null
    private var smsReceiver: BroadcastReceiver? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        context = flutterPluginBinding.applicationContext
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "com.loca_v6/sms_info")
        channel.setMethodCallHandler(this)

        // EventChannel streams incoming SMS bodies (from the MPESA sender only)
        // to Dart in real time. Used by the elected admin to auto-upload every
        // received M-Pesa message the moment it arrives, for auto-reconcile.
        eventChannel = EventChannel(flutterPluginBinding.binaryMessenger, "com.loca_v6/sms_incoming")
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                incomingSink = events
                registerSmsReceiver()
            }
            override fun onCancel(arguments: Any?) {
                unregisterSmsReceiver()
                incomingSink = null
            }
        })
    }

    private fun registerSmsReceiver() {
        if (smsReceiver != null) return
        smsReceiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (intent?.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
                try {
                    val msgs = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
                    // Group multipart bodies by sender.
                    val bySender = HashMap<String, StringBuilder>()
                    for (m in msgs) {
                        val from = m.originatingAddress ?: continue
                        bySender.getOrPut(from) { StringBuilder() }.append(m.messageBody ?: "")
                    }
                    for ((from, bodyBuilder) in bySender) {
                        // Only forward M-Pesa messages (sender contains MPESA).
                        if (!from.uppercase().contains("MPESA") &&
                            !from.uppercase().contains("SAFARICOM")) continue
                        val body = bodyBuilder.toString()
                        mainHandler.post {
                            incomingSink?.success(mapOf(
                                "sender" to from,
                                "body" to body,
                                "timestamp" to System.currentTimeMillis()
                            ))
                        }
                    }
                } catch (e: Exception) {
                    // swallow — a bad SMS must never crash the receiver
                }
            }
        }
        val filter = IntentFilter(Telephony.Sms.Intents.SMS_RECEIVED_ACTION)
        // Higher priority so we see the message promptly.
        filter.priority = 999
        context.registerReceiver(smsReceiver, filter)
    }

    private fun unregisterSmsReceiver() {
        smsReceiver?.let {
            try { context.unregisterReceiver(it) } catch (_: Exception) {}
        }
        smsReceiver = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        unregisterSmsReceiver()
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getSmsInfo" -> {
                try {
                    val smsInfo = getSmsInformation()
                    result.success(smsInfo)
                } catch (e: Exception) {
                    result.error("SMS_ERROR", e.message, null)
                }
            }
            "checkSmsPermission" -> {
                val hasPermission = checkSmsPermission()
                result.success(hasPermission)
            }
            "requestSmsPermission" -> {
                // Note: Actual permission request should be handled in Flutter
                // This just checks current status
                val hasPermission = checkSmsPermission()
                result.success(hasPermission)
            }
            // Query inbox for MPESA SMS after a given timestamp.
            // Returns the most recent matching message body, sender, and date.
            // Used by the reload request flow to auto-parse the user's sent confirmation.
            "querySmsAfter" -> {
                val timestampMs = call.argument<Long>("timestampMs") ?: 0L
                val sender = call.argument<String>("sender") ?: "MPESA"
                try {
                    val sms = querySmsAfter(timestampMs, sender)
                    result.success(sms)
                } catch (e: Exception) {
                    result.error("SMS_QUERY_ERROR", e.message, null)
                }
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    private fun querySmsAfter(timestampMs: Long, sender: String): Map<String, Any>? {
        if (!checkSmsPermission()) return null
        val contentResolver = context.contentResolver
        val smsUri = Uri.parse("content://sms/inbox")
        val projection = arrayOf(
            Telephony.Sms._ID,
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE
        )
        // Filter: sender matches + date >= requestTimestamp
        val selection = "${Telephony.Sms.ADDRESS} LIKE ? AND ${Telephony.Sms.DATE} >= ?"
        val selectionArgs = arrayOf("%$sender%", timestampMs.toString())
        val cursor: Cursor? = contentResolver.query(
            smsUri,
            projection,
            selection,
            selectionArgs,
            "${Telephony.Sms.DATE} DESC" // most recent first
        )
        cursor?.use {
            if (it.moveToFirst()) {
                val address = it.getString(it.getColumnIndexOrThrow(Telephony.Sms.ADDRESS))
                val body    = it.getString(it.getColumnIndexOrThrow(Telephony.Sms.BODY))
                val date    = it.getLong(it.getColumnIndexOrThrow(Telephony.Sms.DATE))
                return mapOf(
                    "address" to (address ?: ""),
                    "body"    to (body ?: ""),
                    "date"    to date
                )
            }
        }
        return null
    }

    private fun checkSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.READ_SMS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun getSmsInformation(): Map<String, Any> {
        val info = mutableMapOf<String, Any>()

        try {
            // Check permissions first
            val hasSmsPermission = checkSmsPermission()
            info["smsEnabled"] = hasSmsPermission

            if (!hasSmsPermission) {
                info["totalMessages"] = 0
                info["unreadMessages"] = 0
                info["lastSmsTime"] = ""
                info["error"] = "READ_SMS permission not granted"
                return info
            }

            val contentResolver = context.contentResolver
            var totalMessages = 0
            var unreadMessages = 0
            var lastSmsTime = ""

            // Query SMS inbox for basic statistics
            // Note: We only get counts and last message time for privacy
            try {
                val smsUri = Uri.parse("content://sms/inbox")
                val projection = arrayOf(
                    Telephony.Sms._ID,
                    Telephony.Sms.READ,
                    Telephony.Sms.DATE
                )

                val cursor = contentResolver.query(
                    smsUri,
                    projection,
                    null,
                    null,
                    "${Telephony.Sms.DATE} DESC"
                )

                cursor?.use {
                    totalMessages = it.count

                    // Count unread messages
                    it.moveToFirst()
                    while (!it.isAfterLast) {
                        val readStatus = it.getInt(it.getColumnIndexOrThrow(Telephony.Sms.READ))
                        if (readStatus == 0) { // 0 = unread
                            unreadMessages++
                        }

                        // Get the most recent message timestamp
                        if (lastSmsTime.isEmpty()) {
                            val timestamp = it.getLong(it.getColumnIndexOrThrow(Telephony.Sms.DATE))
                            lastSmsTime = timestamp.toString()
                        }

                        it.moveToNext()
                    }
                }

            } catch (e: Exception) {
                // SMS content provider access failed
                info["contentProviderError"] = e.message ?: "SMS content provider unavailable"
                totalMessages = 0
                unreadMessages = 0
                lastSmsTime = ""
            }

            // Set SMS information
            info["totalMessages"] = totalMessages
            info["unreadMessages"] = unreadMessages
            info["lastSmsTime"] = lastSmsTime

            // Additional SMS capability checks
            try {
                // Check if device can send SMS
                val packageManager = context.packageManager
                val canSendSms = packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)
                info["canSendSms"] = canSendSms

                // Check if device supports SMS
                val supportsSms = packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY) ||
                                 packageManager.hasSystemFeature(PackageManager.FEATURE_TELEPHONY_CDMA)
                info["supportsSms"] = supportsSms

            } catch (e: Exception) {
                info["capabilityError"] = e.message ?: "Capability check failed"
                info["canSendSms"] = false
                info["supportsSms"] = false
            }

        } catch (e: Exception) {
            info["error"] = "Failed to get SMS info: ${e.message}"
            info["totalMessages"] = 0
            info["unreadMessages"] = 0
            info["lastSmsTime"] = ""
            info["smsEnabled"] = false
        }

        return info
    }
}
