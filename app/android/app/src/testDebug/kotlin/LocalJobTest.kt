package app.watchparty.watch_party

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LocalJobTest {
    @Test fun aCancelledProviderOwnsItsSlotUntilCompletionEvenAcrossActivities() {
        val translator = Any()
        val recognizer = Any()
        try {
            assertTrue(NativeLocalJob.acquire(translator))
            assertFalse(NativeLocalJob.acquire(recognizer))
            NativeLocalJob.release(translator)
            assertTrue(NativeLocalJob.acquire(recognizer))
            NativeLocalJob.release(translator)
            assertFalse(NativeLocalJob.acquire(translator))
        } finally {
            NativeLocalJob.release(translator)
            NativeLocalJob.release(recognizer)
        }
    }
}
