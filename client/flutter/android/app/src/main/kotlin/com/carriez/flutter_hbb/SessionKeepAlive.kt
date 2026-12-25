package com.carriez.flutter_hbb

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import ffi.FFI

/** Keeps the CPU and Wi-Fi awake for a connection while the screen is off. */
class SessionLocks(context: Context, tag: String) {
    private val app = context.applicationContext
    private val cpu = (app.getSystemService(Context.POWER_SERVICE) as PowerManager)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "byteconnect:$tag")
        .apply { setReferenceCounted(false) }

    @Suppress("DEPRECATION")
    private val wifi = (app.getSystemService(Context.WIFI_SERVICE) as WifiManager)
        .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "byteconnect:$tag")
        .apply { setReferenceCounted(false) }

    @Synchronized
    fun hold(active: Boolean) {
        if (active) {
            if (!cpu.isHeld) cpu.acquire()
            if (!wifi.isHeld) wifi.acquire()
        } else {
            if (cpu.isHeld) cpu.release()
            if (wifi.isHeld) wifi.release()
        }
    }
}

/** Runs while this phone controls another device, so locking the phone does not end the session. */
class SessionKeepAliveService : Service() {
    companion object {
        private const val TAG = "SessionKeepAlive"
        private const val CHANNEL_ID = "ByteConnectSession"
        private const val NOTIFY_ID = 2

        fun set(context: Context, active: Boolean) {
            val intent = Intent(context, SessionKeepAliveService::class.java)
            try {
                if (active) context.startService(intent) else context.stopService(intent)
            } catch (e: IllegalStateException) {
                Log.e(TAG, "Failed to change the session service", e)
            }
        }
    }

    private val locks by lazy { SessionLocks(this, "session") }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIFY_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                )
            } else {
                startForeground(NOTIFY_ID, notification())
            }
        } catch (e: RuntimeException) {
            Log.e(TAG, "Failed to enter the foreground", e)
        }
        locks.hold(true)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        locks.hold(false)
        super.onDestroy()
    }

    // Swiping the app away leaves no screen to close the session from.
    override fun onTaskRemoved(rootIntent: Intent?) {
        FFI.closeAllSessions()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun notification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID, DEFAULT_NOTIFY_TITLE, NotificationManager.IMPORTANCE_LOW
            )
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .createNotificationChannel(channel)
        }
        val open = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val mutability =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_stat_logo)
            .setContentTitle(DEFAULT_NOTIFY_TITLE)
            .setContentText(translate("The session stays open while the screen is locked"))
            .setContentIntent(PendingIntent.getActivity(this, 1, open, mutability))
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
    }
}
