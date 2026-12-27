package com.carriez.flutter_hbb

import android.content.Context
import android.view.InputDevice
import android.view.KeyEvent
import org.json.JSONObject

/**
 * Many keyboards for tablets send "darker" or "louder" where F4 is printed, and F4 itself only together
 * with their Fn key. Alt, Ctrl or the Windows key together with such a key means the F key: nobody holds
 * Alt to change the brightness. Which key is which differs from keyboard to keyboard, so what is not known
 * here is learned from the user.
 */
object FunctionRow {
    /** By the maker and the product: the places of the keys from F1 on, 0 for one that is as it should be. */
    private val known = mapOf("04e8:a035" to KNOWN_BOOK_COVER)
    private val learned = HashMap<String, Map<Int, Int>>()
    private const val STORE = "function_row"

    /** Linux has numbers of its own for them, the same on every keyboard. */
    val PLACES = intArrayOf(59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 87, 88)

    fun load(context: Context) {
        val store = context.getSharedPreferences(STORE, Context.MODE_PRIVATE)
        for ((keyboard, text) in store.all) learned[keyboard] = read(text as? String ?: continue)
    }

    fun read(text: String): Map<Int, Int> = try {
        val all = JSONObject(text)
        all.keys().asSequence().associate { it.toInt() to all.getInt(it) }.filterValues { it in 1..12 }
    } catch (_: Exception) {
        emptyMap()
    }

    /** `row` has the place of the key for every F key that the user pressed. An empty one forgets it. */
    fun learn(context: Context, keyboard: String, row: Map<Int, Int>) {
        val store = context.getSharedPreferences(STORE, Context.MODE_PRIVATE).edit()
        if (row.isEmpty()) {
            learned.remove(keyboard)
            store.remove(keyboard)
        } else {
            learned[keyboard] = row
            store.putString(keyboard, JSONObject(row.mapKeys { "${it.key}" }).toString())
        }
        store.apply()
    }

    fun keyboard(event: KeyEvent): String =
        InputDevice.getDevice(event.deviceId)?.let { "%04x:%04x".format(it.vendorId, it.productId) } ?: ""

    /** Which F key it is, 0 for none. */
    fun number(event: KeyEvent): Int {
        val place = event.scanCode
        if (place == 0 || place in PLACES) return 0
        val keyboard = keyboard(event)
        learned[keyboard]?.let { return it[place] ?: 0 }
        return known[keyboard]?.get(place) ?: 0
    }

    // ---- learning ----

    private var waiting: ((Map<String, Any>?) -> Unit)? = null

    /** From the first key to the end, also between two keys. */
    var isLearning = false
        private set

    fun next(done: (Map<String, Any>?) -> Unit) {
        waiting?.invoke(null)
        waiting = done
        learning(true)
    }

    fun stop() {
        val old = waiting
        waiting = null
        learning(false)
        old?.invoke(null)
    }

    /** Android does not show an app its keys for brightness and the like, but the service gets them. */
    private fun learning(on: Boolean) {
        if (isLearning == on) return
        isLearning = on
        InputService.ctx?.updateServiceInfo()
    }

    /** While the user shows the keys, no key does anything else. */
    fun take(event: KeyEvent): Boolean {
        if (!isLearning || event.scanCode == 0 || event.keyCode == KeyEvent.KEYCODE_BACK) return false
        if (event.action == KeyEvent.ACTION_UP) {
            val done = waiting ?: return true
            waiting = null
            done(mapOf("keyboard" to keyboard(event), "place" to event.scanCode, "own" to (event.scanCode in PLACES)))
        }
        return true
    }
}

/** Samsung Book Cover Keyboard of the Galaxy Tab S9 and S10. */
private val KNOWN_BOOK_COVER = mapOf(224 to 4, 225 to 5)