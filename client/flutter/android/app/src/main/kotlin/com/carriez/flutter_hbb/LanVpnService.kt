package com.carriez.flutter_hbb

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.system.OsConstants
import android.util.Log
import ffi.FFI
import io.flutter.embedding.android.FlutterActivity
import org.json.JSONArray
import org.json.JSONObject
import kotlin.concurrent.thread

/** The `lan` folder. It moves the packets of the rooms. */
object LanNative {
    init {
        System.loadLibrary("bytelan")
    }

    /** Starts the rooms that are new and ends those that are gone. */
    external fun start(settings: String): String

    /** `!` means that no room uses it yet, `~` that some do. */
    external fun attach(fd: Int): String
    external fun status(): String
    external fun stop()
}

/**
 * The virtual network of the LAN bridge. Android keeps a VPN service alive while the screen is off.
 * It follows the rooms by itself, so it also works while the window of the app is closed. Android has
 * a place for one VPN only, so all rooms share it.
 */
class LanVpnService : VpnService() {
    companion object {
        private const val TAG = "LanVpnService"
        private const val STOP = "com.carriez.flutter_hbb.LAN_STOP"
        private const val KEY_ON = "lan_bridge_on"

        @Volatile
        private var state = "off"

        /** Whoever switches off and on again quickly gets a new service while the last one still ends. */
        private val turn = Any()

        private fun prefs(c: Context) =
            c.getSharedPreferences(KEY_SHARED_PREFERENCES, FlutterActivity.MODE_PRIVATE)

        fun start(c: Context) {
            prefs(c).edit().putBoolean(KEY_ON, true).apply()
            // On its way from now on, before the service itself gets to say so.
            if (state == "off") state = "starting"
            try {
                c.startService(Intent(c, LanVpnService::class.java))
            } catch (e: Exception) {
                state = "off"
                throw e
            }
        }

        fun stop(c: Context) {
            prefs(c).edit().putBoolean(KEY_ON, false).apply()
            if (state != "off") c.startService(Intent(c, LanVpnService::class.java).setAction(STOP))
        }

        /** After the phone was off. Another VPN that is already there stays. */
        fun startAtBoot(c: Context) {
            if (!prefs(c).getBoolean(KEY_ON, false) || otherVpn(c)) return
            try {
                if (prepare(c) == null) start(c)
            } catch (e: Exception) {
                Log.e(TAG, "boot: $e")
            }
        }

        fun otherVpn(c: Context): Boolean {
            if (state != "off" || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
            val m = c.getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
            return m.allNetworks.any {
                m.getNetworkCapabilities(it)?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN) == true
            }
        }

        fun status(): String {
            val s = JSONObject().put("state", state)
            if (state == "on") s.put("detail", JSONObject(LanNative.status()))
            return s.toString()
        }
    }

    @Volatile
    private var running = false
    private var tun: ParcelFileDescriptor? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            end()
            return START_NOT_STICKY
        }
        if (!running) {
            running = true
            state = "starting"
            val dir = prefs(this).getString(KEY_APP_DIR_CONFIG_PATH, "") ?: ""
            thread {
                synchronized(turn) {
                    if (running) {
                        state = "starting"
                        FFI.lanInit(dir)
                        follow()
                    }
                }
            }
        }
        return START_STICKY
    }

    private fun rooms(settings: String): List<JSONObject> {
        val all = if (settings.isEmpty()) JSONArray() else JSONObject(settings).getJSONArray("rooms")
        return (0 until all.length()).map { all.getJSONObject(it) }
    }

    /** Starts the network again when the rooms change, and waits while there is none. */
    private fun follow() {
        var current = ""
        var retry = 0L
        while (running) {
            val want = FFI.lanSettings()
            // Names and addresses of the others change often and do not matter here.
            val id = rooms(want).joinToString("\n") {
                it.getString("network") + it.getString("secret") + it.getString("ip")
            }
            if (id != current && System.currentTimeMillis() >= retry) {
                current = ""
                if (id.isEmpty()) {
                    down()
                    state = "starting"
                } else if (up(want)) {
                    current = id
                    state = "on"
                } else {
                    state = "error"
                    retry = System.currentTimeMillis() + 10_000
                }
            }
            Thread.sleep(1500)
        }
        down()
        state = "off"
    }

    /** The rooms that stay go on meanwhile. Only their way into the phone changes, for a moment. */
    private fun up(settings: String): Boolean {
        try {
            val error = LanNative.start(settings)
            if (error.isNotEmpty()) throw IllegalStateException(error)
            // Only the addresses of the rooms. Everything else goes its usual way.
            val b = Builder().setSession("Byte Connect LAN").setMtu(1300)
                .allowFamily(OsConstants.AF_INET6)
                .allowFamily(OsConstants.AF_INET)
            for (r in rooms(settings)) {
                val ip = r.getString("ip").substringBefore('/')
                b.addAddress(ip, 24).addRoute(ip.substringBeforeLast('.') + ".0", 24)
            }
            // Games look for a game on the network with a call to everybody. Minecraft has a group of its own.
            b.addRoute("255.255.255.255", 32).addRoute("224.0.2.60", 32)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) b.setMetered(false)
            val next = b.establish() ?: throw IllegalStateException("not allowed")
            val before = tun
            tun = next
            var last = ""
            for (i in 0 until 40) {
                last = LanNative.attach(next.fd)
                if (last.isEmpty()) break
                Thread.sleep(250)
            }
            before?.close()
            if (last.startsWith("!")) throw IllegalStateException(last)
            return true
        } catch (e: Exception) {
            Log.e(TAG, "up: $e")
            down()
            return false
        }
    }

    private fun down() {
        LanNative.stop()
        tun?.close()
        tun = null
    }

    private fun end() {
        running = false
        stopSelf()
    }

    /** Another VPN took over, or the user ended it in the settings of the phone. */
    override fun onRevoke() {
        prefs(this).edit().putBoolean(KEY_ON, false).apply()
        end()
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }
}
