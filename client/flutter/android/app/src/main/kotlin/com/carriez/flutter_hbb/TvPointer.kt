package com.carriez.flutter_hbb

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import androidx.annotation.RequiresApi
import kotlin.math.abs

/**
 * Another device controls this TV. The apps of a TV know the keys of a remote and mostly nothing of fingers,
 * so a touch that is only passed on does nothing there. Here a click presses the button under it, a drag and
 * the wheel become the arrows, and a pointer shows where one is.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
class TvPointer(private val service: AccessibilityService, private val tap: (Int, Int, Long) -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private var x = 0
    private var y = 0
    private var down = false
    private var downAt = 0L

    /** From here to the next step of a drag. */
    private var fromX = 0
    private var fromY = 0
    private var dragged = false

    private var arrow: Arrow? = null
    private val hide = Runnable { remove() }

    /** Returns false for what works on a TV as it does everywhere. */
    fun mouse(mask: Int, px: Int, py: Int, scale: Int): Boolean {
        when (mask) {
            0, LEFT_MOVE -> main.post { moveTo(maxOf(0, px) * scale, maxOf(0, py) * scale) }
            LEFT_DOWN -> main.post { press() }
            LEFT_UP -> main.post { release() }
            RIGHT_UP -> main.post { click(true) }
            MOUSE_TYPE_WHEEL -> if (py != 0) main.post { step(if (py > 0) UP else DOWN) }
            else -> return false
        }
        return true
    }

    fun touch(mask: Int, px: Int, py: Int, scale: Int) {
        when (mask) {
            TOUCH_PAN_START -> main.post {
                moveTo(maxOf(0, px) * scale, maxOf(0, py) * scale)
                press()
            }
            TOUCH_PAN_UPDATE -> main.post { moveTo(maxOf(0, x - px * scale), maxOf(0, y - py * scale)) }
            TOUCH_PAN_END -> main.post { release() }
        }
    }

    fun close() {
        main.post { remove() }
    }

    private fun press() {
        down = true
        dragged = false
        downAt = System.currentTimeMillis()
        fromX = x
        fromY = y
    }

    private fun release() {
        if (!down) return
        down = false
        if (!dragged) click(System.currentTimeMillis() - downAt >= HOLD_MS)
    }

    private fun moveTo(toX: Int, toY: Int) {
        x = toX
        y = toY
        show()
        if (!down) return
        val metrics = service.resources.displayMetrics
        val far = minOf(metrics.widthPixels, metrics.heightPixels) / 9
        // The page goes with the finger, so what comes next is on the other side.
        while (abs(x - fromX) >= far || abs(y - fromY) >= far) {
            dragged = true
            if (abs(x - fromX) > abs(y - fromY)) {
                step(if (x < fromX) RIGHT else LEFT)
                fromX += if (x < fromX) -far else far
            } else {
                step(if (y < fromY) DOWN else UP)
                fromY += if (y < fromY) -far else far
            }
        }
    }

    private fun step(action: Int) {
        service.performGlobalAction(action)
    }

    private fun click(long: Boolean) {
        val node = try {
            buttonAt(x, y)
        } catch (e: Exception) {
            Log.w(TAG, "no button: $e")
            null
        }
        if (node == null) return tap(x, y, if (long) HOLD_MS + 100 else 60)
        // The frame of the TV goes there too, so that the remote goes on from this place.
        val focused = node.isFocused || node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        val action = if (long) AccessibilityNodeInfo.ACTION_LONG_CLICK else AccessibilityNodeInfo.ACTION_CLICK
        if (node.performAction(action)) return
        if (focused && !long) {
            main.postDelayed({ step(AccessibilityService.GLOBAL_ACTION_DPAD_CENTER) }, 80)
        } else {
            tap(x, y, if (long) HOLD_MS + 100 else 60)
        }
    }

    /** The smallest thing at this place that can be pressed. */
    private fun buttonAt(px: Int, py: Int): AccessibilityNodeInfo? {
        val roots = service.windows.sortedByDescending { it.layer }
            .filter { w -> Rect().also { w.getBoundsInScreen(it) }.contains(px, py) }
            .mapNotNull { it.root }
            .filter { it.packageName != null }
            .ifEmpty { listOfNotNull(service.rootInActiveWindow) }
        for (root in roots) {
            var best: AccessibilityNodeInfo? = null
            var size = Long.MAX_VALUE
            var looked = 0
            val waiting = ArrayDeque<AccessibilityNodeInfo>()
            waiting.add(root)
            while (waiting.isNotEmpty() && looked++ < 3000) {
                val node = waiting.removeFirst()
                val at = Rect().also { node.getBoundsInScreen(it) }
                if (!node.isVisibleToUser) continue
                val area = at.width().toLong() * at.height()
                if (at.contains(px, py) && node.isEnabled && (node.isClickable || node.isFocusable) && area <= size) {
                    best = node
                    size = area
                }
                for (i in 0 until node.childCount) node.getChild(i)?.let { waiting.add(it) }
            }
            if (best != null) return best
        }
        return null
    }

    // ---- the pointer ----

    private fun show() {
        main.removeCallbacks(hide)
        main.postDelayed(hide, SHOWN_MS)
        val windows = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try {
            val there = arrow
            if (there == null) {
                val new = Arrow(service)
                windows.addView(new, place(new))
                arrow = new
            } else {
                windows.updateViewLayout(there, place(there))
            }
        } catch (e: Exception) {
            Log.w(TAG, "no pointer: $e")
        }
    }

    private fun place(view: Arrow) = WindowManager.LayoutParams(
        view.side, view.side, x, y, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        PixelFormat.TRANSLUCENT
    ).apply { gravity = Gravity.TOP or Gravity.LEFT }

    private fun remove() {
        main.removeCallbacks(hide)
        val view = arrow ?: return
        arrow = null
        try {
            (service.getSystemService(Context.WINDOW_SERVICE) as WindowManager).removeView(view)
        } catch (e: Exception) {
            Log.w(TAG, "pointer: $e")
        }
    }

    private class Arrow(context: Context) : View(context) {
        private val unit = resources.displayMetrics.density
        val side = (32 * unit).toInt()
        private val shape = Path().apply {
            moveTo(1f, 1f)
            for ((dx, dy) in listOf(0f to 24f, 6f to -6f, 4.5f to 9f, 3.8f to -1.8f, -4.5f to -8.7f, 8.2f to 0f)) rLineTo(dx, dy)
            close()
        }
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.BLACK
            style = Paint.Style.STROKE
            strokeWidth = 1.5f
        }

        override fun onDraw(canvas: Canvas) {
            canvas.scale(unit, unit)
            canvas.drawPath(shape, fill)
            canvas.drawPath(shape, line)
        }
    }

    private companion object {
        const val TAG = "TvPointer"
        const val HOLD_MS = 500L
        const val SHOWN_MS = 6000L
        const val UP = AccessibilityService.GLOBAL_ACTION_DPAD_UP
        const val DOWN = AccessibilityService.GLOBAL_ACTION_DPAD_DOWN
        const val LEFT = AccessibilityService.GLOBAL_ACTION_DPAD_LEFT
        const val RIGHT = AccessibilityService.GLOBAL_ACTION_DPAD_RIGHT
    }
}
