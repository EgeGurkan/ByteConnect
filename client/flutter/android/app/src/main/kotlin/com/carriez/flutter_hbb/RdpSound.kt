package com.carriez.flutter_hbb

import android.content.Context
import android.os.Build
import android.util.Log

/** The speaker and the microphone of an RDP session. Its library asks Android for them through the app. */
object RdpSound {
    private external fun init(app: Context)

    private var ready = false

    fun prepare(context: Context): Boolean {
        // The part for RDP needs Android 8.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!ready) try {
            System.loadLibrary("byterdp")
            init(context.applicationContext)
            ready = true
        } catch (e: UnsatisfiedLinkError) {
            Log.e("rdp", "sound: $e")
        }
        return ready
    }
}
