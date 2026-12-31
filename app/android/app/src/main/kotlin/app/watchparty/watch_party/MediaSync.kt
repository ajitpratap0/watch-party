package app.watchparty.watch_party

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.service.notification.NotificationListenerService
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android shares media sessions only with an app that has notification access.
 * This service is what the viewer switches on. It overrides no callback, and
 * its manifest entry asks Android to send it no notifications.
 */
class MediaAccessService : NotificationListenerService()

/** The "Jump to the room" button on the drift notification. */
class MediaSyncReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        MediaSync.active?.jumpRequested()
    }
}

/**
 * Lets the room follow, pause and play one streaming app on this phone. Dart
 * decides what to do; this class only looks and acts when told to.
 */
@RequiresApi(Build.VERSION_CODES.O_MR1)
class MediaSync(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private val component = ComponentName(context, MediaAccessService::class.java)
    private val sessions = context.getSystemService(MediaSessionManager::class.java)
    private val notifications = context.getSystemService(NotificationManager::class.java)
    private val methods = MethodChannel(messenger, "app.watchparty/media_sync")
    private val changes = EventChannel(messenger, "app.watchparty/media_sync_changes")

    private var target: String? = null
    private var events: EventChannel.EventSink? = null
    private val followed = mutableMapOf<MediaController, MediaController.Callback>()
    private val sessionListener =
        MediaSessionManager.OnActiveSessionsChangedListener { follow(it.orEmpty()) }

    init {
        methods.setMethodCallHandler(this)
        changes.setStreamHandler(this)
        active = this
    }

    fun dispose() {
        methods.setMethodCallHandler(null)
        changes.setStreamHandler(null)
        onCancel(null)
        if (active === this) active = null
    }

    fun jumpRequested() {
        events?.success(mapOf("jump" to true))
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasAccess" -> result.success(hasAccess())
            "openSettings" -> result.success(openSettings())
            "play" -> result.success(command { it.play() })
            "pause" -> result.success(command { it.pause() })
            "seek" -> {
                val seconds = (call.arguments as? Number)?.toDouble()
                result.success(
                    seconds != null && seconds >= 0 &&
                        command { it.seekTo((seconds * 1000).toLong()) },
                )
            }
            "warn" -> {
                warn(call.argument("text"), call.argument<Boolean>("canJump") == true)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        onCancel(null)
        val packageName = (arguments as? String)?.takeIf { it in SYNCED_PACKAGES }
            ?: return sink.error("unsupported", "This app can't be followed", null)
        val manager = sessions
        if (manager == null || !hasAccess()) {
            return sink.error("no_access", "Notification access is off", null)
        }
        target = packageName
        events = sink
        // Access works at once, but Android can leave a newly allowed service
        // unbound. Being bound helps keep the room running behind Netflix.
        NotificationListenerService.requestRebind(component)
        try {
            manager.addOnActiveSessionsChangedListener(sessionListener, component, main)
            follow(manager.getActiveSessions(component))
        } catch (_: SecurityException) {
            // The viewer can switch access off between the check and the call.
            onCancel(null)
            sink.error("no_access", "Notification access is off", null)
        }
    }

    override fun onCancel(arguments: Any?) {
        sessions?.removeOnActiveSessionsChangedListener(sessionListener)
        followed.forEach { (controller, callback) -> controller.unregisterCallback(callback) }
        followed.clear()
        warn(null, false)
        target = null
        events = null
    }

    private fun hasAccess() = notifications?.isNotificationListenerAccessGranted(component) == true

    private fun openSettings(): Boolean {
        val intents = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                add(
                    Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                        Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                        component.flattenToString(),
                    ),
                )
            }
            add(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        }
        return intents.any {
            try {
                context.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                true
            } catch (_: ActivityNotFoundException) {
                false
            } catch (_: SecurityException) {
                false
            }
        }
    }

    private fun follow(controllers: List<MediaController>) {
        followed.forEach { (controller, callback) -> controller.unregisterCallback(callback) }
        followed.clear()
        for (controller in controllers) {
            if (controller.packageName != target) continue
            val callback = object : MediaController.Callback() {
                override fun onPlaybackStateChanged(state: PlaybackState?) = report()
                override fun onSessionDestroyed() {
                    followed.remove(controller)?.let(controller::unregisterCallback)
                    report()
                }
            }
            controller.registerCallback(callback, main)
            followed[controller] = callback
        }
        report()
    }

    private fun current(): Pair<MediaController, MediaReading>? =
        pickSession(followed.keys.mapNotNull { c -> c.reading()?.let { c to it } })

    private fun report() {
        val reading = current()?.second
        events?.success(
            reading?.toMap(SystemClock.elapsedRealtime(), System.currentTimeMillis())
                ?: mapOf("state" to "none"),
        )
    }

    private fun command(act: (MediaController.TransportControls) -> Unit): Boolean {
        val controller = current()?.first ?: return false
        act(controller.transportControls)
        return true
    }

    private fun MediaController.reading(): MediaReading? {
        val playback = playbackState ?: return null
        return MediaReading(
            packageName = packageName,
            state = playback.state,
            position = playback.position,
            updatedAt = playback.lastPositionUpdateTime,
            speed = playback.playbackSpeed,
            actions = playback.actions,
        )
    }

    /** Shown over the streaming app. A null [text] takes the warning away. */
    private fun warn(text: String?, canJump: Boolean) {
        val manager = notifications ?: return
        if (text == null) return manager.cancel(WARNING_ID)
        manager.createNotificationChannel(
            // High so it appears over the film with its button; silent so it
            // never talks over it.
            NotificationChannel(CHANNEL, context.getString(R.string.sync_channel), NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(null, null)
                enableVibration(false)
                description = context.getString(R.string.sync_channel_about)
            },
        )
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setColor(context.getColor(R.color.yapcorn_mine))
            .setContentTitle(text)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
        if (open != null) {
            builder.setContentIntent(PendingIntent.getActivity(context, 0, open, flags))
        }
        if (canJump) {
            val jump = PendingIntent.getBroadcast(
                context, 0, Intent(context, MediaSyncReceiver::class.java), flags,
            )
            builder.addAction(Notification.Action.Builder(null, context.getString(R.string.sync_jump), jump).build())
        }
        manager.notify(WARNING_ID, builder.build())
    }

    companion object {
        private const val CHANNEL = "out_of_sync"
        private const val WARNING_ID = 4101

        /** The receiver's way back to the running room, if there is one. */
        var active: MediaSync? = null
            private set
    }
}
