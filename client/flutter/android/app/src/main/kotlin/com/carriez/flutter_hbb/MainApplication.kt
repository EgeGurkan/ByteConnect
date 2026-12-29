package com.carriez.flutter_hbb

import android.app.Application
import android.util.Log
import ffi.FFI

class MainApplication : Application() {
    internal val documentStorage by lazy { DocumentStorage(this) }

    @androidx.annotation.Keep
    fun rustDocumentStorage(request: String): String = documentStorage.request(request)

    companion object {
        private const val TAG = "MainApplication"
    }

    override fun onCreate() {
        super.onCreate()
        Log.d(TAG, "App start")
        NoticeChannels.create(this)
        // Before anything asks for a setting: without the folder it would get the defaults, and they
        // would replace what the user had chosen. It is the folder that Flutter names later.
        FFI.setAppDir(getDir("flutter", MODE_PRIVATE).path)
        FFI.onAppStart(applicationContext)
        DeviceSpecs.look(this)
        NetworkMonitor.register(applicationContext)
        ScreenTurn.giveBack(this)
    }

    /** The language of the phone changed, for example. */
    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        NoticeChannels.create(this)
    }
}
