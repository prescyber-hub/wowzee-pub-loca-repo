package com.wowzee.loca.tvremote

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Bridges the Android TV Remote protocol v2 to Dart.
 *
 * Commands arrive on a MethodChannel; state flows back on an EventChannel, since
 * the TV pushes updates (foreground app, volume, power, disconnects) that no
 * single method return value could carry.
 *
 * Register in MainActivity: flutterEngine.plugins.add(TvRemotePlugin())
 */
class TvRemotePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val METHOD_CHANNEL = "com.loca_v6/tv_remote"
        private const val EVENT_CHANNEL = "com.loca_v6/tv_remote_events"
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var context: Context

    private var events: EventChannel.EventSink? = null
    private val main = Handler(Looper.getMainLooper())

    private var discovery: TvRemoteDiscovery? = null
    private var wowzeeDiscovery: TvRemoteDiscovery? = null
    private var advertiser: TvRemoteAdvertiser? = null
    private var pairing: TvRemotePairing? = null
    private var connection: TvRemoteConnection? = null
    private var serverHost: TvRemoteServerHost? = null

    // Whether one of our activities is resumed. Keys from a paired phone go to
    // Dart while the kiosk is in front (playback keys). When it isn't, system
    // navigation goes through the accessibility service (Home/Back/Recents) --
    // the old adbd fallback was removed (Play Protect flag, dead on this box).
    @Volatile private var appInFront = false
    private val lifecycle = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityResumed(a: Activity) { appInFront = true }
        override fun onActivityPaused(a: Activity) { appInFront = false }
        override fun onActivityCreated(a: Activity, b: Bundle?) {}
        override fun onActivityStarted(a: Activity) {}
        override fun onActivityStopped(a: Activity) {}
        override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
        override fun onActivityDestroyed(a: Activity) {}
    }

    /** Whether our accessibility service is enabled in system settings. */
    private fun _accessibilityEnabled(): Boolean {
        if (WowzeeAccessibilityService.instance != null) return true
        return try {
            val flat = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ) ?: return false
            val me = "${context.packageName}/${WowzeeAccessibilityService::class.java.name}"
            val splitter = TextUtils.SimpleStringSplitter(':')
            splitter.setString(flat)
            splitter.any { it.equals(me, ignoreCase = true) }
        } catch (e: Exception) {
            false
        }
    }

    /** Start a system Activity (settings) from the application context. */
    private fun startActivityExternally(intent: Intent) {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }

    /**
     * Open the screen where the Wowzee accessibility service is toggled.
     *
     * VITRON and other SMART_TV firmwares (e.g. build 20230719) do NOT resolve
     * ACTION_ACCESSIBILITY_SETTINGS, so the old single startActivity() threw
     * ActivityNotFoundException and the button did nothing. Walk a chain of
     * ever-more-generic targets and open the first the firmware actually
     * accepts — resolveActivity() is unreliable under Android 11+ package
     * visibility, so we attempt each startActivity and catch the miss.
     *
     * Returns a tag the Flutter/UI layer uses to decide what to show:
     *   "accessibility" — landed on the Accessibility list (ideal)
     *   "settings" / "settings_home" — landed on top-level Settings; the UI
     *       shows the manual path (Settings → Accessibility → Wowzee Remote)
     *   "none" — firmware resolved nothing; the UI shows the full manual path
     */
    private fun openAccessibilitySettingsChain(): String {
        val candidates = listOf(
            Settings.ACTION_ACCESSIBILITY_SETTINGS to "accessibility",
            Settings.ACTION_SETTINGS to "settings",
        )
        for ((action, tag) in candidates) {
            try {
                startActivityExternally(Intent(action))
                return tag
            } catch (e: Exception) {
                // Not resolvable on this firmware — try the next, more generic one.
            }
        }
        // Last resort: launch the Settings app by its package component directly.
        try {
            val pm = context.packageManager
            val launch = pm.getLaunchIntentForPackage("com.android.tv.settings")
                ?: pm.getLaunchIntentForPackage("com.android.settings")
            if (launch != null) {
                startActivityExternally(launch)
                return "settings_home"
            }
        } catch (e: Exception) {
            // fall through to "none"
        }
        return "none"
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        TvRemoteCert.init(context)
        (context as? Application)?.registerActivityLifecycleCallbacks(lifecycle)
        // The engine attaches from a resumed activity; start "in front".
        appInFront = true
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL).also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL).also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        discovery?.stop()
        wowzeeDiscovery?.stop()
        advertiser?.unregister()
        pairing?.close()
        connection?.close()
        serverHost?.stop()
        (context as? Application)?.unregisterActivityLifecycleCallbacks(lifecycle)
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
        events = sink
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    private fun emit(payload: Map<String, Any?>) {
        main.post { events?.success(payload) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startDiscovery" -> {
                // serviceType lets the phone browse for our own kiosks
                // (_wowzee._tcp.) as well as Android TV Remote endpoints.
                // _wowzee browsing runs on its own discovery instance: the
                // phone starts both browses at once (page3 kiosk + scan ATV),
                // and a single instance would cancel whichever started first.
                val serviceType = call.argument<String>("serviceType")
                    ?: TvRemoteDiscovery.SERVICE_TYPE
                if (serviceType == TvRemoteAdvertiser.SERVICE_TYPE) {
                    wowzeeDiscovery?.stop()
                    wowzeeDiscovery = TvRemoteDiscovery(context, serviceType).also { d ->
                        d.start(
                            onFound = { tv ->
                                // Same "discovered" event as the ATV browse, tagged
                                // with serviceType. Dart splits the two lists on that
                                // tag; a separate event name here is what silently
                                // dropped kiosk peers before.
                                emit(
                                    mapOf(
                                        "type" to "discovered",
                                        "name" to tv.name,
                                        "host" to tv.host,
                                        "port" to tv.port,
                                        "serviceType" to serviceType,
                                    )
                                )
                            },
                            onError = { msg ->
                                emit(mapOf("type" to "error", "message" to msg))
                            },
                        )
                    }
                    result.success(true)
                    return
                }
                discovery?.stop()
                discovery = TvRemoteDiscovery(context, serviceType).also { d ->
                    d.start(
                        onFound = { tv ->
                            emit(
                                mapOf(
                                    "type" to "discovered",
                                    "name" to tv.name,
                                    "host" to tv.host,
                                    "port" to tv.port,
                                    "serviceType" to serviceType,
                                )
                            )
                        },
                        onError = { msg ->
                            emit(mapOf("type" to "error", "message" to msg))
                        },
                    )
                }
                result.success(true)
            }

            "stopDiscovery" -> {
                // Only stops the ATV browse; the kiosk (_wowzee) browse is
                // owned by page3 and stops via stopWowzeeDiscovery.
                discovery?.stop()
                discovery = null
                result.success(true)
            }

            "stopWowzeeDiscovery" -> {
                wowzeeDiscovery?.stop()
                wowzeeDiscovery = null
                result.success(true)
            }

            "startPairing" -> {
                val host = call.argument<String>("host")
                if (host.isNullOrBlank()) {
                    result.error("ARG", "host is required", null)
                    return
                }
                pairing?.close()
                pairing = TvRemotePairing(host).also { p ->
                    p.start(
                        onCodeRequested = { emit(mapOf("type" to "pairing_code_required")) },
                        onStage = { stage -> emit(mapOf("type" to "pairing_stage", "stage" to stage, "host" to host)) },
                        onPaired = { emit(mapOf("type" to "paired", "host" to host)) },
                        onFailure = { msg ->
                            emit(mapOf("type" to "pairing_failed", "message" to msg))
                        },
                    )
                }
                result.success(true)
            }

            "submitPairingCode" -> {
                val code = call.argument<String>("code")
                if (code.isNullOrBlank()) {
                    result.error("ARG", "code is required", null)
                    return
                }
                val p = pairing
                if (p == null) {
                    result.error("STATE", "No pairing session in progress", null)
                    return
                }
                p.submitCode(code)
                result.success(true)
            }

            "stopPairing" -> {
                pairing?.close()
                pairing = null
                result.success(true)
            }

            "connect" -> {
                val host = call.argument<String>("host")
                if (host.isNullOrBlank()) {
                    result.error("ARG", "host is required", null)
                    return
                }
                connection?.close()
                connection = TvRemoteConnection(host).also { c ->
                    c.onConnected = { emit(mapOf("type" to "connected", "host" to host)) }
                    c.onDisconnected = { reason ->
                        emit(mapOf("type" to "disconnected", "reason" to reason))
                    }
                    c.onCurrentApp = { app ->
                        emit(mapOf("type" to "current_app", "app" to app))
                    }
                    c.onVolume = { level, max, muted ->
                        emit(
                            mapOf(
                                "type" to "volume",
                                "level" to level,
                                "max" to max,
                                "muted" to muted,
                            )
                        )
                    }
                    c.onPowerState = { on -> emit(mapOf("type" to "power", "on" to on)) }
                    c.onError = { msg -> emit(mapOf("type" to "error", "message" to msg)) }
                    c.connect()
                }
                result.success(true)
            }

            "disconnect" -> {
                connection?.close()
                connection = null
                result.success(true)
            }

            "isConnected" -> result.success(connection?.isConnected == true)

            "sendKey" -> {
                val keyCode = call.argument<Int>("keyCode")
                val longPress = call.argument<Boolean>("longPress") ?: false
                val c = connection
                if (keyCode == null) {
                    result.error("ARG", "keyCode is required", null)
                    return
                }
                if (c == null || !c.isConnected) {
                    result.error("STATE", "Not connected to a TV", null)
                    return
                }
                try {
                    c.sendKey(keyCode, longPress)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("SEND", e.message, null)
                }
            }

            "launchApp" -> {
                val link = call.argument<String>("appLink")
                val c = connection
                if (link.isNullOrBlank()) {
                    result.error("ARG", "appLink is required", null)
                    return
                }
                if (c == null || !c.isConnected) {
                    result.error("STATE", "Not connected to a TV", null)
                    return
                }
                try {
                    c.launchApp(link)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("SEND", e.message, null)
                }
            }

            "advertise" -> {
                val port = call.argument<Int>("port") ?: 8440
                val name = call.argument<String>("name") ?: "Wowzee Display"
                advertiser?.unregister()
                advertiser = TvRemoteAdvertiser(context).also { a ->
                    a.register(
                        port = port,
                        serviceName = name,
                        onRegistered = { actual ->
                            emit(mapOf("type" to "advertising", "name" to actual, "port" to port))
                        },
                        onError = { msg ->
                            emit(mapOf("type" to "error", "message" to msg))
                        },
                    )
                }
                result.success(true)
            }

            "stopAdvertising" -> {
                advertiser?.unregister()
                advertiser = null
                result.success(true)
            }

            "startServer" -> {
                // Hosts the TV side of the protocol (6467 pairing + 6466
                // remote) -- the planned/missing half documented in
                // mechanism_androidtvremote2_symmetric_20260914.md. Started
                // by the kiosk/display-mode device so a second loca_v6
                // instance (or any androidtvremote2 client) can pair against
                // it directly, instead of only against a real TV.
                if (serverHost?.isRunning == true) {
                    result.success(true)
                    return
                }
                serverHost = TvRemoteServerHost(context).also { h ->
                    h.onPinRequired = { pin -> emit(mapOf("type" to "server_pin_required", "pin" to pin)) }
                    h.onPaired = { fp -> emit(mapOf("type" to "server_paired", "clientFingerprint" to fp)) }
                    h.onPairingFailed = { msg -> emit(mapOf("type" to "server_pairing_failed", "message" to msg)) }
                    h.onClientConnected = { fp -> emit(mapOf("type" to "server_connected", "clientFingerprint" to fp)) }
                    h.onClientDisconnected = { reason ->
                        emit(mapOf("type" to "server_disconnected", "reason" to reason))
                    }
                    h.onKeyReceived = { key, direction ->
                        // Always hand keys to Dart. Our media_kit player runs
                        // under the foreground service, so transport (play /
                        // pause / seek of the title we're showing) works even
                        // when the kiosk UI is backgrounded -- that is in-process
                        // and needs no system rights. Dart decides: if a title
                        // is playing it acts on our own player; otherwise it
                        // asks for a system-nav key (accessibility, then ADB),
                        // which is the only part that needs elevated input.
                        emit(mapOf("type" to "server_key_received", "key" to key, "direction" to direction))
                    }
                    h.onAppLinkRequested = { link ->
                        emit(mapOf("type" to "server_app_link_requested", "appLink" to link))
                    }
                    h.onError = { msg -> emit(mapOf("type" to "server_error", "message" to msg)) }
                    h.start()
                }
                result.success(true)
            }

            "stopServer" -> {
                serverHost?.stop()
                serverHost = null
                result.success(true)
            }

            "isServerRunning" -> result.success(serverHost?.isRunning == true)

            // System navigation (kiosk backgrounded): accessibility service only.
            // The local-adbd injector was removed -- it's dead on this box (no
            // 5555) and the ADB client handshake is exactly the signature Play
            // Protect flags as a "remote access tool". Home/Back/Recents go
            // through the user-enabled accessibility service; anything it can't
            // do (raw D-pad) returns "no_a11y" so the caller can prompt to
            // enable it rather than silently trying a privileged path we don't
            // have.
            "systemKey" -> {
                val key = call.argument<String>("key") ?: ""
                val global = when (key) {
                    "KEYCODE_HOME" -> "HOME"
                    "KEYCODE_BACK" -> "BACK"
                    "KEYCODE_APP_SWITCH", "KEYCODE_MENU" -> "RECENTS"
                    else -> null
                }
                val a11y = WowzeeAccessibilityService.instance
                if (global != null && a11y != null && a11y.doGlobal(global)) {
                    result.success("accessibility")
                } else {
                    result.success(if (a11y == null) "no_a11y" else "unsupported")
                }
            }

            "accessibilityEnabled" -> result.success(_accessibilityEnabled())

            "openAccessibilitySettings" -> {
                result.success(openAccessibilitySettingsChain())
            }

            else -> result.notImplemented()
        }
    }
}
