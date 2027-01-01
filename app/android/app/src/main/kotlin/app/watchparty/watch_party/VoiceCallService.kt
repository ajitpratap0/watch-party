package app.watchparty.watch_party

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the microphone and the room connection alive while the viewer watches
 * in another app. Android silences background capture without it. WebRTC stays
 * in Flutter; this service only holds the process and shows the notification.
 */
class VoiceCallService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_MUTE, ACTION_LEAVE -> {
                val bridge = bridge
                if (bridge == null) stopSelf() else bridge.send(intent.action!!)
            }
            else -> startInForeground(notice)
        }
        // The call lives in the Flutter engine. A restarted process has none.
        return START_NOT_STICKY
    }

    private fun startInForeground(notice: VoiceNotice) {
        try {
            val notification = notification(notice)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            current = this
        } catch (e: RuntimeException) {
            // Refused if the viewer left before this ran, or without microphone
            // access. Voice continues in the foreground; resuming tries again.
            Log.w("VoiceCallService", "not started (${e.javaClass.simpleName})")
            // A refused restart leaves the running service as it was.
            if (current !== this) stopSelf()
        }
    }

    /** Android asks for a plain notify when only the text changes. */
    private fun update(notice: VoiceNotice) {
        getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification(notice))
    }

    private fun notification(notice: VoiceNotice): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, getString(R.string.voice_channel), NotificationManager.IMPORTANCE_LOW).apply {
                    description = getString(R.string.voice_channel_about)
                    setShowBadge(false)
                },
            )
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_voice)
            .setColor(getColor(R.color.yapcorn_mine))
            .setContentTitle(notice.title.ifEmpty { getString(R.string.voice_channel) })
            .setContentText(notice.text)
            .setContentIntent(open)
            .setCategory(Notification.CATEGORY_CALL)
            // Android otherwise folds chat and voice together, which hides Reply.
            .setGroup(CHANNEL_ID)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            // Holds no names, room code or chat.
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(action(if (notice.muted) getString(R.string.voice_unmute) else getString(R.string.voice_mute), ACTION_MUTE))
            .addAction(action(getString(R.string.voice_leave), ACTION_LEAVE))
            .build()
    }

    private fun action(label: String, name: String): Notification.Action {
        val intent = Intent(this, VoiceCallService::class.java).setAction(name)
        val pending = PendingIntent.getService(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        return Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_stat_voice), label, pending)
            .build()
    }

    /**
     * Swiping the app away ends its engine, so the call has ended too. A closed
     * chat bubble is also a removed task, and must leave the call running.
     */
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (rootIntent?.component?.className == MainActivity::class.java.name) stopSelf()
    }

    override fun onDestroy() {
        if (current === this) current = null
        super.onDestroy()
    }

    companion object {
        const val ACTION_MUTE = "toggleMute"
        const val ACTION_LEAVE = "leave"
        private const val CHANNEL_ID = "voice_call"
        private const val NOTIFICATION_ID = 4201

        // Service and engine share the main thread of one process.
        private var current: VoiceCallService? = null
        private var bridge: VoiceCallBridge? = null

        // Read when the service runs, so a queued start can't show an old mute.
        private var notice = VoiceNotice("", "", false)

        fun attach(value: VoiceCallBridge) {
            bridge = value
        }

        fun detach(value: VoiceCallBridge) {
            if (bridge === value) bridge = null
        }

        /**
         * [restart] asks again from the foreground. Android 11 to 13 decide at
         * each start whether a running service may use the microphone.
         */
        fun show(context: Context, value: VoiceNotice, restart: Boolean): Boolean {
            notice = value
            current?.update(value)
            if (!needsStart(running = current != null, restart)) return true
            return try {
                // Not startForegroundService: a quick leave would then crash the
                // app, and microphone services must start from the foreground anyway.
                context.startService(Intent(context, VoiceCallService::class.java)) != null
            } catch (_: IllegalStateException) {
                current != null
            }
        }

        internal fun needsStart(running: Boolean, restart: Boolean) = restart || !running

        fun stop(context: Context) {
            context.stopService(Intent(context, VoiceCallService::class.java))
        }
    }
}

data class VoiceNotice(val title: String, val text: String, val muted: Boolean)

/** Connects one Flutter engine to [VoiceCallService]. */
class VoiceCallBridge(private val context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "app.watchparty/voice_call")
    private var inCallMode = false
    private var silence: AudioTrack? = null

    init {
        channel.setMethodCallHandler(this)
        VoiceCallService.attach(this)
    }

    fun send(action: String) = channel.invokeMethod(action, null)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> result.success(
                VoiceCallService.show(
                    context,
                    VoiceNotice(
                        call.argument<String>("title").orEmpty(),
                        call.argument<String>("text").orEmpty(),
                        call.argument<Boolean>("muted") == true,
                    ),
                    restart = call.argument<Boolean>("restart") == true,
                ),
            )
            "stop" -> {
                VoiceCallService.stop(context)
                result.success(null)
            }
            "callMode" -> {
                setCallMode(call.arguments == true)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Tells Android a call is on, without asking for audio focus, which would
     * pause the film. Android itself ends it if this process dies.
     */
    private fun setCallMode(on: Boolean) {
        if (!on && !inCallMode) return
        inCallMode = on
        context.getSystemService(AudioManager::class.java)?.mode =
            if (on) AudioManager.MODE_IN_COMMUNICATION else AudioManager.MODE_NORMAL
        silence?.release()
        silence = if (on) playSilence() else null
    }

    /**
     * Android 12 and newer end call mode after six seconds without call audio.
     * WebRTC releases the microphone on mute and plays nothing until a friend
     * joins voice, so a muted viewer on their own needs this.
     */
    private fun playSilence(): AudioTrack? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        // One second of mono 16-bit zeros, looped by the system.
        val rate = 8000
        var track: AudioTrack? = null
        return try {
            track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(rate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(rate * 2)
                .build()
            track.write(ByteArray(rate * 2), 0, rate * 2)
            track.setLoopPoints(0, rate, -1)
            track.play()
            track
        } catch (e: RuntimeException) {
            // Voice still works; call mode can then end while muted.
            Log.w("VoiceCallService", "no silent call audio (${e.javaClass.simpleName})")
            track?.release()
            null
        }
    }

    /** The engine owns the call, so its end also ends the service. */
    fun dispose() {
        channel.setMethodCallHandler(null)
        // WebRTC restores the mode it saved as the engine ends; go after it.
        Handler(Looper.getMainLooper()).post { setCallMode(false) }
        VoiceCallService.detach(this)
        VoiceCallService.stop(context)
    }
}
