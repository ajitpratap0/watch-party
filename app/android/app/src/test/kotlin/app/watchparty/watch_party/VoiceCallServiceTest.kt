package app.watchparty.watch_party

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VoiceCallServiceTest {
    @Test fun returningToTheAppStartsARunningServiceAgain() {
        // Its first start may have come too late for Android 11 to 13 to allow the microphone.
        assertTrue(VoiceCallService.needsStart(running = true, restart = true))
        assertTrue(VoiceCallService.needsStart(running = false, restart = false))
        assertFalse(VoiceCallService.needsStart(running = true, restart = false))
    }
}
