package com.wowzee.loca.tvremote

import android.accessibilityservice.AccessibilityService
import android.util.Log
import android.view.accessibility.AccessibilityEvent

/**
 * System navigation for the kiosk when it is NOT the foreground app.
 *
 * An ordinary app cannot inject input into the TV's launcher or other apps
 * (INJECT_EVENTS is signature|privileged). An AccessibilityService can, with
 * the user's one-time consent, perform the global navigation actions —
 * HOME, BACK, RECENTS — without that permission. This is the on-device path
 * for boxes that expose no developer/ADB menu (e.g. the Vitron "SMART_TV").
 *
 * It does not read screen content; onAccessibilityEvent is a no-op. It exists
 * only to hold the privilege that lets performGlobalAction work, which the
 * TvRemotePlugin calls into via [instance].
 *
 * NOTE: global actions cover HOME / BACK / RECENTS reliably. True D-pad focus
 * movement across a launcher is not a global action and is intentionally left
 * to a real vendor remote service / ADB.
 */
class WowzeeAccessibilityService : AccessibilityService() {

    companion object {
        private const val TAG = "WowzeeA11y"

        @Volatile
        var instance: WowzeeAccessibilityService? = null
            private set
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        Log.i(TAG, "accessibility service connected")
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Deliberately does nothing: we never inspect the screen.
    }

    override fun onInterrupt() {}

    /** Perform a global navigation action. Returns false if unsupported. */
    fun doGlobal(action: String): Boolean {
        val code = when (action) {
            "HOME" -> GLOBAL_ACTION_HOME
            "BACK" -> GLOBAL_ACTION_BACK
            "RECENTS" -> GLOBAL_ACTION_RECENTS
            else -> return false
        }
        return try {
            performGlobalAction(code)
        } catch (e: Exception) {
            Log.w(TAG, "performGlobalAction($action) failed: ${e.message}")
            false
        }
    }
}
