package app.watchparty.watch_party

import android.content.Intent
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test

class NetflixShareInboxTest {
    private val alice = "a".repeat(32)
    private val bob = "b".repeat(32)
    private val url = "https://www.netflix.com/title/80100172"
    private var now = 1_800_000_000_000L
    private val inbox = NetflixShareInbox { now }

    private fun send(
        text: String = url,
        cold: Boolean = false,
        action: String = Intent.ACTION_SEND,
        type: String = "text/plain",
        flags: Int = 0,
        restored: Boolean = false,
        hasData: Boolean = false,
        read: () -> String? = { text },
    ) = inbox.receive(parseShare(action, type, flags, restored, hasData, read), cold)

    @Test fun netflixChooserDeliversOnlyACanonicalLinkAndNeverReplaysFromHistory() {
        // Observed on the POCO when Netflix shared through Android's chooser.
        val flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_FORWARD_RESULT or
            Intent.FLAG_ACTIVITY_PREVIOUS_IS_TOP or Intent.FLAG_GRANT_READ_URI_PERMISSION
        fun parse(extra: Int = 0, restored: Boolean = false) =
            parseShare(Intent.ACTION_SEND, "text/plain", flags or extra, restored, false) {
                check(!restored && extra == 0) { "History must not read the payload" }
                "Watch this! https://netflix.com/en/watch/80100172?qa=discard"
            }
        val input = parse() as ShareInput.Title
        assertEquals(url, input.link)
        assertEquals(ShareInput.Ignore, parse(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY))
        assertEquals(ShareInput.Ignore, parse(restored = true))
        inbox.setScope(alice)
        assertEquals(ShareResult.ACCEPTED, send(input.link))
        assertEquals("80100172", inbox.take(alice)?.get("ref"))
        assertNull(inbox.take(alice))
    }

    @Test fun coldDraftContainsOnlyTheReferenceAndOneTimeMetadata() {
        assertEquals(ShareResult.ACCEPTED, send(
            "Watch this!\nHTTPS://NETFLIX.COM/en-IN/watch/0012345/?track=private#part",
            cold = true,
        ))
        assertNull(inbox.take(alice))
        inbox.setScope(alice)
        inbox.setScope(alice)
        val draft = requireNotNull(inbox.take(alice))
        assertEquals(setOf("id", "ref", "createdAt"), draft.keys)
        assertEquals("0012345", draft["ref"])
        assertEquals(now, draft["createdAt"])
        UUID.fromString(draft["id"] as String)
        assertNull(inbox.take(alice))
    }

    @Test fun warmDeliveryReplacesThePendingDraftAndRepeatedSharesAreDistinct() {
        inbox.setScope(alice)
        assertEquals(ShareResult.ACCEPTED, send())
        val first = requireNotNull(inbox.take(alice))
        assertEquals("80100172", first["ref"])
        send("https://netflix.com/watch/12345")
        send()
        val latest = requireNotNull(inbox.take(alice))
        assertEquals("80100172", latest["ref"])
        assertNotEquals(first["id"], latest["id"])
        assertNull(inbox.take(alice))
    }

    @Test fun accountChangesClearDraftsAndStaleReadersCannotConsumeNewOnes() {
        inbox.setScope(alice)
        send()
        inbox.setScope(bob)
        assertNull(inbox.take(bob))
        send()
        assertNull(inbox.take(alice))
        assertNull(inbox.take(null))
        assertNotNull(inbox.take(bob))
        send()
        inbox.setScope(null)
        assertEquals(ShareResult.SIGNED_OUT, send())
        inbox.setScope(alice)
        assertNull(inbox.take(alice))
    }

    @Test fun onlyFreshColdLaunchCanWaitForTheFirstValidScope() {
        assertEquals(ShareResult.SIGNED_OUT, send())
        send(cold = true)
        inbox.setScope(null)
        assertEquals(ShareResult.SIGNED_OUT, send(cold = true))
        inbox.setScope(alice)
        assertNull(inbox.take(alice))
        for (invalid in listOf("A".repeat(32), "a".repeat(31), "not-a-scope")) {
            send()
            inbox.setScope(invalid)
            assertNull(inbox.take(invalid))
            inbox.setScope(alice)
            assertNull(inbox.take(alice))
        }
    }

