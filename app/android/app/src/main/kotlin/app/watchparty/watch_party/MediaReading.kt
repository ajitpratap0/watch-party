package app.watchparty.watch_party

import kotlin.math.roundToLong

/** The only apps whose media sessions auto-sync may look at. */
val SYNCED_PACKAGES = setOf(
    "com.netflix.mediaclient",
    "in.startv.hotstar",
    "com.sonyliv",
)

/**
 * One look at a media session, in milliseconds. [updatedAt] and every `now` use
 * the elapsed-realtime clock, like PlaybackState.
 */
data class MediaReading(
    val packageName: String,
    val state: Int,
    val position: Long,
    val updatedAt: Long,
    val speed: Float,
    val actions: Long,
) {
    val active get() = state == PLAYING || state == PAUSED || state == BUFFERING
    val canSeek get() = actions and SEEK != 0L

    /** Netflix reports a position once per change, so work out where it is now. */
    fun positionAt(now: Long): Long? {
        if (position < 0) return null
        if (state != PLAYING) return position
        return position + ((now - updatedAt).coerceAtLeast(0) * speed).roundToLong()
    }

    /**
     * Seen on 30 Dec 2026: JioHotstar withholds seeking while an ad plays, and
     * SonyLIV shows the title paused at zero behind one.
     */
    val maybeAd get() = when (packageName) {
        "in.startv.hotstar" -> state == PLAYING && !canSeek
        "com.sonyliv" -> state == PAUSED && position == 0L
        else -> false
    }

    /** What Dart receives. Never a title, artwork or account detail. */
    fun toMap(now: Long, wallClock: Long): Map<String, Any?> = mapOf(
        "state" to when (state) {
            PLAYING -> "playing"
            PAUSED -> "paused"
            else -> "buffering"
        },
        "pos" to positionAt(now)?.let { it / 1000.0 },
        "at" to wallClock,
        "speed" to speed.toDouble(),
        "canSeek" to canSeek,
        "ad" to maybeAd,
    )

    companion object {
        // Same values as android.media.session.PlaybackState.
        const val PAUSED = 2
        const val PLAYING = 3
        const val BUFFERING = 6
        const val SEEK = 1L shl 8
    }
}

/** SonyLIV publishes a second, idle session. Prefer the one in use. */
fun <T> pickSession(sessions: List<Pair<T, MediaReading>>): Pair<T, MediaReading>? =
    sessions.filter { it.second.active }
        .maxWithOrNull(compareBy({ it.second.state == MediaReading.PLAYING }, { it.second.updatedAt }))
