package app.watchparty.synctrial

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Passes a command on to the listener. Not reachable from other apps. */
open class TrialReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val name = intent.getStringExtra(TrialListener.EXTRA_COMMAND)
        val command = Command.entries.find { it.name.equals(name, ignoreCase = true) }
            ?: return TrialListener.note("Unknown command")
        val listener = TrialListener.connected
            ?: return TrialListener.note("Turn on notification access first")
        listener.run(command, intent.getLongExtra(TrialListener.EXTRA_DELTA, 0))
    }
}

/** The same commands from adb. The manifest limits senders to the shell. */
class ShellReceiver : TrialReceiver()
