package com.carriez.flutter_hbb

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import java.io.File
import java.io.IOException

/** Puts a file straight into the Downloads folder of the device. No permission is needed for that. */
object Downloads {
    /** Where it is now. Null before Android 10, where the user has to choose a place. */
    fun save(context: Context, file: File): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val name = if (isTaken(file.name)) otherName(file.name) else file.name
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase())
        val about = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, type ?: "application/octet-stream")
            // Others see it once it is complete.
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val all = context.contentResolver
        val uri = all.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, about) ?: throw IOException("no place")
        try {
            val output = all.openOutputStream(uri) ?: throw IOException("no output")
            output.use { o -> file.inputStream().use { it.copyTo(o) } }
            all.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            all.delete(uri, null, null)
            throw e
        }
        // Not every Android tells an app about the files of others. Then the system found the name taken,
        // and put a number behind it.
        if (name == file.name && isNumbered(nameOf(context, uri), name)) {
            try {
                all.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, otherName(name)) }, null, null)
            } catch (e: Exception) {
                // The file is there, only with a number.
            }
        }
        return uri.toString()
    }

    /** Whether a file that was saved is still there. */
    fun has(context: Context, uri: String): Boolean = try {
        uri.isNotEmpty() && context.contentResolver.openFileDescriptor(Uri.parse(uri), "r")?.use { true } == true &&
            nameOf(context, Uri.parse(uri)) != null
    } catch (e: Exception) {
        false
    }

    private fun isTaken(name: String): Boolean =
        File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), name).exists()

    /** `a.txt` becomes `a - ByteConnect.txt`. */
    private fun otherName(name: String): String {
        val dot = name.lastIndexOf('.')
        return if (dot > 0) "${name.substring(0, dot)} - ByteConnect${name.substring(dot)}" else "$name - ByteConnect"
    }

    private fun isNumbered(now: String?, name: String): Boolean =
        now != null && now != name && Regex(""" \(\d+\)(?=\.[^.]*$|$)""").replace(now, "") == name

    /** Null when it is gone or in the bin. */
    private fun nameOf(context: Context, uri: Uri): String? =
        context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
}
