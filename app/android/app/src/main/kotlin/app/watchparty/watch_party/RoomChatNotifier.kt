package app.watchparty.watch_party

import android.annotation.TargetApi
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Person
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import android.widget.Toast
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Shows room chat over another app, as a conversation notification with a
 * quick reply. On Android 11 and newer the viewer can turn it into a bubble.
 * Messages come from the open room in Flutter, and replies go back through it.
 */
object RoomChat {
    enum class Reply { SENT, REFUSED, UNCONFIRMED }

    private const val CHANNEL_ID = "room_chat"
    // One id for every room, so choosing a bubble once covers later rooms.
    private const val SHORTCUT_ID = "room_chat"
    private const val NOTIFICATION_ID = 4202
    const val REPLY_KEY = "reply"

    val log = RoomChatLog()
    private var bridge: RoomChatBridge? = null

    /** The open bubble, if any. */
    var onChange: (() -> Unit)? = null

    fun attach(value: RoomChatBridge) {
        bridge = value
    }

    fun detach(value: RoomChatBridge, context: Context) {
        if (bridge !== value) return
        bridge = null
        close(context)
    }

    fun open(context: Context) {
        hide(context)
        log.open()
        onChange?.invoke()
    }

    fun close(context: Context) {
        hide(context)
        log.close()
        onChange?.invoke()
    }

    fun add(context: Context, line: RoomChatLine, notify: Boolean) {
        if (!log.add(line)) return
        onChange?.invoke()
        if (notify) show(context, alert = !line.mine)
    }

    /** The app shows the room itself now, so old failures end here too. */
    fun hide(context: Context) {
        log.forgetUnsent()
        manager(context)?.cancel(NOTIFICATION_ID)
    }

    /** SENT means the room has echoed the message. UNCONFIRMED may still arrive. */
    fun reply(text: String, done: (Reply) -> Unit) {
        val generation = log.generation
        val finish = { result: Reply ->
            if (result != Reply.SENT && log.generation == generation) {
                log.fail(text, result == Reply.UNCONFIRMED, System.currentTimeMillis())
            }
            done(result)
        }
        val bridge = bridge
        if (bridge == null || !log.isOpen) finish(Reply.REFUSED) else bridge.reply(text, finish)
    }

    /** A reply typed into the notification. Android waits for an update either way. */
    fun replyFromNotification(context: Context, text: String, done: () -> Unit) {
        if (!log.isOpen) {
            hide(context)
            Toast.makeText(context, R.string.chat_closed, Toast.LENGTH_LONG).show()
            return done()
        }
        reply(text) { result ->
            // An echo refreshes the notification itself, also when it comes late.
            if (result != Reply.SENT && log.isOpen) show(context, alert = false)
            done()
        }
    }

