// ffi.kt

package ffi

import android.content.Context
import android.util.Log
import java.nio.ByteBuffer

import com.carriez.flutter_hbb.RdClipboardManager

object FFI {
    init {
        System.loadLibrary("rustdesk")
        // The connections between the devices. The library asks Android about the network as soon as
        // it is loaded, so this has to be after the start of the application.
        try {
            System.loadLibrary("bytelink")
        } catch (e: Throwable) {
            Log.e("FFI", "bytelink: $e")
        }
    }

    external fun init(ctx: Context)
    external fun setAppDir(dir: String)
    external fun setDeviceSpecs(specs: String)
    external fun onAppStart(ctx: Context)
    external fun setClipboardManager(clipboardManager: RdClipboardManager)
    external fun startServer(app_dir: String, home_dir: String, custom_client_config: String)
    external fun startService()
    external fun onNetworkChanged()
    external fun onHeartbeat()
    external fun lanInit(app_dir: String)
    external fun lanSettings(): String
    external fun onVideoFrameUpdate(buf: ByteBuffer)
    external fun onAudioFrameUpdate(buf: ByteBuffer)
    external fun translateLocale(localeName: String, input: String): String
    external fun refreshScreen()
    external fun closeAllSessions()
    external fun setFrameRawEnable(name: String, value: Boolean)
    external fun setCodecInfo(info: String)
    external fun getLocalOption(key: String): String
    external fun getBuildinOption(key: String): String
    external fun onClipboardUpdate(clips: ByteBuffer)
    external fun isServiceClipboardEnabled(): Boolean
    external fun setDocumentLogsEnabled(enabled: Boolean)
    external fun setInputServiceOpen(open: Boolean)
}
