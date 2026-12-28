package com.carriez.flutter_hbb

import android.os.Handler
import android.os.Looper
import android.view.InputDevice
import android.view.KeyEvent

/**
 * The remote of a TV and the arrows of a keyboard send the same keys. The app uses them in different ways
 * (`utils/tv.dart`), so the arrows of the remote get names of their own here. A keyboard is never touched.
 */
class TvRemote(private val held: () -> Unit) {
    /** In a session the arrows may be meant for the other computer. Then they stay arrows. */
    var arrows = false

    private val clock = Handler(Looper.getMainLooper())
    private val hold = Runnable {
        wasHeld = true
        held()
    }

    private var back: KeyEvent? = null
    private var wasHeld = false

    /** Flutter hands a key that it does not use back to Android, and then it comes here a second time. */
    private val passed = ArrayDeque<KeyEvent>()

    /** Null when the key is not for this class. */
    fun take(event: KeyEvent, next: (KeyEvent) -> Boolean): Boolean? {
        if (passed.any { it === event } || !isRemote(event)) return null
        if (event.keyCode == KeyEvent.KEYCODE_BACK) {
            takeBack(event, next)
            return true
        }
        val code = NAMES[event.keyCode]
        if (code == null || arrows) return null
        return next(
            KeyEvent(
                event.downTime, event.eventTime, event.action, code, event.repeatCount, event.metaState,
                event.deviceId, event.scanCode, event.flags, event.source
            )
        )
    }

    /** What Back does is known only when it comes up. */
    private fun takeBack(event: KeyEvent, next: (KeyEvent) -> Boolean) {
        if (event.action == KeyEvent.ACTION_DOWN) {
            if (event.repeatCount == 0) {
                back = event
                wasHeld = false
                // By the clock, because not every remote repeats a key that is held.
                clock.postDelayed(hold, HOLD_MS)
            }
            return
        }
        clock.removeCallbacks(hold)
        val down = back
        back = null
        if (down == null || wasHeld || event.isCanceled) return
        for (e in listOf(down, event)) {
            passed.addLast(e)
            if (passed.size > 6) passed.removeFirst()
            next(e)
        }
    }

    private fun isRemote(event: KeyEvent): Boolean {
        // Apps on a phone that work as a remote come without a device.
        if (event.deviceId <= 0) return true
        return event.device?.keyboardType != InputDevice.KEYBOARD_TYPE_ALPHABETIC
    }

    private companion object {
        const val HOLD_MS = 500L

        /** The keys for swipes over the edge of the screen. Phones have them, a TV and a keyboard do not. */
        val NAMES = mapOf(
            KeyEvent.KEYCODE_DPAD_UP to KeyEvent.KEYCODE_SYSTEM_NAVIGATION_UP,
            KeyEvent.KEYCODE_DPAD_DOWN to KeyEvent.KEYCODE_SYSTEM_NAVIGATION_DOWN,
            KeyEvent.KEYCODE_DPAD_LEFT to KeyEvent.KEYCODE_SYSTEM_NAVIGATION_LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT to KeyEvent.KEYCODE_SYSTEM_NAVIGATION_RIGHT,
        )
    }
}
