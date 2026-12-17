package com.wowzee.loca.tvremote

import android.app.UiModeManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.util.Log

/**
 * Brings the kiosk up by itself on a TV, so the display is reachable without
 * anything having to launch it remotely.
 *
 * Why this exists
 * ---------------
 * "Play on display" failed with "Display not reachable", which is the phone
 * failing to reach :8440 on the TV. :8440 only exists while the app is
 * running, and nothing could start the app on the box any more.
 *
 * It used to be started over network ADB (LocalAdbInjector), dropped in
 * 4c2cb76 because it carried a Play Protect "remote access tool" signature.
 * DIAL replaced it, and DIAL cannot launch a sideloaded app: it launches by
 * REGISTERED app name, and a registration is something Google issues for Cast
 * receivers. A launch-path probe against the Google TV Streamer shows it
 * plainly -- the box answers HTTP 200 for YouTube and 404 for Wowzee,
 * loca_v6 and com.example.loca_v6 alike. No name, retry or code change on our
 * side can make that 404 a 200.
 *
 * So instead of hunting for another way to reach in from outside, the box
 * starts the kiosk itself and keeps it up. A dedicated display should be
 * running already; the remote launch was the wrong shape for the problem.
 *
 * Scope
 * -----
 * TV only. A phone that happens to install this build must never have an
 * activity thrown at its face on boot, so the receiver no-ops unless the
 * device reports itself as a television -- the same leanback signal
 * DeviceRole._detect() uses on the Dart side.
 *
 * MY_PACKAGE_REPLACED matters as much as BOOT_COMPLETED here: every APK
 * update stops the kiosk, and without this the TV sits dark until someone
 * walks over to it. That is most of what "the display went unreachable again"
 * has meant in testing.
 *
 * Caveat, honestly
 * ----------------
 * Android 10+ restricts starting an activity from the background. TV builds
 * are usually permissive about it for leanback launchers, which is why this
 * works on a set-top box where it would not on a phone -- but it is not
 * guaranteed across every OEM. The start is therefore attempted, never
 * assumed, and the outcome is logged under the KIOSK_BOOT tag so a failure is
 * visible in logcat instead of looking like yet another network fault.
 */
class KioskBootReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "KIOSK_BOOT"
        private const val QUICKBOOT = "android.intent.action.QUICKBOOT_POWERON"
        private const val QUICKBOOT_HTC = "com.htc.intent.action.QUICKBOOT_POWERON"

        /** The same leanback signal the Dart DeviceRole check uses. */
        fun isTelevision(context: Context): Boolean {
            val pm = context.packageManager
            if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) return true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP &&
                pm.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
            ) return true
            val ui = context.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
            return ui?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val wanted = action == Intent.ACTION_BOOT_COMPLETED ||
            action == Intent.ACTION_MY_PACKAGE_REPLACED ||
            action == QUICKBOOT ||
            action == QUICKBOOT_HTC
        if (!wanted) return

        if (!isTelevision(context)) {
            Log.i(TAG, "$action ignored: not a television, kiosk autostart is TV-only")
            return
        }

        val launch = context.packageManager
            .getLaunchIntentForPackage(context.packageName)
        if (launch == null) {
            Log.w(TAG, "no launch intent for ${context.packageName}; cannot start kiosk")
            return
        }
        launch.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
        )

        try {
            context.startActivity(launch)
            Log.i(TAG, "$action -> kiosk start requested; :8440 should bind shortly")
        } catch (e: Exception) {
            // Background activity starts can be refused. Say so clearly: this
            // surfaces downstream as "Display not reachable", and three test
            // rounds were spent looking at the network for exactly this.
            Log.e(TAG, "$action -> kiosk start REFUSED by the system: ${e.message}. " +
                "The display will stay unreachable until the app is opened on the TV.")
        }
    }
}
