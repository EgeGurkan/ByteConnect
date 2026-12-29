package com.carriez.flutter_hbb

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Log
import android.util.Rational
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat

/**
 * The small window above other apps in which the pictures of a call go on. The app becomes one by itself when
 * the user leaves it while there is something to see. Its buttons lead to the other pictures.
 */
object CallPip {
    private const val TAG = "CallPip"
    private const val BEFORE = "com.byteconnect.app.PICTURE_BEFORE"
    private const val NEXT = "com.byteconnect.app.PICTURE_NEXT"

    /** There is a picture to show. */
    var ready = false
        private set
    private var several = false
    private var ratio = 1778
    private var receiver: BroadcastReceiver? = null

    private fun can(context: Context) = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    @RequiresApi(Build.VERSION_CODES.O)
    private fun button(context: Context, action: String, icon: Int, name: String): RemoteAction {
        val intent = Intent(action).setPackage(context.packageName)
        val tap = PendingIntent.getBroadcast(
            context, action.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val text = translate(name)
        return RemoteAction(Icon.createWithResource(context, icon), text, text, tap)
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun params(activity: Activity): PictureInPictureParams {
        val all = PictureInPictureParams.Builder().setAspectRatio(Rational(ratio.coerceIn(420, 2388), 1000))
        all.setActions(
            if (!several) emptyList() else listOf(
                button(activity, BEFORE, android.R.drawable.ic_media_previous, "picture-before"),
                button(activity, NEXT, android.R.drawable.ic_media_next, "picture-next")
            )
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            all.setAutoEnterEnabled(ready).setSeamlessResizeEnabled(false)
        }
        return all.build()
    }

    /** What the app shows now: whether there is a picture, whether the call goes on, whether there are several
     * pictures, and the width of this one for a height of 1000. */
    fun set(activity: Activity, all: List<*>?, onTv: Boolean) {
        ready = all?.getOrNull(0) == true && !onTv
        several = all?.getOrNull(2) == true
        ratio = all?.getOrNull(3) as? Int ?: ratio
        if (!can(activity)) return
        try {
            activity.setPictureInPictureParams(params(activity))
        } catch (e: RuntimeException) {
            Log.e(TAG, "the small window: $e")
        }
        // The call is over, and nothing is left to show.
        if (all?.getOrNull(1) != true && activity.isInPictureInPictureMode) activity.moveTaskToBack(true)
    }

    /** Returns whether this device can. */
    fun enter(activity: Activity): Boolean {
        if (!can(activity)) return false
        return try {
            activity.enterPictureInPictureMode(params(activity))
        } catch (e: RuntimeException) {
            Log.e(TAG, "the small window: $e")
            false
        }
    }

    /** The buttons of the window are only there while it is small. */
    fun listen(context: Context, on: Boolean, step: (Int) -> Unit) {
        receiver?.let { context.unregisterReceiver(it) }
        receiver = null
        if (!on) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) = step(if (i?.action == NEXT) 1 else -1)
        }
        val which = IntentFilter(NEXT).apply { addAction(BEFORE) }
        ContextCompat.registerReceiver(context, r, which, ContextCompat.RECEIVER_NOT_EXPORTED)
        receiver = r
    }
}
