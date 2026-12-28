package app.watchparty.watch_party

import android.app.NotificationChannel
import android.app.NotificationManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private var networkChannel: EventChannel? = null
    private var networkChanges: NetworkChanges? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val connectivity = getSystemService(ConnectivityManager::class.java) ?: return
        networkChanges = NetworkChanges(connectivity)
        networkChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.watchparty/network_changes",
        ).also { it.setStreamHandler(networkChanges) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        networkChannel?.setStreamHandler(null)
        networkChanges?.onCancel(null)
        networkChannel = null
        networkChanges = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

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

/** Only signal a new default path. The room socket checks reachability itself. */
private class NetworkChanges(private val connectivity: ConnectivityManager) : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        val listener = object : ConnectivityManager.NetworkCallback() {
            private var initial = true

            override fun onAvailable(network: Network) {
                main.post {
                    if (callback !== this) return@post
                    if (!initial) events.success(null)
                    initial = false
                }
            }
        }
        try {
            connectivity.registerDefaultNetworkCallback(listener)
            callback = listener
        } catch (_: RuntimeException) {
            // Registration can fail at the system callback limit. Keep the normal watchdog.
            events.error("unavailable", "Path monitoring unavailable", null)
        }
    }

    override fun onCancel(arguments: Any?) {
        val listener = callback ?: return
        callback = null
        connectivity.unregisterNetworkCallback(listener)
    }
}
