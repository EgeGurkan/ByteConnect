package com.carriez.flutter_hbb

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import java.io.File
import java.io.IOException

/** Puts a file straight into the Downloads folder of the device. No permission is needed for that. */
object Downloads {
    /** False before Android 10, where the user has to choose a place. A name that is taken gets a number. */
    fun save(context: Context, file: File): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase())
        val about = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.MIME_TYPE, type ?: "application/octet-stream")
            // Others see it once it is complete.
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val all = context.contentResolver
        val uri = all.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, about) ?: return false
        try {
            val output = all.openOutputStream(uri) ?: throw IOException("no output")
            output.use { o -> file.inputStream().use { it.copyTo(o) } }
            all.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            all.delete(uri, null, null)
            throw e
        }
        return true
    }
}