    fun message(result: Reply) =
        if (result == Reply.UNCONFIRMED) R.string.chat_unconfirmed else R.string.chat_not_sent

    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)

    private fun show(context: Context, alert: Boolean) {
        val manager = manager(context) ?: return
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                // High importance lets a message appear over the film. It stays
                // silent, so chat never talks over the dialogue.
                NotificationChannel(CHANNEL_ID, context.getString(R.string.chat_channel), NotificationManager.IMPORTANCE_HIGH).apply {
                    description = context.getString(R.string.chat_channel_about)
                    setSound(null, null)
                    enableVibration(false)
                },
            )
            Notification.Builder(context, CHANNEL_ID)
        } else {
            // Before channels, Android needs a vibration entry to show it on top.
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH).setVibrate(longArrayOf(0))
        }
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
            PendingIntent.getActivity(
                context, 1, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
        builder
            .setSmallIcon(R.drawable.ic_stat_chat)
            .setColor(context.getColor(R.color.yapcorn_mine))
            .setContentIntent(launch)
            .setCategory(Notification.CATEGORY_MESSAGE)
            // Android otherwise folds chat and voice together, which hides Reply.
            .setGroup(CHANNEL_ID)
            .setStyle(style(context))
            .setOnlyAlertOnce(!alert)
            .setShowWhen(true)
            // The lock screen can hide what friends wrote.
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .addAction(replyAction(context))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) addBubble(context, builder)
        manager.notify(NOTIFICATION_ID, builder.build())
    }

    private fun style(context: Context): Notification.MessagingStyle {
        val room = context.getString(R.string.chat_room)
        // Android hides a notification's subtext here, and shows its reply
        // history like sent messages, so the line itself says what failed.
        val lines = log.withUnsent {
            context.getString(if (it.unconfirmed) R.string.chat_line_unconfirmed else R.string.chat_line_not_sent, it.text)
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            return Notification.MessagingStyle(context.getString(R.string.chat_you)).setConversationTitle(room).also { style ->
                for (line in lines) style.addMessage(line.text, line.at, if (line.mine) null else line.name)
            }
        }
        val style = Notification.MessagingStyle(Person.Builder().setName(context.getString(R.string.chat_you)).build())
            .setConversationTitle(room)
            .setGroupConversation(true)
        for (line in lines) {
            val person = if (line.mine) null else Person.Builder().setName(line.name).build()
            style.addMessage(Notification.MessagingStyle.Message(line.text, line.at, person))
        }
        return style
    }

    private fun replyAction(context: Context): Notification.Action {
        val intent = Intent(context, RoomChatReplyReceiver::class.java)
        // The system writes the typed text into this intent, so it must be mutable.
        val pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutable())
        val input = RemoteInput.Builder(REPLY_KEY).setLabel(context.getString(R.string.chat_hint)).build()
        return Notification.Action.Builder(
            Icon.createWithResource(context, R.drawable.ic_stat_chat), context.getString(R.string.chat_reply), pending,
        ).addRemoteInput(input).build()
    }

    private fun mutable() =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0

    @TargetApi(Build.VERSION_CODES.R)
    private fun addBubble(context: Context, builder: Notification.Builder) {
        val icon = Icon.createWithResource(context, R.mipmap.ic_launcher)
        val intent = Intent(context, ChatBubbleActivity::class.java).setAction(Intent.ACTION_VIEW)
        val room = context.getString(R.string.chat_room)
        // Android only offers a bubble for a conversation with a shortcut. It
        // also appears on the launcher icon, so it opens the app itself.
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        val shortcut = ShortcutInfo.Builder(context, SHORTCUT_ID)
            .setShortLabel(room)
            .setLongLived(true)
            .setIcon(icon)
            .setIntent(launch)
            .setPerson(Person.Builder().setName(room).build())
            .build()
        try {
            context.getSystemService(ShortcutManager::class.java)?.pushDynamicShortcut(shortcut)
        } catch (_: RuntimeException) {
            // The notification still works without its bubble.
            return
        }
        val pending = PendingIntent.getActivity(context, 2, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutable())
        builder.setShortcutId(SHORTCUT_ID).setBubbleMetadata(
            Notification.BubbleMetadata.Builder(pending, icon).setDesiredHeight(480).build(),
        )
    }
}

class RoomChatReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(RoomChat.REPLY_KEY)
            ?.toString()?.trim().orEmpty()
        val pending = goAsync()
        RoomChat.replyFromNotification(context.applicationContext, text) { pending.finish() }
    }
}

/** Connects one Flutter engine to [RoomChat]. */
class RoomChatBridge(private val context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "app.watchparty/room_chat")

    init {
        channel.setMethodCallHandler(this)
        RoomChat.attach(this)
    }

    fun reply(text: String, done: (RoomChat.Reply) -> Unit) = channel.invokeMethod(
        "reply",
        text,
        object : MethodChannel.Result {
            override fun success(result: Any?) = done(
                when (result) {
                    "sent" -> RoomChat.Reply.SENT
                    "unconfirmed" -> RoomChat.Reply.UNCONFIRMED
                    else -> RoomChat.Reply.REFUSED
                },
            )
            override fun error(code: String, message: String?, details: Any?) = done(RoomChat.Reply.REFUSED)
            override fun notImplemented() = done(RoomChat.Reply.REFUSED)
        },
    )

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> RoomChat.open(context)
            "close" -> RoomChat.close(context)
            "hide" -> {
                // The room's own chat box takes over the unsent words.
                val unsent = RoomChat.log.unsent.map { it.text }
                RoomChat.hide(context)
                return result.success(unsent)
            }
            "message" -> RoomChat.add(
                context,
                RoomChatLine(
                    id = call.argument<String>("id").orEmpty(),
                    name = call.argument<String>("name").orEmpty(),
                    text = call.argument<String>("text").orEmpty(),
                    at = call.argument<Number>("at")?.toLong() ?: 0L,
                    mine = call.argument<Boolean>("mine") == true,
                ),
                notify = call.argument<Boolean>("notify") == true,
            )
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        RoomChat.detach(this, context)
    }
}
