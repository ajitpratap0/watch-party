package app.watchparty.synctrial

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Positions, times and actions are from the POCO on 30 Dec 2026 unless noted. */
class ReadingTest {
    private val netflix = Reading(Target.NETFLIX, 3, 2_415_808, 979_519_308, 1f, 875)
    private val prime = Reading(Target.PRIME, 3, -1, 979_668_864, 1f, 642)
    private val ad = Reading(Target.JIOHOTSTAR, 3, 13_768, 980_594_507, 1f, 7_335_555)
    private val episode = Reading(Target.JIOHOTSTAR, 3, 52_576, 980_653_640, 1f, 7_339_995)
    private val paused = Reading(Target.JIOHOTSTAR, 2, 54_257, 980_655_359, 0f, 7_339_997)

    @Test fun worksOutThePositionBetweenUpdates() {
        assertEquals(2_425_808L, netflix.positionAt(netflix.updatedAt + 10_000))
        assertEquals(2_430_808L, netflix.copy(speed = 1.5f).positionAt(netflix.updatedAt + 10_000))
        assertEquals(54_257L, paused.positionAt(paused.updatedAt + 60_000))
        assertNull(prime.positionAt(prime.updatedAt + 10_000))
    }

    @Test fun readsTheSeekFlag() {
        assertTrue(netflix.canSeek)
        assertTrue(episode.canSeek)
        assertFalse(prime.canSeek)
    }

    @Test fun flagsAPossibleJioHotstarAdOnly() {
        assertTrue(ad.maybeAd)
        assertFalse(episode.maybeAd)
        assertFalse(paused.maybeAd)
        assertFalse(prime.maybeAd)
    }

    @Test fun skipsIdleSessionsAndPrefersTheOnePlaying() {
        val idle = prime.copy(state = 0, updatedAt = Long.MAX_VALUE)
        assertEquals("b", pickSession(listOf("a" to idle, "b" to prime))?.first)
        assertEquals("b", pickSession(listOf("a" to paused, "b" to netflix))?.first)
        assertNull(pickSession(listOf("a" to idle)))
    }

    @Test fun keepsJumpsInsideTheTitle() {
        val now = netflix.updatedAt
        assertEquals(2_445_808L, jumpTarget(netflix, now, 30_000))
        assertEquals(0L, jumpTarget(netflix, now, -9_000_000))
        assertEquals(2_420_000L, jumpTarget(netflix.copy(duration = 2_420_000), now, 30_000))
        assertNull(jumpTarget(prime, now, 30_000))
    }

    @Test fun measuresWhereAJumpLanded() {
        val sent = netflix.updatedAt
        // Landed on the target after 800 ms of buffering.
        val landed = netflix.copy(position = 2_445_808, updatedAt = sent + 800)
        assertEquals(-800L, jumpError(landed, 2_445_808, sent, sent + 5_000))
        // Ignored the jump and carried on.
        assertEquals(-30_000L, jumpError(netflix, 2_445_808, sent, sent + 5_000))
        // Paused titles stay put.
        val still = paused.copy(position = 84_257)
        assertEquals(0L, jumpError(still, 84_257, paused.updatedAt, paused.updatedAt + 5_000))
    }
}
