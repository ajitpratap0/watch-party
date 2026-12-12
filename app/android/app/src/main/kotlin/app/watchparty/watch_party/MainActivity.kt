package app.watchparty.watch_party

import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createInviteChannel()
    }

    /**
     * The channel party invite pushes use (server/src/fcm.ts ANDROID_CHANNEL_ID,
     * and the default channel in AndroidManifest.xml). Creating it again is a no-op.
     */
    private fun createInviteChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            INVITE_CHANNEL_ID,
            "Party invites",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "When friends invite you to a watch party"
        }
        getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
    }

    companion object {
        const val INVITE_CHANNEL_ID = "party_invites"
    }
}
