package com.carriez.flutter_hbb

import android.app.Activity
import android.content.Intent
import android.util.Log

/** The page of Android that shows the screen on a TV by itself (Miracast, Smart View). */
object Miracast {
    private val pages
        get() = listOf(
            // Smart View of Samsung.
            Intent().setClassName("com.samsung.android.smartmirroring", "com.samsung.android.smartmirroring.CastingActivity"),
            Intent("com.samsung.wfd.LAUNCH_WFD_PICKER_DLG"),
            Intent("android.settings.WIFI_DISPLAY_SETTINGS"),
            Intent("android.settings.CAST_SETTINGS"),
        )

    /** False when this device has no such page. */
    fun open(activity: Activity): Boolean = pages.any {
        try {
            activity.startActivity(it)
            true
        } catch (e: Exception) {
            Log.d("Miracast", "$it: $e")
            false
        }
    }
}