    @Test fun signInFeedbackOnlyForAShareWaitingAtColdLaunch() {
        assertFalse(inbox.setScope(null))
        val cold = NetflixShareInbox { now }
        cold.receive(parseShare(Intent.ACTION_SEND, "text/plain", 0, false, false) { url }, cold = true)
        assertTrue(cold.setScope(null))
        assertFalse(cold.setScope(null))
        cold.setScope(alice)
        assertNull(cold.take(alice))
    }

    @Test fun mirroredSharesMustHavePlainTextOnly() {
        assertEquals(url, plainShareText(url, false, null))
        assertEquals(url, plainShareText(url, false, 1, StringBuilder(url)))
        assertNull(plainShareText(url, true, null))
        assertNull(plainShareText(url, false, 1, "different text"))
        assertNull(plainShareText(url, false, 1, null))
        assertNull(plainShareText(url, false, 2, url))
        assertNull(plainShareText(null, false, 1, url))
    }

    @Test fun restorationAndRejectionDoNotReplayOlderShares() {
        inbox.setScope(alice)
        send()
        assertEquals(ShareResult.REJECTED, send("not a title"))
        assertNull(inbox.take(alice))
        send()
        assertNotNull(inbox.take(alice))
        assertEquals(ShareResult.IGNORED, send(cold = true, restored = true))
        assertNull(inbox.take(alice))
    }

    @Test fun expiresAtTenMinutesAndRejectsClockRollback() {
        send(cold = true)
        now += 600_000
        inbox.setScope(alice)
        assertNull(inbox.take(alice))
        send()
        now += 599_999
        assertNotNull(inbox.take(alice))
        send()
        now--
        assertNull(inbox.take(alice))
        now++
        assertNull(inbox.take(alice))
    }

    @Test fun onlyInvitesAndUnrelatedIntentsPassThroughToFlutter() {
        inbox.setScope(alice)
        val unread = { error("Must not inspect extras") }
        assertEquals(ShareResult.PASS_THROUGH, send(action = Intent.ACTION_VIEW, hasData = true, read = unread))
        assertEquals(ShareResult.PASS_THROUGH, send(action = Intent.ACTION_MAIN, read = unread))
        assertEquals(ShareResult.REJECTED, send(hasData = true, read = unread))
        assertEquals(ShareResult.REJECTED, send(action = Intent.ACTION_SEND_MULTIPLE, read = unread))
        assertEquals(ShareResult.REJECTED, send(action = Intent.ACTION_SENDTO, read = unread))
        assertEquals(ShareResult.REJECTED, send(type = "image/png", read = unread))
        assertEquals(ShareResult.IGNORED, send(restored = true, cold = true, read = unread))
        assertEquals(ShareResult.IGNORED, send(flags = Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY, read = unread))
        assertEquals(ShareResult.REJECTED, send { null })
        assertEquals(ShareResult.REJECTED, send { throw IllegalArgumentException() })
        assertNull(inbox.take(alice))
    }

    @Test fun rejectsMixedLinksRedirectsUnsupportedHostsAndMalformedPaths() {
        inbox.setScope(alice)
        for (invalid in listOf(
            "", "80100172", "netflix.com/title/80100172", "http://netflix.com/title/80100172",
            "https://netflix.com.evil.test/title/80100172", "https://xn--netflx-7va.com/title/80100172",
            "https://x@netflix.com/title/80100172", "https://netflix.com:443/title/80100172",
            "https://netflix.com/title/1234", "https://netflix.com/title/1234567890123",
            "https://netflix.com/title/１２３４５", "https://netflix.com/title/%313456",
            "https://netflix.com/redirect?dest=$url", "$url/other", "$url//", "$url.",
            "$url $url", "http://example.com $url", "$url example.com", "ftp://host $url",
            "$url?next=https://example.com", "$url#https%3A%2F%2Fexample.com",
            "$url?track=hidden\\\\host", "$url#private\u0000", "https://netflıx.com/title/12345",
            "x".repeat(4096) + " $url", "prefix$url",
        )) {
            assertEquals(invalid, ShareResult.REJECTED, send(invalid))
            assertNull(inbox.take(alice))
        }
    }
}
