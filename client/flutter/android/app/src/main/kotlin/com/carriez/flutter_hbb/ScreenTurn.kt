package com.carriez.flutter_hbb

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.view.Surface

/**
 * Turns the screen of a tablet. Android 12 and later let a large screen ignore the orientation an app
 * asks for, so there the setting of the device itself is changed. It is lent: whoever leaves the
 * session gets their own setting back, also after the app was killed, see MainApplication.
 */
class ScreenTurn(private val activity: Activity) {
    /** What the session wants, null while Android decides. */
    private var portrait: Boolean? = null
    private var visible = false

    /** "native": the orientation request of the app is enough here. */
    fun set(to: String?): String {
        if (to == null) {
            portrait = null
            giveBack(activity)
            return "ok"
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            activity.resources.configuration.smallestScreenWidthDp < 600) return "native"
        if (!Settings.System.canWrite(activity)) return "permission"
        portrait = to == "portrait"
        return if (apply()) "ok" else "native"
    }

    fun onStart() {
        visible = true
        apply()
    }

    fun onStop() {
        visible = false
        if (portrait != null) giveBack(activity)
    }

    private fun apply(): Boolean {
        val want = portrait ?: return false
        if (!visible || !Settings.System.canWrite(activity)) return false
        @Suppress("DEPRECATION")
        val now = activity.windowManager.defaultDisplay.rotation
        val isPortrait = activity.resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT
        val upright = now == Surface.ROTATION_0 || now == Surface.ROTATION_180
        val rotation = when {
            want == isPortrait -> now
            upright -> Surface.ROTATION_90
            else -> Surface.ROTATION_0
        }
        return try {
            val resolver = activity.contentResolver
            val prefs = prefs(activity)
            if (!prefs.contains(AUTO)) {
                // On disk before the change, or a killed app could not give it back.
                prefs.edit()
                    .putInt(AUTO, Settings.System.getInt(resolver, Settings.System.ACCELEROMETER_ROTATION, 0))
                    .putInt(USER, Settings.System.getInt(resolver, Settings.System.USER_ROTATION, 0))
                    .putInt(OURS, rotation)
                    .commit()
            } else {
                prefs.edit().putInt(OURS, rotation).commit()
            }
            Settings.System.putInt(resolver, Settings.System.USER_ROTATION, rotation)
            Settings.System.putInt(resolver, Settings.System.ACCELEROMETER_ROTATION, 0)
            true
        } catch (e: Exception) {
            Log.e(TAG, "turn", e)
            giveBack(activity)
            false
        }
    }

    companion object {
        private const val TAG = "ScreenTurn"
        private const val AUTO = "auto"
        private const val USER = "user"
        private const val OURS = "ours"

        private fun prefs(context: Context) =
            context.getSharedPreferences("screen_turn", Context.MODE_PRIVATE)

        fun giveBack(context: Context) {
            val prefs = prefs(context)
            if (!prefs.contains(AUTO)) return
            try {
                val resolver = context.contentResolver
                // Someone who changed the setting in the meantime keeps what they chose.
                if (Settings.System.getInt(resolver, Settings.System.ACCELEROMETER_ROTATION, 0) == 0 &&
                    Settings.System.getInt(resolver, Settings.System.USER_ROTATION, 0) == prefs.getInt(OURS, 0)) {
                    Settings.System.putInt(resolver, Settings.System.USER_ROTATION, prefs.getInt(USER, 0))
                    Settings.System.putInt(resolver, Settings.System.ACCELEROMETER_ROTATION, prefs.getInt(AUTO, 0))
                }
            } catch (e: Exception) {
                Log.e(TAG, "give back", e)
            }
            prefs.edit().clear().commit()
        }
    }
}