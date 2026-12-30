package app.watchparty.synctrial

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Shows whether access is on, what is playing and the last results. */
class TrialActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var status: TextView
    private lateinit var log: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        status = TextView(this).apply { textSize = 18f }
        log = TextView(this).apply { textSize = 12f; setTextIsSelectable(true) }
        val access = Button(this).apply {
            text = "Notification access settings"
            setOnClickListener { startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }
        }
        val pad = (16 * resources.displayMetrics.density).toInt()
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
            addView(status)
            addView(access)
            addView(log)
        }
        setContentView(ScrollView(this).apply { fitsSystemWindows = true; addView(column) })
        if (Build.VERSION.SDK_INT >= 33) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        }
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    override fun onPause() {
        main.removeCallbacksAndMessages(null)
        super.onPause()
    }

    private fun refresh() {
        val listener = TrialListener.connected
        val reading = listener?.current()?.second
        status.text = when {
            listener == null -> "Turn on notification access for Sync trial. It reads playback times only."
            reading == null -> "Access is on. Play something in Netflix, JioHotstar, SonyLIV or Prime Video, " +
                "then use the buttons in the Sync trial notification."
            else -> TrialListener.describe(reading, SystemClock.elapsedRealtime())
        }
        log.text = TrialListener.notes.reversed().joinToString("\n\n")
        main.postDelayed(::refresh, 500)
    }
}
