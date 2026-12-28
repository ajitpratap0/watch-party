package app.watchparty.watch_party

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import androidx.core.content.IntentSanitizer

/** End the chooser's result chain here. Only MainActivity may own a Flutter room. */
class NetflixShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val input = intent.readNetflixShare(restored = savedInstanceState != null)
            if (input == ShareInput.Other || input == ShareInput.Ignore) return

            // Never copy the source intent, its result flags, URI grants or clips.
            // An empty SEND clears a pending invalidated draft and shows normal feedback.
            val target = ComponentName(this, MainActivity::class.java)
            val launch = Intent(Intent.ACTION_SEND).apply {
                component = target
                type = "text/plain"
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
                if (input is ShareInput.Title) putExtra(Intent.EXTRA_TEXT, input.link)
            }
            val sanitizer = IntentSanitizer.Builder()
                .allowComponent(target)
                .allowAction(Intent.ACTION_SEND)
                .allowType("text/plain")
                .allowFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .allowExtra(Intent.EXTRA_TEXT, String::class.java)
                .build()
            startActivity(sanitizer.sanitizeByThrowing(launch))
        } finally {
            finish()
        }
    }
}

internal fun Intent.readNetflixShare(restored: Boolean) =
    parseShare(action, type, flags, restored, data != null) {
        val clip = clipData
        val item = clip?.takeIf { it.itemCount == 1 }?.getItemAt(0)
        plainShareText(
            text = getCharSequenceExtra(Intent.EXTRA_TEXT),
            hasAttachment = hasExtra(Intent.EXTRA_STREAM) ||
                hasExtra(Intent.EXTRA_HTML_TEXT) || item?.uri != null ||
                item?.intent != null || item?.htmlText != null,
            clipCount = clip?.itemCount,
            clipText = item?.text,
        )
    }
