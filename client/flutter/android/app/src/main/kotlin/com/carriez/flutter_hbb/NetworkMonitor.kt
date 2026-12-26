package com.carriez.flutter_hbb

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
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.content.ContextCompat
import ffi.FFI
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Watches Android network restoration (Wi-Fi / Ethernet / Cellular, including delayed ISP recovery
 * after a router reboot via NET_CAPABILITY_VALIDATED) and Doze/idle exits, nudging the native
 * ByteLink engine immediately without holding any WakeLock or polling.
 */
object NetworkMonitor {
    private const val TAG = "NetworkMonitor"
    private val registered = AtomicBoolean(false)
    private val validatedByNet = ConcurrentHashMap<Network, Boolean>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingNotify: Runnable? = null

    fun register(context: Context) {
        if (!registered.compareAndSet(false, true)) return
        val app = context.applicationContext
        registerNetworkCallback(app)
        registerPowerReceivers(app)
    }

    private fun registerNetworkCallback(context: Context) {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val caps = cm.getNetworkCapabilities(network)
                val validated = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                validatedByNet[network] = validated
                Log.d(TAG, "Network available (validated=$validated)")
                scheduleNotify(400L)
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                val validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                val prev = validatedByNet.put(network, validated)
                // Critical for power/ISP outages: Wi-Fi connects before the modem gets internet,
                // then Android flips VALIDATED from false -> true once internet comes back.
                if (validated && prev != true) {
                    Log.d(TAG, "Network validated, reconnecting engine")
                    scheduleNotify(250L)
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                scheduleNotify(500L)
            }

            override fun onLost(network: Network) {
                validatedByNet.remove(network)
                Log.d(TAG, "Network lost")
                scheduleNotify(600L)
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
                        scheduleNotify(300L)
                    }
                } else if (action == Intent.ACTION_SCREEN_ON) {
                    scheduleNotify(500L)
                }
            }
        }
        try {
            ContextCompat.registerReceiver(context, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        } catch (e: Exception) {
            Log.w(TAG, "Failed to register power receiver: ${e.message}")
        }
    }

    @Synchronized
    private fun scheduleNotify(delayMs: Long) {
        pendingNotify?.let { mainHandler.removeCallbacks(it) }
        val task = Runnable {
            thread(name = "bc-net-notify") {
                try {
                    FFI.onNetworkChanged()
                } catch (e: Throwable) {
                    Log.w(TAG, "onNetworkChanged failed: ${e.message}")
                }
            }
        }
        pendingNotify = task
        mainHandler.postDelayed(task, delayMs)
    }
}
