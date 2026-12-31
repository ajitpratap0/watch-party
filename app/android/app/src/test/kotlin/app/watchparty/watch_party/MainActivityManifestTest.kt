package app.watchparty.watch_party

import android.content.Intent
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class MainActivityManifestTest {
    @Test fun chooserLaunchesOnlyTheShortLivedReceiverAndInvitesStillOpenFlutter() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement
        val activities = manifest.elements("activity")
        val main = activities.single { it.android("name") == ".MainActivity" }
        assertEquals("singleTask", main.android("launchMode"))
        fun route(action: String) = activities.flatMap { activity ->
            activity.elements("intent-filter").filter { filter ->
                filter.elements("action").any { it.android("name") == action }
            }.map { activity to it }
        }.single()
        val (receiver, share) = route(Intent.ACTION_SEND)
        assertEquals(".NetflixShareActivity", receiver.android("name"))
        for (flag in listOf("exported", "noHistory", "excludeFromRecents")) {
            assertEquals(flag, "true", receiver.android(flag))
        }
        assertEquals(1, receiver.elements("intent-filter").size)
        assertEquals(Intent.CATEGORY_DEFAULT, share.elements("category").single().android("name"))
        assertEquals("text/plain", share.elements("data").single().android("mimeType"))
        val (launcher, launch) = route(Intent.ACTION_MAIN)
        assertEquals(main, launcher)
        assertTrue(launch.elements("category").any { it.android("name") == Intent.CATEGORY_LAUNCHER })
        val (invited, invite) = route(Intent.ACTION_VIEW)
        assertEquals(main, invited)
        assertEquals("true", invite.android("autoVerify"))
        val path = invite.elements("data").single { it.hasAttribute("android:pathPrefix") }
        assertEquals("/j/", path.android("pathPrefix"))
    }

    @Test fun voiceKeepsAPrivateMicrophoneServiceWithItsPermissions() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement
        val service = manifest.elements("service").single { it.android("name") == ".VoiceCallService" }
        assertEquals("false", service.android("exported"))
        assertEquals("microphone", service.android("foregroundServiceType"))
        val permissions = manifest.elements("uses-permission").map { it.android("name") }
        for (name in listOf("RECORD_AUDIO", "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_MICROPHONE")) {
            assertTrue(name, "android.permission.$name" in permissions)
        }
    }

    @Test fun connectingAControllerOrScreenKeepsTheRoomAndItsCall() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement
        val main = manifest.elements("activity").single { it.android("name") == ".MainActivity" }
        val handled = main.android("configChanges").split("|")
        for (change in listOf("navigation", "touchscreen", "colorMode", "keyboard")) {
            assertTrue(change, change in handled)
        }
    }

    @Test fun chatBubbleIsPrivateAndMeetsAndroidsRequirements() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement
        val bubble = manifest.elements("activity").single { it.android("name") == ".ChatBubbleActivity" }
        for (flag in listOf("allowEmbedded", "resizeableActivity")) assertEquals(flag, "true", bubble.android(flag))
        val reply = manifest.elements("receiver").single { it.android("name") == ".RoomChatReplyReceiver" }
        for (part in listOf(bubble, reply)) assertEquals("false", part.android("exported"))
    }

    private fun Element.android(name: String) = getAttribute("android:$name")
    private fun Element.elements(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return List(nodes.length) { nodes.item(it) as Element }
    }
}
