package com.wowzee.loca

import android.app.PictureInPictureParams
import android.content.res.Configuration
import android.app.PendingIntent
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.provider.Settings
import java.io.File
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import com.wowzee.loca.SimInfoPlugin
import com.wowzee.loca.SmsInfoPlugin
import com.wowzee.loca.DeviceIdentityPlugin
import com.wowzee.loca.tvremote.TvRemotePlugin

/**
 * PiP is a product feature: when local phone playback is active and the user
 * leaves the app (Home / Recents / gesture), we enter system Picture-in-Picture
 * so video keeps playing in a floating window (VLC-style).
 *
 * Dart sets [preferPip] while a local session is playing; native then:
 *  - onUserLeaveHint → enter PiP
 *  - API 31+ auto-enter on system gesture when preferPip
 *  - notifies Dart of PiP mode changes via event channel
 */
class MainActivity : FlutterActivity() {
    companion object {
        /** Screen-capture blocking. false while in dev (DEV-PEG). */
        const val SECURE_SCREEN = false
    }

    private val PACKAGE_INFO_CHANNEL = "package_info"
    private val PIP_CHANNEL = "loca_v6/pip"
    private val PIP_EVENTS = "loca_v6/pip_events"
    private val INSTALLER_CHANNEL = "loca_v6/installer"
    private val ACTION_INSTALL_STATUS = "loca_v6.INSTALL_STATUS"
    private var installerChannel: MethodChannel? = null

