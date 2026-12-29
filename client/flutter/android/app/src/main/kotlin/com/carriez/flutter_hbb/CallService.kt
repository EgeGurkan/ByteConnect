package com.carriez.flutter_hbb

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.util.Rational
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Runs during a call, so that it goes on when another app is in front or the screen is off. Android lets an
 * app use the microphone, the camera and the picture of the screen only while it says so here.
 */
class CallService : Service() {
    companion object {
        private const val TAG = "CallService"
        private const val NOTIFY_ID = 5
        private const val PARTS = "parts"

        /** A call is under way. It lives in the window of the app, so that may not close. */
        @Volatile
        var talks = false
            private set

        private val waiting = mutableListOf<() -> Unit>()

        private fun tellReady() {
            val all = waiting.toList()
            waiting.clear()
            all.forEach { it() }
        }

        /**
         * What the call uses: "mic,camera,screen". Nothing ends it. [ready] runs when Android knows: the
         * picture of the screen may not begin before.
         */
        fun set(context: Context, parts: String, ready: () -> Unit) {
            talks = parts.isNotEmpty()
            val intent = Intent(context, CallService::class.java).putExtra(PARTS, parts)
            if (parts.isEmpty()) {
                context.stopService(intent)
                tellReady()
                ready()
                return
            }
            var told = false
            val once = {
                if (!told) {
                    told = true
                    ready()
                }
            }
            waiting.add(once)
            Handler(Looper.getMainLooper()).postDelayed({
                waiting.remove(once)
                once()
            }, 3000)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: IllegalStateException) {
                Log.e(TAG, "the service of the call: $e")
                tellReady()
            }
        }

        private var player: MediaPlayer? = null

        /** A key for the volume means: I noticed. Also on the lock screen and in another app. */
        private var quiet: BroadcastReceiver? = null

        /** The keys come here while another app is open or the screen is locked, also when the ringing is at
         * zero already and nothing would change. */
        private var keys: MediaSession? = null

        val rings get() = player != null

        fun ring(context: Context, on: Boolean) {
            player?.release()
            player = null
            quiet?.let { context.unregisterReceiver(it) }
            quiet = null
            keys?.release()
            keys = null
            if (!on) return
            try {
                val sound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE) ?: return
                player = MediaPlayer().apply {
                    setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    setDataSource(context, sound)
                    isLooping = true
                    prepare()
                    start()
                }
                val began = SystemClock.elapsedRealtime()
                val listener = object : BroadcastReceiver() {
                    override fun onReceive(c: Context?, i: Intent?) {
                        // The system may say how loud it is when the sound begins.
                        if (SystemClock.elapsedRealtime() - began > 500) ring(context, false)
                    }
                }
                ContextCompat.registerReceiver(
                    context, listener, IntentFilter("android.media.VOLUME_CHANGED_ACTION"),
                    ContextCompat.RECEIVER_EXPORTED
                )
                quiet = listener
                keys = MediaSession(context, "ring").apply {
                    // Android hands the keys over only to a session with a callback.
                    setCallback(object : MediaSession.Callback() {}, Handler(Looper.getMainLooper()))
                    setPlaybackToRemote(object : VolumeProvider(VOLUME_CONTROL_RELATIVE, 1, 1) {
                        override fun onAdjustVolume(direction: Int) {
                            if (direction != 0) Handler(Looper.getMainLooper()).post { ring(context, false) }
                        }
                    })
                    setPlaybackState(
                        PlaybackState.Builder().setState(PlaybackState.STATE_PLAYING, 0, 1f).build()
                    )
                    isActive = true
                }
            } catch (e: Exception) {
                Log.e(TAG, "ringing: $e")
            }
        }

        /** Makes the app a small window above the others. Returns whether this device can. */
        fun small(activity: Activity, width: Int, height: Int): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
            return try {
                activity.enterPictureInPictureMode(
                    PictureInPictureParams.Builder().setAspectRatio(Rational(width, height)).build()
                )
            } catch (e: Exception) {
                Log.e(TAG, "small window: $e")
                false
            }
        }
    }

    private val locks by lazy { SessionLocks(this, "call") }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun may(permission: String) =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val parts = intent?.getStringExtra(PARTS)?.split(",") ?: emptyList()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                var type = 0
                if ("mic" in parts && may(Manifest.permission.RECORD_AUDIO)) {
                    type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                }
                if ("camera" in parts && may(Manifest.permission.CAMERA)) {
                    type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                }
                if ("screen" in parts) {
                    type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
                }
                if (type == 0 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    type = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                }
                startForeground(NOTIFY_ID, notification(), type)
            } else {
                startForeground(NOTIFY_ID, notification())
            }
        } catch (e: RuntimeException) {
            Log.e(TAG, "Failed to enter the foreground", e)
        }
        locks.hold(true)
        tellReady()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        locks.hold(false)
        super.onDestroy()
    }

    // Swiping the app away ends the call: nothing is left that could hang up.
    override fun onTaskRemoved(rootIntent: Intent?) {
        talks = false
        ring(applicationContext, false)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun notification(): Notification {
        val open = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val mutability =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        return NotificationCompat.Builder(this, NoticeChannels.SESSION)
            .setSmallIcon(R.mipmap.ic_stat_logo)
            .setContentTitle(DEFAULT_NOTIFY_TITLE)
            .setContentText(translate("call-going-on"))
            .setContentIntent(PendingIntent.getActivity(this, 5, open, mutability))
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
    }
}