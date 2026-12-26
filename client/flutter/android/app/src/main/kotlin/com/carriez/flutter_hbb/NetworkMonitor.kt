package com.carriez.flutter_hbb

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import ffi.FFI
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Watches Android network restoration (Wi-Fi / Ethernet / Cellular, including delayed ISP recovery
 * after a router reboot via NET_CAPABILITY_VALIDATED), Doze/idle exits, and runs a low-power
 * 10-minute Doze-safe heartbeat while MainService is active.
 *
 * Critically: never defers work with Handler.postDelayed (which uses uptimeMillis and freezes
 * while the screen is off!). Instead acquires a short bounded PARTIAL_WAKE_LOCK right inside
 * each callback, executes the synchronous Rust reconnect/heartbeat on a single worker thread,
 * and releases the lock immediately on completion.
 */
object NetworkMonitor {
    private const val TAG = "NetworkMonitor"
    private const val ACTION_HEARTBEAT = "com.carriez.flutter_hbb.ACTION_KEEPALIVE_HEARTBEAT"
    private const val HEARTBEAT_INTERVAL_MS = 10 * 60 * 1000L // 10 min (< 15 min NOTE_TTL)
    private const val HEARTBEAT_REQ_CODE = 4102

    private val registered = AtomicBoolean(false)
    private val heartbeatActive = AtomicBoolean(false)
    private val validatedByNet = ConcurrentHashMap<Network, Boolean>()
    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "bc-net-worker").apply { isDaemon = true }
    }
    private val netWorkerBusy = AtomicBoolean(false)
    private val netWorkerPending = AtomicBoolean(false)
    private val needDelayedRecheck = AtomicBoolean(false)

    fun register(context: Context) {
        if (!registered.compareAndSet(false, true)) return
        val app = context.applicationContext
        registerNetworkCallback(app)
        registerPowerReceivers(app)
    }

    fun startHeartbeat(context: Context) {
        val app = context.applicationContext
        heartbeatActive.set(true)
        scheduleNextHeartbeat(app)
    }

    fun stopHeartbeat(context: Context) {
        val app = context.applicationContext
        heartbeatActive.set(false)
        val am = app.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        am.cancel(heartbeatPendingIntent(app))
    }

    internal fun onHeartbeatAlarm(context: Context) {
        val app = context.applicationContext
        if (heartbeatActive.get() || MainService.isRunning || isBackgroundServiceEnabled(app)) {
            scheduleNextHeartbeat(app)
        }
        val wl = acquireShortWakeLock(app, "byteconnect:heartbeat", 14_000L)
        executor.execute {
            try {
                Log.d(TAG, "Running Doze-safe keepalive heartbeat")
                FFI.onHeartbeat()
            } catch (e: Throwable) {
                Log.w(TAG, "onHeartbeat failed: ${e.message}")
            } finally {
                releaseWakeLock(wl)
            }
        }
    }

    private fun heartbeatPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, KeepAliveReceiver::class.java).apply {
            action = ACTION_HEARTBEAT
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getBroadcast(context, HEARTBEAT_REQ_CODE, intent, flags)
    }

    private fun scheduleNextHeartbeat(context: Context) {
        val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val triggerAt = SystemClock.elapsedRealtime() + HEARTBEAT_INTERVAL_MS
        val pi = heartbeatPendingIntent(context)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                am.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
            } else {
                am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pi)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to schedule keepalive heartbeat: ${e.message}")
        }
    }

    private fun registerNetworkCallback(context: Context) {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val caps = cm.getNetworkCapabilities(network)
                val validated = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                validatedByNet[network] = validated
                Log.d(TAG, "Network available (validated=$validated)")
                // If not validated yet (Wi-Fi just joined router before ISP/DHCP ready),
                // request a 3s follow-up check in case the ROM does not emit VALIDATED later.
                triggerNetworkRecover(context, recheckIfUnvalidated = !validated)
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                val validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                val prev = validatedByNet.put(network, validated)
                // Critical for power/ISP outages: Wi-Fi connects before the modem gets internet,
                // then Android flips VALIDATED from false -> true once internet comes back.
                if (validated && prev != true) {
                    Log.d(TAG, "Network validated, reconnecting engine")
                    triggerNetworkRecover(context, recheckIfUnvalidated = false)
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                triggerNetworkRecover(context, recheckIfUnvalidated = false)
            }

            override fun onLost(network: Network) {
                validatedByNet.remove(network)
                Log.d(TAG, "Network lost")
                triggerNetworkRecover(context, recheckIfUnvalidated = false)
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                cm.registerDefaultNetworkCallback(callback)
            } else {
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(req, callback)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register network callback: ${e.message}")
        }
    }

    private fun registerPowerReceivers(context: Context) {
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            }
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val action = intent?.action ?: return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                    action == PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED
                ) {
                    val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                    if (pm != null && !pm.isDeviceIdleMode) {
                        Log.d(TAG, "Exited Doze mode, refreshing engine")
                        triggerNetworkRecover(context, recheckIfUnvalidated = false)
                    }
                } else if (action == Intent.ACTION_SCREEN_ON) {
                    triggerNetworkRecover(context, recheckIfUnvalidated = false)
                }
            }
        }
        try {
            ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register power receiver: ${e.message}")
        }
    }

    private fun triggerNetworkRecover(context: Context, recheckIfUnvalidated: Boolean) {
        if (recheckIfUnvalidated) {
            needDelayedRecheck.set(true)
        }
        if (!netWorkerBusy.compareAndSet(false, true)) {
            netWorkerPending.set(true)
            return
        }
        val app = context.applicationContext
        val wl = acquireShortWakeLock(app, "byteconnect:net-recover", 20_000L)
        executor.execute {
            try {
                // Brief settle pause on the worker thread (WakeLock is held so CPU will not sleep).
                Thread.sleep(250L)
                var passes = 0
                while (passes < 4) {
                    passes++
                    netWorkerPending.set(false)
                    try {
                        FFI.onNetworkChanged()
                    } catch (e: Throwable) {
                        Log.w(TAG, "onNetworkChanged failed: ${e.message}")
                    }
                    if (netWorkerPending.compareAndSet(true, false)) {
                        continue
                    }
                    if (needDelayedRecheck.compareAndSet(true, false)) {
                        Thread.sleep(3000L)
                        continue
                    }
                    break
                }
            } catch (_: InterruptedException) {
            } finally {
                netWorkerBusy.set(false)
                releaseWakeLock(wl)
                // If another event arrived right as we exited, schedule one clean follow-up.
                if (netWorkerPending.compareAndSet(true, false)) {
                    triggerNetworkRecover(app, recheckIfUnvalidated = false)
                }
            }
        }
    }

    private fun acquireShortWakeLock(context: Context, tag: String, timeoutMs: Long): PowerManager.WakeLock? {
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return null
            pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, tag).apply {
                setReferenceCounted(false)
                acquire(timeoutMs)
            }
        } catch (e: Exception) {
            Log.w(TAG, "WakeLock acquire failed: ${e.message}")
            null
        }
    }

    private fun releaseWakeLock(wl: PowerManager.WakeLock?) {
        try {
            if (wl != null && wl.isHeld) wl.release()
        } catch (_: Throwable) {
        }
    }
}

class KeepAliveReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        NetworkMonitor.onHeartbeatAlarm(context)
    }
}
