package app.watchparty.synctrial

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Intent
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.util.Log

enum class Command { READ, PAUSE, PLAY, JUMP }

/**
 * Android gives media sessions only to an enabled notification listener. The
 * trial never overrides a notification callback, so it reads no notifications.
 */
class TrialListener : NotificationListenerService() {
    private val main = Handler(Looper.getMainLooper())

    override fun onListenerConnected() {
        connected = this
        showControls()
        note("Notification access is on")
    }

    override fun onListenerDisconnected() = disconnect()

    override fun onDestroy() {
        disconnect()
        super.onDestroy()
    }

    private fun disconnect() {
        main.removeCallbacksAndMessages(null)
        if (connected === this) connected = null
    }

    fun current(): Pair<MediaController, Reading>? {
        val manager = getSystemService(MediaSessionManager::class.java) ?: return null
        val sessions = manager.getActiveSessions(ComponentName(this, TrialListener::class.java))
        return pickSession(sessions.mapNotNull { c -> c.read()?.let { c to it } })
    }

    /** Send one command, then look again while the app reacts. */
    fun run(command: Command, delta: Long = 0) {
        val (controller, before) = current() ?: return note("No streaming app is playing or paused")
        val sentAt = SystemClock.elapsedRealtime()
        note("before ${describe(before, sentAt)}")
        var target: Long? = null
        when (command) {
            Command.READ -> return
            Command.PAUSE -> controller.transportControls.pause()
            Command.PLAY -> controller.transportControls.play()
            Command.JUMP -> {
                target = jumpTarget(before, sentAt, delta)
                    ?: return note("${before.target.label} shares no position, so it can't jump")
                if (!before.canSeek) return note("${before.target.label} is not accepting jumps right now")
                controller.transportControls.seekTo(target)
            }
        }
        note("sent ${command.name.lowercase()}${target?.let { " to ${clock(it)}" }.orEmpty()}")
        for (delay in longArrayOf(500, 2_000, 5_000)) {
            main.postDelayed({
                val now = SystemClock.elapsedRealtime()
                // Stay on the same session, even if another app starts meanwhile.
                val after = controller.read()
                val error = if (after != null && target != null) jumpError(after, target, sentAt, now) else null
                note("+${delay}ms ${after?.let { describe(it, now) } ?: "session gone"}" +
                    error?.let { " off_by_ms=$it" }.orEmpty())
            }, delay)
        }
    }

    private fun MediaController.read(): Reading? {
        val target = Target.of(packageName) ?: return null
        val playback = playbackState ?: return null
        val data = metadata
        return Reading(
            target = target,
            state = playback.state,
            position = playback.position,
            updatedAt = playback.lastPositionUpdateTime,
            speed = playback.playbackSpeed,
            actions = playback.actions,
            duration = data?.getLong(MediaMetadata.METADATA_KEY_DURATION)?.takeIf { it > 0 },
            hasTitle = !data?.description?.title.isNullOrEmpty(),
        )
    }

    /** Buttons that work while the streaming app stays on screen. */
    private fun showControls() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Trial controls", NotificationManager.IMPORTANCE_LOW),
        )
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("Sync trial")
            .setContentText("Play something, then use these buttons")
            .addAction(action("Pause", Command.PAUSE))
            .addAction(action("Play", Command.PLAY))
            .addAction(action("Jump +30 s", Command.JUMP, 30_000))
            .build()
        manager.notify(1, notification)
    }

    private fun action(title: String, command: Command, delta: Long = 0): Notification.Action {
        val intent = Intent(this, TrialReceiver::class.java)
            .putExtra(EXTRA_COMMAND, command.name)
            .putExtra(EXTRA_DELTA, delta)
        val pending = PendingIntent.getBroadcast(
            this, command.ordinal, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Action.Builder(null, title, pending).build()
    }

    companion object {
        const val EXTRA_COMMAND = "command"
        const val EXTRA_DELTA = "delta_ms"
        private const val CHANNEL = "trial"
        private const val TAG = "SyncTrial"

        /** The system creates the service. Null until notification access is on. */
        var connected: TrialListener? = null
            private set

        val notes = ArrayDeque<String>()

        /** Times and flags only. Never log what someone is watching. */
        fun note(line: String) {
            Log.i(TAG, line)
            notes.addLast(line)
            while (notes.size > 40) notes.removeFirst()
        }

        fun describe(r: Reading, now: Long) =
            "app=${r.target.label} state=${r.state} at=${r.positionAt(now)?.let(::clock) ?: "none"} " +
                "position_ms=${r.position} length_ms=${r.duration} speed=${r.speed} actions=${r.actions} " +
                "can_seek=${r.canSeek} has_title=${r.hasTitle} maybe_ad=${r.maybeAd}"

        private fun clock(ms: Long) = "%d:%02d:%02d".format(ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60)
    }
}
