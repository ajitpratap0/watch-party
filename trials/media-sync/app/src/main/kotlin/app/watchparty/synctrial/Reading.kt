package app.watchparty.synctrial

import kotlin.math.roundToLong

/** The streaming apps the trial may look at. Every other media session is ignored. */
enum class Target(val packageName: String, val label: String) {
    NETFLIX("com.netflix.mediaclient", "Netflix"),
    JIOHOTSTAR("in.startv.hotstar", "JioHotstar"),
    SONYLIV("com.sonyliv", "SonyLIV"),
    PRIME("com.amazon.avod.thirdpartyclient", "Prime Video");

    companion object {
        fun of(packageName: String) = entries.find { it.packageName == packageName }
    }
}

/**
 * One look at a media session. Times are milliseconds. [updatedAt] and every
 * `now` use the elapsed-realtime clock, like PlaybackState.
 */
data class Reading(
    val target: Target,
    val state: Int,
    val position: Long,
    val updatedAt: Long,
    val speed: Float,
    val actions: Long,
    val duration: Long? = null,
    val hasTitle: Boolean = false,
) {
    val playing get() = state == PLAYING
    val active get() = state == PLAYING || state == PAUSED || state == BUFFERING
    val canSeek get() = actions and SEEK != 0L

    /** Netflix reports a position once per change, so work out where it is now. */
    fun positionAt(now: Long): Long? {
        if (position < 0) return null
        if (!playing) return position
        return position + ((now - updatedAt).coerceAtLeast(0) * speed).roundToLong()
    }

    /** JioHotstar withheld seeking during both pre-roll ads seen on 30 Dec 2026. */
    val maybeAd get() = target == Target.JIOHOTSTAR && playing && position >= 0 && !canSeek

    companion object {
        // Same values as android.media.session.PlaybackState.
        const val PAUSED = 2
        const val PLAYING = 3
        const val BUFFERING = 6
        const val SEEK = 1L shl 8
    }
}

/** Prime Video and SonyLIV publish a second, idle session. Prefer the one in use. */
fun <T> pickSession(sessions: List<Pair<T, Reading>>): Pair<T, Reading>? =
    sessions.filter { it.second.active }
        .maxWithOrNull(compareBy({ it.second.playing }, { it.second.updatedAt }))

/** Where a jump of [delta] should land, or null when the app shares no position. */
fun jumpTarget(reading: Reading, now: Long, delta: Long): Long? {
    val from = reading.positionAt(now) ?: return null
    val end = reading.duration?.takeIf { it > 0 } ?: Long.MAX_VALUE
    return (from + delta).coerceIn(0, end)
}

/**
 * How far the app is from where a jump should have put it by [now]. Buffering
 * after the jump shows up as a negative number.
 */
fun jumpError(after: Reading, target: Long, sentAt: Long, now: Long): Long? {
    val actual = after.positionAt(now) ?: return null
    val expected = if (after.playing) target + (now - sentAt) else target
    return actual - expected
}