    // PackageInstaller reports here. PENDING_USER_ACTION carries the system
    // confirm screen, which we must start ourselves.
    private val installReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent == null) return
            val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -999)
            val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
            if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                if (confirm != null) {
                    confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try { startActivity(confirm) } catch (_: Exception) {}
                }
                installerChannel?.invokeMethod("installStatus", mapOf("status" to "confirm"))
                return
            }
            val name = when (status) {
                PackageInstaller.STATUS_SUCCESS -> "success"
                PackageInstaller.STATUS_FAILURE_ABORTED -> "aborted"
                PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked"
                PackageInstaller.STATUS_FAILURE_CONFLICT -> "conflict"
                PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "incompatible"
                PackageInstaller.STATUS_FAILURE_INVALID -> "invalid"
                PackageInstaller.STATUS_FAILURE_STORAGE -> "storage"
                else -> "failure"
            }
            installerChannel?.invokeMethod("installStatus", mapOf("status" to name, "message" to message))
        }
    }

    /** Streams the APK into a PackageInstaller session; the system confirms. */
    private fun installApk(path: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (_: Exception) {}
            result.success("needs_permission")
            return
        }
        Thread {
            try {
                val file = File(path)
                val installer = packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                params.setSize(file.length())
                val id = installer.createSession(params)
                installer.openSession(id).use { session ->
                    file.inputStream().use { input ->
                        session.openWrite("base.apk", 0, file.length()).use { out ->
                            input.copyTo(out, 1 shl 20)
                            session.fsync(out)
                        }
                    }
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                    val pending = PendingIntent.getBroadcast(this, id,
                        Intent(ACTION_INSTALL_STATUS).setPackage(packageName), flags)
                    session.commit(pending.intentSender)
                }
                runOnUiThread { result.success("started") }
            } catch (e: Exception) {
                runOnUiThread { result.error("INSTALL", e.message, null) }
            }
        }.start()
    }

    @Volatile private var preferPip: Boolean = false
    private var pipPlaying: Boolean = true
    private var aspectW: Int = 16
    private var aspectH: Int = 9
    private var eventSink: EventChannel.EventSink? = null

    private val ACTION_PIP_REW = "loca_v6.pip.REW"
    private val ACTION_PIP_PLAY = "loca_v6.pip.PLAY"
    private val ACTION_PIP_FWD = "loca_v6.pip.FWD"
    private val pipReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            val name = when (action) {
                ACTION_PIP_REW -> "rew"
                ACTION_PIP_FWD -> "fwd"
                else -> "play"
            }
            eventSink?.success(mapOf("pipAction" to name, "inPip" to true))
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // DEV-PEG (restore before production release): screen-capture
        // blocking is PAUSED while we test from screenshots. Production: set
        //   window.setFlags(WindowManager.LayoutParams.FLAG_SECURE,
        //                   WindowManager.LayoutParams.FLAG_SECURE)
        // here again (blocks screenshots/recording and blanks Recents), and
        // drop the FLAG_SECURE check in scripts/ci/check-apk-share.sh.
        if (SECURE_SCREEN) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_SECURE,
                WindowManager.LayoutParams.FLAG_SECURE
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        flutterEngine.plugins.add(SimInfoPlugin())
        flutterEngine.plugins.add(SmsInfoPlugin())
        flutterEngine.plugins.add(DeviceIdentityPlugin())
        flutterEngine.plugins.add(TvRemotePlugin())

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PACKAGE_INFO_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInstallLocation" -> {
                        val packageName = call.argument<String>("packageName")
                        if (packageName.isNullOrBlank()) {
                            result.error("ARG_ERROR", "packageName is null or blank", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val pm = applicationContext.packageManager
                            val appInfo = pm.getApplicationInfo(packageName, 0)
                            val apkPath = appInfo.sourceDir
                            if (apkPath.isNullOrBlank()) {
                                result.error("APK_ERROR", "sourceDir is null or blank", null)
                            } else {
                                result.success(apkPath)
                            }
                        } catch (e: Exception) {
                            result.error("APK_EXCEPTION", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PIP_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setKeepScreenOn" -> {
                        val on = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(true)
                    }
                    "setPipPlaying" -> {
                        pipPlaying = call.argument<Boolean>("playing") ?: true
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            try { setPictureInPictureParams(buildPipParams()) } catch (_: Exception) {}
                        }
                        result.success(true)
                    }
                    "setPreferPip" -> {
                        preferPip = call.argument<Boolean>("enabled") ?: false
                        val w = call.argument<Int>("aspectWidth")
                        val h = call.argument<Int>("aspectHeight")
                        if (w != null && w > 0) aspectW = w
                        if (h != null && h > 0) aspectH = h
                        // Keep params fresh for gesture auto-enter (API 31+)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            try {
                                setPictureInPictureParams(buildPipParams())
                            } catch (_: Exception) { /* ignore */ }
                        }
                        result.success(preferPip)
                    }
                    "enter" -> {
                        val ok = enterPipMode()
                        result.success(ok)
                    }
                    "isSupported" -> {
                        result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                    }
                    "isInPip" -> {
                        result.success(
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N)
                                isInPictureInPictureMode
                            else false
                        )
                    }
                    else -> result.notImplemented()
                }
            }

        installerChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, INSTALLER_CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                            packageManager.canRequestPackageInstalls()
                    )
                    "install" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank() || !File(path).exists()) {
                            result.error("ARG", "APK not found", null)
                        } else {
                            installApk(path, result)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        val installFilter = IntentFilter(ACTION_INSTALL_STATUS)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(installReceiver, installFilter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(installReceiver, installFilter)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val filter = IntentFilter().apply {
                addAction(ACTION_PIP_REW)
                addAction(ACTION_PIP_PLAY)
                addAction(ACTION_PIP_FWD)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(pipReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(pipReceiver, filter)
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, PIP_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    // Immediate snapshot
                    events?.success(
                        mapOf(
                            "inPip" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                                isInPictureInPictureMode),
                            "preferPip" to preferPip,
                        )
                    )
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })
    }

    private fun pipAction(action: String, request: Int, icon: Int, title: String): RemoteAction {
        val intent = Intent(action).setPackage(packageName)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val pending = PendingIntent.getBroadcast(this, request, intent, flags)
        return RemoteAction(Icon.createWithResource(this, icon), title, title, pending)
    }

    private fun buildPipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(aspectW.coerceAtLeast(1), aspectH.coerceAtLeast(1)))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val playIcon = if (pipPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
            builder.setActions(listOf(
                pipAction(ACTION_PIP_REW, 1, android.R.drawable.ic_media_rew, "Back 10"),
                pipAction(ACTION_PIP_PLAY, 2, playIcon, if (pipPlaying) "Pause" else "Play"),
                pipAction(ACTION_PIP_FWD, 3, android.R.drawable.ic_media_ff, "Forward 10"),
            ))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // System gesture / predictive back can auto-enter when preferred.
            builder.setAutoEnterEnabled(preferPip)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun enterPipMode(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (isInPictureInPictureMode) return true
        return try {
            enterPictureInPictureMode(buildPipParams())
        } catch (e: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Home button / leave task — strongest signal for "user left while watching".
        if (preferPip && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            enterPipMode()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        }
        eventSink?.success(
            mapOf(
                "inPip" to isInPictureInPictureMode,
                "preferPip" to preferPip,
            )
        )
    }

    @Deprecated("Deprecated in Java")
    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode)
        eventSink?.success(
            mapOf(
                "inPip" to isInPictureInPictureMode,
                "preferPip" to preferPip,
            )
        )
    }

    override fun onStop() {
        // Entering PiP does not stop the activity (it stays started). onStop
        // while still in PiP is the system close (X) button — tell Dart to
        // pause and keep the playhead, not to tear the session down.
        val closedPip = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            isInPictureInPictureMode
        super.onStop()
        if (!closedPip) return
        preferPip = false
        try {
            eventSink?.success(
                mapOf(
                    "inPip" to false,
                    "pipClosed" to true,
                    "preferPip" to false,
                )
            )
        } catch (_: Exception) {
        }
    }
}
