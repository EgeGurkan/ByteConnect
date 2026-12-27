package com.carriez.flutter_hbb

import android.view.KeyEvent

/**
 * The keys that belong to the other device during a session and never to Android: Esc, Alt, the Windows
 * key, and everything that is pressed while one of the last two is held. All other keys go their usual way.
 */
class SessionShortcuts {
    /** Places on the keyboard, because a key can be without a name. */
    private val taken = HashSet<Int>()

    fun clear() = taken.clear()

    fun take(event: KeyEvent): Boolean {
        val place = event.scanCode
        if (place == 0) return false
        // Its down came here, so its up does too.
        if (event.action == KeyEvent.ACTION_UP) return taken.remove(place)
        if (event.repeatCount > 0) return place in taken
        // The sound keys and their like stay with this device.
        val ours = place == ESC || place in HOLDING ||
            FunctionRow.number(event) > 0 && (event.isCtrlPressed || event.isAltPressed || event.isMetaPressed ||
                taken.any { it in HOLDING }) ||
            !event.isSystem && (event.isAltPressed || event.isMetaPressed || taken.any { it in HOLDING })
        if (ours) taken.add(place)
        return ours
    }

    private companion object {
        const val ESC = 1
        /** Left and right: Alt, Windows. */
        val HOLDING = setOf(56, 100, 125, 126)
    }
}

/**
 * Tablets let their user take Alt, the Windows key or Esc of a keyboard away from Android ("no action"),
 * often so that they reach an app at all. Such a key comes without a name, and the keys pressed together
 * with it do not know about it: Alt+Tab would arrive as Alt and then as Tab. During a session these keys
 * get their names back by their place on the keyboard. The same goes for F keys, see [FunctionRow].
 */
class SessionKeys {
    private class Key(val code: Int, val meta: Int)

    private val held = HashMap<Int, Key>()

    /** Went out as F keys, so they come up as such, also after Alt. */
    private val turned = HashMap<Int, Int>()

    fun clear() {
        held.clear()
        turned.clear()
    }

    fun repair(event: KeyEvent): KeyEvent {
        if (event.scanCode == 0) return event
        val key = if (event.keyCode == KeyEvent.KEYCODE_UNKNOWN) NAMELESS[event.scanCode] else null
        if (key != null && key.meta != 0) {
            if (event.action == KeyEvent.ACTION_UP) held.remove(event.scanCode) else held[event.scanCode] = key
        }
        val meta = held.values.fold(event.metaState) { all, k -> all or k.meta }
        val number = turn(event, meta)
        if (key == null && number == 0 && meta == event.metaState) return event
        return KeyEvent(
            event.downTime, event.eventTime, event.action,
            if (number > 0) KeyEvent.KEYCODE_F1 + number - 1 else key?.code ?: event.keyCode, event.repeatCount,
            meta, event.deviceId, if (number > 0) FunctionRow.PLACES[number - 1] else event.scanCode,
            event.flags, event.source
        )
    }

    private fun turn(event: KeyEvent, meta: Int): Int {
        if (event.action == KeyEvent.ACTION_UP) return turned.remove(event.scanCode) ?: 0
        turned[event.scanCode]?.let { return it }
        if (meta and (KeyEvent.META_ALT_ON or KeyEvent.META_CTRL_ON or KeyEvent.META_META_ON) == 0) return 0
        return FunctionRow.number(event).also { if (it > 0) turned[event.scanCode] = it }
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
