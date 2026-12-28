package app.watchparty.watch_party

import android.content.Intent
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Test
import org.w3c.dom.Element

class MainActivityManifestTest {
    @Test fun externalSharesAndInvitesReuseTheFlutterTaskWithSeparateFilters() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml")).documentElement
        val main = manifest.elements("activity").single { it.android("name") == ".MainActivity" }
        // singleTop can create another Flutter engine in the sharing app's task.
        assertEquals("singleTask", main.android("launchMode"))
        val filters = main.elements("intent-filter")
        fun filter(action: String) = filters.single { filter ->
            filter.elements("action").any { it.android("name") == action }
        }
        val share = filter(Intent.ACTION_SEND)
        val invite = filter(Intent.ACTION_VIEW)
        assertNotSame(share, invite)
        assertEquals("text/plain", share.elements("data").single().android("mimeType"))
        assertEquals("true", invite.android("autoVerify"))
        val path = invite.elements("data").single { it.hasAttribute("android:pathPrefix") }
        assertEquals("/j/", path.android("pathPrefix"))
    }

    private fun Element.android(name: String) = getAttribute("android:$name")
    private fun Element.elements(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return List(nodes.length) { nodes.item(it) as Element }
    }
}
