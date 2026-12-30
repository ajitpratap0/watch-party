package app.watchparty.watch_party

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class MediaReadingTest {
    private fun reading(
        app: String = "com.netflix.mediaclient",
        state: Int = MediaReading.PLAYING,
        position: Long = 60_000,
        updatedAt: Long = 1_000,
        actions: Long = MediaReading.SEEK,
        speed: Float = 1f,
    ) = MediaReading(app, state, position, updatedAt, speed, actions)

    @Test fun playingPositionsMoveAndPausedOnesDoNot() {
        assertEquals(70_000L, reading().positionAt(11_000))
        assertEquals(75_000L, reading(speed = 1.5f).positionAt(11_000))
        assertEquals(60_000L, reading(state = MediaReading.PAUSED).positionAt(11_000))
        assertEquals(60_000L, reading(state = MediaReading.BUFFERING).positionAt(11_000))
        assertNull(reading(position = -1).positionAt(11_000))
    }

    @Test fun adsSeenOnThePhoneAreRecognised() {
        assertTrue(reading("in.startv.hotstar", actions = 0).maybeAd)
        assertFalse(reading("in.startv.hotstar").maybeAd)
        assertTrue(reading("com.sonyliv", MediaReading.PAUSED, position = 0).maybeAd)
        assertFalse(reading("com.sonyliv", MediaReading.PAUSED).maybeAd)
        assertFalse(reading(actions = 0).maybeAd)
    }

    @Test fun theSessionInUseWinsOverAnIdleOne() {
        val idle = "idle" to reading(state = 0, updatedAt = 9_000)
        val paused = "paused" to reading(state = MediaReading.PAUSED, updatedAt = 8_000)
        val playing = "playing" to reading(updatedAt = 1)
        assertEquals("playing", pickSession(listOf(idle, paused, playing))?.first)
        assertEquals("paused", pickSession(listOf(idle, paused))?.first)
        assertNull(pickSession(listOf(idle)))
    }

    @Test fun dartReceivesTimesAndFlagsOnly() {
        val map = reading().toMap(now = 11_000, wallClock = 5)
        assertEquals(setOf("state", "pos", "at", "speed", "canSeek", "ad"), map.keys)
        assertEquals(70.0, map["pos"])
    }

    @Test fun theListenerIsPrivateAndRefusesEveryNotificationType() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement
        fun all(tag: String) = manifest.getElementsByTagName(tag).let { nodes ->
            List(nodes.length) { nodes.item(it) as Element }
        }
        val service = all("service").single { it.getAttribute("android:name") == ".MediaAccessService" }
        assertEquals("false", service.getAttribute("android:exported"))
        assertEquals(
            "android.permission.BIND_NOTIFICATION_LISTENER_SERVICE",
            service.getAttribute("android:permission"),
        )
        val filter = service.getElementsByTagName("meta-data").item(0) as Element
        assertEquals(
            setOf("conversations", "alerting", "silent", "ongoing"),
            filter.getAttribute("android:value").split('|').toSet(),
        )
        val receiver = all("receiver").single { it.getAttribute("android:name") == ".MediaSyncReceiver" }
        assertEquals("false", receiver.getAttribute("android:exported"))
    }
}
