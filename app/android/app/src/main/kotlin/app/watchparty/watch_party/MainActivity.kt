package app.watchparty.watch_party

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val shares = NetflixShareInbox()
    private var shareChannel: MethodChannel? = null
    private var networkChannel: EventChannel? = null
    private var networkChanges: NetworkChanges? = null
    private var mediaSync: MediaSync? = null
    private var voiceCall: VoiceCallBridge? = null
    private var roomChat: RoomChatBridge? = null
    private var diagnostics: DiagnosticsBridge? = null
    private var videoPicker: VideoPicker? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Flutter plugins can inspect the launch intent during super.onCreate.
        val result = receive(intent, cold = true, restored = savedInstanceState != null)
        if (result != ShareResult.PASS_THROUGH) setIntent(Intent(Intent.ACTION_MAIN))
        super.onCreate(savedInstanceState)
        createInviteChannel()
        showShareFeedback(result)
    }

    override fun onNewIntent(intent: Intent) {
        val result = receive(intent, cold = false, restored = false)
        if (result == ShareResult.PASS_THROUGH) {
            super.onNewIntent(intent)
            return
        }
        // Never forward share extras, even if a sender also supplied an invite URI.
        val clean = Intent(Intent.ACTION_MAIN)
        setIntent(clean)
        super.onNewIntent(clean)
        showShareFeedback(result)
        if (result == ShareResult.ACCEPTED) shareChannel?.invokeMethod("changed", null)
    }

    private fun receive(intent: Intent, cold: Boolean, restored: Boolean): ShareResult {
        // This activity is also exported for invites. Revalidate even explicit shares.
        val result = shares.receive(intent.readNetflixShare(restored), cold)
        // The activity framework can retain the original instance across recreation.
        if (result != ShareResult.PASS_THROUGH) {
            intent.replaceExtras(null as Bundle?)
            intent.clipData = null
            intent.setDataAndType(null, null)
        }
        return result
    }

    private fun showShareFeedback(result: ShareResult) {
        val message = when (result) {
            ShareResult.REJECTED -> getString(R.string.share_rejected)
            ShareResult.SIGNED_OUT -> getString(R.string.share_signed_out)
            else -> return
        }
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }

    @Deprecated("FlutterActivity still reports results this way")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (videoPicker?.onResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.watchparty/netflix_share",
        )
        shareChannel = channel
        channel.setMethodCallHandler { call, result ->
            val token = call.arguments as? String
            when (call.method) {
                "setScope" -> {
                    val signedOut = shares.setScope(token)
                    result.success(null)
                    if (signedOut) showShareFeedback(ShareResult.SIGNED_OUT)
                }
                "take" -> result.success(shares.take(token))
                else -> result.notImplemented()
            }
        }

        voiceCall = VoiceCallBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        roomChat = RoomChatBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        diagnostics = DiagnosticsBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        videoPicker = VideoPicker(this, flutterEngine.dartExecutor.binaryMessenger)
        // TV mode's clock stays readable while the title runs. The flag belongs to
        // this window, so Android ignores it in the background and drops it on exit.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.watchparty/keep_awake",
        ).setMethodCallHandler { call, result ->
            val on = call.arguments as? Boolean
            if (call.method != "set" || on == null) {
                result.notImplemented()
            } else {
                val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                if (on) window.addFlags(flag) else window.clearFlags(flag)
                result.success(null)
            }
        }

        getSystemService(ConnectivityManager::class.java)?.let { connectivity ->
            networkChanges = NetworkChanges(connectivity)
            networkChannel = EventChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                "app.watchparty/network_changes",
            ).also { it.setStreamHandler(networkChanges) }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            mediaSync = MediaSync(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        shareChannel?.setMethodCallHandler(null)
        shareChannel = null
        shares.setScope(null)
        voiceCall?.dispose()
        voiceCall = null
        roomChat?.dispose()
        roomChat = null
        diagnostics?.dispose()
        diagnostics = null
        videoPicker?.dispose()
        videoPicker = null
        networkChannel?.setStreamHandler(null)
        networkChanges?.onCancel(null)
        networkChannel = null
        networkChanges = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) mediaSync?.dispose()
        mediaSync = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /**
     * The channel party invite pushes use (server/src/fcm.ts ANDROID_CHANNEL_ID,
     * and the default channel in AndroidManifest.xml). Creating it again is a no-op.
     */
    private fun createInviteChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            INVITE_CHANNEL_ID,
            getString(R.string.invites_channel),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = getString(R.string.invites_channel_about)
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
