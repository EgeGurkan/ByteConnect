package com.carriez.flutter_hbb

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.widget.Toast
import java.io.File

/** Installs a newer version of this app over itself. The file was compared with the signed release before. */
object AppUpdate {
    private const val PREF_STARTED = "update-started"
    private const val PREF_DOWNLOADED_PATH = "update-downloaded-path"

    fun mayInstall(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || context.packageManager.canRequestPackageInstalls()

    /** The page on which the user allows this app to install its updates. Android asks for it once. */
    fun askToInstall(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        context.startActivity(
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }

    /** False when the installer of Android was opened, which does not say how it ended. */
    fun install(context: Context, downloaded: File): Boolean {
        val file = File(context.cacheDir, "update/ByteConnect.apk")
        file.parentFile?.mkdirs()
        if (downloaded.canonicalFile != file.canonicalFile) {
            downloaded.copyTo(file, overwrite = true)
        }
        // Keep the verified downloaded file intact until the package is actually replaced,
        // so tapping Update again after declining never re-downloads the same APK.
        setDownloadedPath(context, downloaded.absolutePath)
        // Xiaomi MIUI/HyperOS phones reject silent PackageInstaller sessions unless opened via their
        // own installer. Google Android TV boxes (FEATURE_LEANBACK) use stock Google PackageInstaller
        // and support silent self-updates on Android 12+.
        val isTv = context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        if (!isTv && Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true)) {
            openInstaller(context, file)
            return false
        }
        installQuietly(context, file)
        return true
    }

    /** The installer of Android with its usual question. */
    fun openInstaller(context: Context, file: File = File(context.cacheDir, "update/ByteConnect.apk")) {
        val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.update", file)
        setStarted(context, true)
        context.startActivity(
            Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TASK
                )
        )
    }

    private fun installQuietly(context: Context, file: File) {
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(file.length())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // An app may replace itself without a question. Where Android still wants one, it says so below.
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val installer = context.packageManager.packageInstaller
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                session.openWrite("app", 0, file.length()).use { output ->
                    file.inputStream().use { it.copyTo(output) }
                    session.fsync(output)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                val answer = Intent(context, AppUpdateReceiver::class.java)
                setStarted(context, true)
                session.commit(PendingIntent.getBroadcast(context, id, answer, flags).intentSender)
            }
        } catch (e: Exception) {
            setStarted(context, false)
            runCatching { installer.abandonSession(id) }
            throw e
        }
    }

    fun setStarted(context: Context, started: Boolean) {
        context.getSharedPreferences(KEY_SHARED_PREFERENCES, Context.MODE_PRIVATE)
            .edit().putBoolean(PREF_STARTED, started).commit()
    }

    fun wasStarted(context: Context): Boolean =
        context.getSharedPreferences(KEY_SHARED_PREFERENCES, Context.MODE_PRIVATE).getBoolean(PREF_STARTED, false)

    fun setDownloadedPath(context: Context, path: String) {
        context.getSharedPreferences(KEY_SHARED_PREFERENCES, Context.MODE_PRIVATE)
            .edit().putString(PREF_DOWNLOADED_PATH, path).commit()
    }

    fun clearDownloadedFile(context: Context) {
        val prefs = context.getSharedPreferences(KEY_SHARED_PREFERENCES, Context.MODE_PRIVATE)
        val path = prefs.getString(PREF_DOWNLOADED_PATH, null)
        if (!path.isNullOrEmpty()) {
            // The folder has nothing but updates, and every version has a name of its own.
            val folder = File(path).parentFile
            runCatching { if (folder?.name == "update") folder.deleteRecursively() else File(path).delete() }
            prefs.edit().remove(PREF_DOWNLOADED_PATH).commit()
        }
    }

    val NOTICE = "update".hashCode()

    /** It asks to open the app, and that is open now. Every screen that was shared made it pop up again. */
    fun clearNotice(context: Context) =
        (context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager).cancel(NOTICE)
}

class AppUpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            LanVpnService.startAtBoot(context)
            startBackgroundServiceIfEnabled(context)
            AppUpdate.clearDownloadedFile(context)
            File(context.cacheDir, "update").deleteRecursively()
            // What the small ByteConnect.apk (setup/) fetched, which was here before.
            File(context.cacheDir, "setup").deleteRecursively()
            if (!AppUpdate.wasStarted(context)) return
            AppUpdate.setStarted(context, false)
            openAgain(context)
            return
        }
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val question = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                runCatching { context.startActivity(question.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                    .onFailure { Log.e("AppUpdate", "question: $it") }
            }
            PackageInstaller.STATUS_SUCCESS -> {}
            else -> {
                AppUpdate.setStarted(context, false)
                MainActivity.flutterMethodChannel?.invokeMethod("on_update_install_ended", null)
                val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE).orEmpty()
                // A maker that forbids it, as Xiaomi does. The user saying no has another text.
                if (message.contains("Permission denied") && runCatching { AppUpdate.openInstaller(context) }.isSuccess) return
                Log.e("AppUpdate", "status $status: ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
                if (status != PackageInstaller.STATUS_FAILURE_ABORTED) {
                    Toast.makeText(context, R.string.update_failed, Toast.LENGTH_LONG).show()
                }
            }
        }
    }

    /** Android ends the app to replace it. Only an app that may draw over others can open itself again. */
    private fun openAgain(context: Context) {
        val open = Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || Settings.canDrawOverlays(context)) {
            runCatching { context.startActivity(open) }
            return
        }
        // The user was faster.
        if (MainActivity.flutterMethodChannel != null) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
        manager.notify(AppUpdate.NOTICE, androidx.core.app.NotificationCompat.Builder(context, NoticeChannels.UPDATE)
            .setSmallIcon(R.mipmap.ic_stat_logo)
            .setContentTitle("Byte Connect")
            .setContentText(context.getString(R.string.update_done))
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(context, 8, open, PendingIntent.FLAG_IMMUTABLE))
            .build())
    }
}

/** A name of its own: plugins bring providers of the same class. */
class AppUpdateProvider : androidx.core.content.FileProvider()
