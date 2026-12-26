package com.carriez.flutter_hbb

import android.view.KeyEvent

/**
 * Tablets let their user take Alt, the Windows key or Esc of a keyboard away from Android ("no action"),
 * often so that they reach an app at all. Such a key comes without a name, and the keys pressed together
 * with it do not know about it: Alt+Tab would arrive as Alt and then as Tab. During a session these keys
 * get their names back by their place on the keyboard.
 */
class SessionKeys {
    private class Key(val code: Int, val meta: Int)

    private val held = HashMap<Int, Key>()

    fun clear() = held.clear()

    fun repair(event: KeyEvent): KeyEvent {
        if (event.scanCode == 0) return event
        val key = if (event.keyCode == KeyEvent.KEYCODE_UNKNOWN) NAMELESS[event.scanCode] else null
        if (key != null && key.meta != 0) {
            if (event.action == KeyEvent.ACTION_UP) held.remove(event.scanCode) else held[event.scanCode] = key
        }
        val meta = held.values.fold(event.metaState) { all, k -> all or k.meta }
        if (key == null && meta == event.metaState) return event
        return KeyEvent(
            event.downTime, event.eventTime, event.action, key?.code ?: event.keyCode, event.repeatCount,
            meta, event.deviceId, event.scanCode, event.flags, event.source
        )
    }

    private companion object {
        /** Scan codes of Linux, which are the same on every keyboard. */
        val NAMELESS = mapOf(
            1 to Key(KeyEvent.KEYCODE_ESCAPE, 0),
            29 to Key(KeyEvent.KEYCODE_CTRL_LEFT, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON),
            97 to Key(KeyEvent.KEYCODE_CTRL_RIGHT, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_RIGHT_ON),
            56 to Key(KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON),
            100 to Key(KeyEvent.KEYCODE_ALT_RIGHT, KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON),
            125 to Key(KeyEvent.KEYCODE_META_LEFT, KeyEvent.META_META_ON or KeyEvent.META_META_LEFT_ON),
            126 to Key(KeyEvent.KEYCODE_META_RIGHT, KeyEvent.META_META_ON or KeyEvent.META_META_RIGHT_ON),
        )
    }
}
