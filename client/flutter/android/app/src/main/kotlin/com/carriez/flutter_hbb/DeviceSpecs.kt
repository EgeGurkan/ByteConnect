package com.carriez.flutter_hbb

import android.app.ActivityManager
import android.content.Context
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.GLES20
import android.os.Build
import android.util.Log
import ffi.FFI
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.concurrent.thread

/**
 * What this device is made of, for the "Info" window of the devices that it knows (`specs.rs`). Looked up
 * once when the app starts. Android tells neither the speed nor the latency of the memory.
 */
object DeviceSpecs {
    fun look(context: Context) {
        thread(name = "specs") {
            try {
                FFI.setDeviceSpecs(scan(context).toString())
            } catch (e: Throwable) {
                Log.e("DeviceSpecs", "$e")
            }
        }
    }

    private fun scan(context: Context): JSONObject {
        val cpus = File("/sys/devices/system/cpu").list { _, n -> Regex("cpu\\d+").matches(n) }
        val count = maxOf(cpus?.size ?: 0, Runtime.getRuntime().availableProcessors())
        val fastest = (0 until count).maxOfOrNull { i ->
            try {
                File("/sys/devices/system/cpu/cpu$i/cpufreq/cpuinfo_max_freq").readText().trim().toLong()
            } catch (e: Exception) {
                0L
            }
        } ?: 0L
        val gpus = JSONArray()
        graphics()?.let { gpus.put(JSONObject().put("name", it).put("shared", true)) }
        return JSONObject()
            .put("os", "Android ${Build.VERSION.RELEASE}")
            .put("build", Build.DISPLAY)
            .put("cpu", JSONObject().put("name", processor()).put("cores", count).put("threads", count)
                .put("mhz", fastest / 1000))
            .put("gpus", gpus)
            .put("ram", JSONObject().put("bytes", memory(context)))
    }

    private fun processor(): String {
        if (Build.VERSION.SDK_INT >= 31) {
            val (maker, model) = Build.SOC_MANUFACTURER to Build.SOC_MODEL
            if (model != Build.UNKNOWN) {
                val brand = when (maker.lowercase()) {
                    Build.UNKNOWN -> ""
                    "qti", "qualcomm" -> "Qualcomm"
                    "mtk", "mediatek" -> "MediaTek"
                    else -> maker
                }
                val name = SOLD_AS[model.uppercase()]?.let { "$it ($model)" } ?: model
                return "$brand $name".trim()
            }
        }
        // Older versions of Android: what the kernel says, or the name of the board.
        val line = try {
            File("/proc/cpuinfo").readLines().firstOrNull { it.startsWith("Hardware") }
        } catch (e: Exception) {
            null
        }
        return line?.substringAfter(':')?.trim()?.ifEmpty { null } ?: Build.HARDWARE
    }

    /** With what the shops write. Android itself counts only what the kernel left over. */
    private fun memory(context: Context): Long {
        val info = ActivityManager.MemoryInfo()
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(info)
        // The makers count 16 GB as 16 000 000 000 bytes.
        val told = if (Build.VERSION.SDK_INT >= 34) maxOf(info.advertisedMem, info.totalMem) else info.totalMem
        val halves = longArrayOf(1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 36, 48, 64)
        return halves.map { it shl 29 }.firstOrNull { it >= told } ?: told
    }

    /** Only a drawing surface knows the name of the graphics chip. This one is never shown. */
    private fun graphics(): String? {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) return null
        val configs = arrayOfNulls<EGLConfig>(1)
        val found = IntArray(1)
        EGL14.eglChooseConfig(display, intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_NONE), 0, configs, 0, 1, found, 0)
        val config = configs[0] ?: return null
        val context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE), 0)
        val surface = EGL14.eglCreatePbufferSurface(display, config,
            intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        try {
            if (!EGL14.eglMakeCurrent(display, surface, surface, context)) return null
            val chip = GLES20.glGetString(GLES20.GL_RENDERER)?.replace("(TM)", "")?.replace(Regex("\\s+"), " ")?.trim()
            val maker = GLES20.glGetString(GLES20.GL_VENDOR)?.trim().orEmpty()
            if (chip.isNullOrEmpty()) return null
            return if (maker.isEmpty() || chip.startsWith(maker, ignoreCase = true)) chip else "$maker $chip"
        } finally {
            // The display stays: Flutter draws on the same one.
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, surface)
            EGL14.eglDestroyContext(display, context)
            EGL14.eglReleaseThread()
        }
    }

    /** What the makers call these outside of the data sheet. Others show their model number. */
    private val SOLD_AS = mapOf(
        "SM8350" to "Snapdragon 888", "SM8450" to "Snapdragon 8 Gen 1", "SM8475" to "Snapdragon 8+ Gen 1",
        "SM8550" to "Snapdragon 8 Gen 2", "SM8650" to "Snapdragon 8 Gen 3", "SM8750" to "Snapdragon 8 Elite",
        "SM8850" to "Snapdragon 8 Elite Gen 5",
    )
}
