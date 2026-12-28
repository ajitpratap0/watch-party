package app.watchparty.watch_party

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DictationTest {
    @Test fun replacementActivityCannotConfirmDuringTeardownButCanRecoverTheNativeSlot() {
        val retiring = dictationCapture
        val replacement = dictationCapture
        val translation = Any()
        try {
            assertTrue(retiring.acquire("first") { true })
            assertFalse(replacement.confirm("first") { true })
            assertFalse(replacement.acquire("second") { true })
            retiring.complete("first", released = false, destroyed = true)
            assertFalse(replacement.confirm("first") { false })
            assertFalse(NativeLocalJob.acquire(translation))
            assertTrue(replacement.confirm("first") { true })
            assertTrue(NativeLocalJob.acquire(translation))
            NativeLocalJob.release(translation)
            assertTrue(replacement.acquire("second") { true })
            retiring.complete("first", released = true, destroyed = true)
            assertFalse(NativeLocalJob.acquire(translation))
            replacement.complete("second", released = true, destroyed = true)
        } finally {
            NativeLocalJob.release(translation)
            retiring.complete("first", released = true, destroyed = true)
            replacement.complete("second", released = true, destroyed = true)
        }
    }

    @Test fun retryOnlyAfterSuccessfulDestroyAndNoRemainingRecorder() {
        val release = CaptureRelease()
        assertTrue(release.acquire("one") { true })
        release.complete("one", released = false, destroyed = true)
        assertFalse(release.confirm("wrong") { true })
        assertFalse(release.confirm("one") { false })
        assertTrue(release.confirm("one") { true })
        assertTrue(release.available)
        assertTrue(release.acquire("two") { true })
        release.complete("two", released = false, destroyed = false)
        assertFalse(release.confirm("two") { true })
        assertFalse(release.available)
        NativeLocalJob.release(release)
    }

    @Test fun speechRequiresAnInstalledExactLocale() {
        assertFalse(installedLocale("en-US", emptyList()))
        assertFalse(installedLocale("en-IN", listOf("en-US", "en")))
        assertFalse(installedLocale("und", listOf("und")))
        assertFalse(installedLocale("hi_IN", listOf("hi_IN")))
        assertTrue(installedLocale("en-IN", listOf("en-in")))
        assertTrue(installedLocale("hi-IN", listOf("hi-IN", "en-US")))
    }
}
