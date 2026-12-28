package app.watchparty.watch_party

import android.content.Intent
import java.util.UUID

// Android may mirror EXTRA_TEXT into ClipData. Accept only the same plain text.
internal fun plainShareText(
    text: CharSequence?,
    hasAttachment: Boolean,
    clipCount: Int?,
    clipText: CharSequence? = null,
): String? {
    if (hasAttachment || text == null || text.length > NetflixShareInbox.MAX_TEXT_LENGTH) return null
    if (clipCount != null && (clipCount != 1 || !text.contentEquals(clipText))) return null
    return text.toString()
}

internal enum class ShareResult { PASS_THROUGH, IGNORED, REJECTED, SIGNED_OUT, ACCEPTED }

/** Activity-local only. Both the channel and intent callbacks run on the main thread. */
internal class NetflixShareInbox(private val now: () -> Long = System::currentTimeMillis) {
    private data class Draft(val ref: String, val createdAt: Long)

    private var pending: Draft? = null
    private var scope: String? = null
    private var scopeKnown = false

    fun receive(
        action: String?,
        type: String?,
        flags: Int,
        restored: Boolean,
        hasData: Boolean,
        cold: Boolean,
        readText: () -> String?,
    ): ShareResult {
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE &&
            action != Intent.ACTION_SENDTO
        ) return ShareResult.PASS_THROUGH
        if (restored || flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) {
            return ShareResult.IGNORED
        }
        pending = null
        if (action != Intent.ACTION_SEND || type != "text/plain" || hasData) {
            return ShareResult.REJECTED
        }
        val text = try {
            readText()
        } catch (_: RuntimeException) {
            // The exporting app controls the parcel, including all extras and clips.
            null
        }
        val ref = text?.let(::titleRef) ?: return ShareResult.REJECTED
        if (scope == null && (scopeKnown || !cold)) return ShareResult.SIGNED_OUT
        pending = Draft(ref, now())
        return ShareResult.ACCEPTED
    }

    /** True only if the first scope rejected a pending cold launch as signed out. */
    fun setScope(token: String?): Boolean {
        val next = token?.takeIf { SCOPE.matches(it) }
        val signedOutLaunch = !scopeKnown && next == null && pending != null
        if (next == null || (scopeKnown && next != scope)) pending = null
        scopeKnown = true
        scope = next
        return signedOutLaunch
    }

    fun take(token: String?): Map<String, Any>? {
        if (token == null || token != scope) return null
        val draft = pending ?: return null
        pending = null
        if (now() - draft.createdAt !in 0L until MAX_AGE_MS) return null
        return mapOf(
            "id" to UUID.randomUUID().toString(),
            "ref" to draft.ref,
            "createdAt" to draft.createdAt,
        )
    }

    private fun titleRef(text: String): String? {
        if (text.length > MAX_TEXT_LENGTH) return null
        var ref: String? = null
        for (word in text.split(WHITESPACE)) {
            val match = TITLE.matchEntire(word)
            if (match == null) {
                if (OTHER_LINK.containsMatchIn(word)) return null
            } else {
                if (ref != null || OTHER_LINK.containsMatchIn(match.groupValues[2])) return null
                ref = match.groupValues[1]
            }
        }
        return ref
    }

    companion object {
        const val MAX_TEXT_LENGTH = 4096
        private const val MAX_AGE_MS = 10 * 60 * 1000L
        private val SCOPE = Regex("[0-9a-f]{32}")
        private val WHITESPACE = Regex("""[\s\p{Z}]+""")
        private val TITLE = Regex(
            """[Hh][Tt][Tt][Pp][Ss]://(?:[Ww]{3}\.)?[Nn][Ee][Tt][Ff][Ll][Ii][Xx]\.[Cc][Oo][Mm]/""" +
                """(?:[a-zA-Z-]+/)?(?:title|watch)/([0-9]{5,12})/?([?#][^\s\\\x00-\x1f\x7f]*)?""",
        )
        // Check surrounding prose and ignored tracking suffixes for a second link.
        private val OTHER_LINK = Regex(
            """(?i)(?://|%2f%2f|[a-z0-9-]\.[a-z]{2,}|:(?:/|%2f)|(?:mailto|tel|data|javascript):)""",
        )
    }
}
