package com.carriez.flutter_hbb

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.os.Build

/**
 * The kinds of notifications as Android lists them in the settings of the app, where each one can be turned
 * off. Their ids never change: what the user chose for them belongs to the id.
 */
object NoticeChannels {
    const val CONNECTIONS = "ByteConnect"
    const val BACKGROUND = "ByteConnectBackground"
    const val SESSION = "ByteConnectSession"
    const val MESSAGES = "messages"
    const val UPDATE = "update"

    /** At every start of the app, which also gives them the names in the language of the phone. */
    fun create(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        fun channel(id: String, name: Int, about: Int, importance: Int) =
            NotificationChannel(id, context.getString(name), importance).apply {
                description = context.getString(about)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            }
        manager.createNotificationChannels(
            listOf(
                channel(
                    CONNECTIONS, R.string.notices_connections, R.string.notices_connections_about,
                    NotificationManager.IMPORTANCE_HIGH
                ),
                channel(
                    MESSAGES, R.string.notices_messages, R.string.notices_messages_about,
                    NotificationManager.IMPORTANCE_HIGH
                ),
                channel(
                    BACKGROUND, R.string.notices_background, R.string.notices_background_about,
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                },
                channel(
                    SESSION, R.string.notices_session, R.string.notices_session_about,
                    NotificationManager.IMPORTANCE_LOW
                ),
                channel(
                    UPDATE, R.string.notices_update, R.string.notices_update_about,
                    NotificationManager.IMPORTANCE_DEFAULT
                ),
            )
        )
    }
}
