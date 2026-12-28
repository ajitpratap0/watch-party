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
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var dictationChannel: MethodChannel? = null
    private var dictation: MethodChannel.MethodCallHandler? = null
    private var translationChannel: MethodChannel? = null
    private var translation: MethodChannel.MethodCallHandler? = null
    private val shares = NetflixShareInbox()
    private var shareChannel: MethodChannel? = null
    private var networkChannel: EventChannel? = null
    private var networkChanges: NetworkChanges? = null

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
        val result = shares.receive(
            action = intent.action,
            type = intent.type,
            flags = intent.flags,
            restored = restored,
            hasData = intent.data != null,
            cold = cold,
        ) {
            val clip = intent.clipData
            val item = clip?.takeIf { it.itemCount == 1 }?.getItemAt(0)
            plainShareText(
                text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT),
                hasAttachment = intent.hasExtra(Intent.EXTRA_STREAM) ||
                    intent.hasExtra(Intent.EXTRA_HTML_TEXT) || item?.uri != null ||
                    item?.intent != null || item?.htmlText != null,
                clipCount = clip?.itemCount,
                clipText = item?.text,
            )
        }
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
            ShareResult.REJECTED -> "Share one Netflix title link."
            ShareResult.SIGNED_OUT -> "Sign in to SyncRoom and share the title again."
            else -> return
        }
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        dictationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "syncroom/dictation",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                try {
                    val bridge = dictation ?: Class.forName("app.watchparty.watch_party.LocalDictation")
                        .getConstructor(MainActivity::class.java).newInstance(this) as MethodChannel.MethodCallHandler
                    dictation = bridge
                    bridge.onMethodCall(call, result)
                } catch (_: ReflectiveOperationException) {
                    result.notImplemented()
                }
            }
        }
        // The implementation exists only in the opt-in debug source set.
        // Resolve it lazily on the first explicit user request.
        translationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.watchparty/translation",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                try {
                    val bridge = translation ?: Class.forName("app.watchparty.watch_party.LocalTranslation")
                        .getConstructor(MainActivity::class.java).newInstance(this) as MethodChannel.MethodCallHandler
                    translation = bridge
                    bridge.onMethodCall(call, result)
                } catch (_: ReflectiveOperationException) {
                    result.notImplemented()
                }
            }
        }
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

        getSystemService(ConnectivityManager::class.java)?.let { connectivity ->
            networkChanges = NetworkChanges(connectivity)
            networkChannel = EventChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                "app.watchparty/network_changes",
            ).also { it.setStreamHandler(networkChanges) }
        }
    }

    override fun onPause() {
        (dictation as? java.io.Closeable)?.close()
        super.onPause()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        dictationChannel?.setMethodCallHandler(null)
        (dictation as? java.io.Closeable)?.close()
        dictationChannel = null
        dictation = null
        translationChannel?.setMethodCallHandler(null)
        (translation as? java.io.Closeable)?.close()
        translationChannel = null
        translation = null
        shareChannel?.setMethodCallHandler(null)
        shareChannel = null
        shares.setScope(null)
        networkChannel?.setStreamHandler(null)
        networkChanges?.onCancel(null)
        networkChannel = null
        networkChanges = null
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
