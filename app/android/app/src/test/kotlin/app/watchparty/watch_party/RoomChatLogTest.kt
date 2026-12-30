package app.watchparty.watch_party

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RoomChatLogTest {
    private fun line(id: Int) = RoomChatLine("$id", "Priya", "hi", id.toLong(), false)

    @Test fun keepsTheLatestMessagesOnce() {
        val log = RoomChatLog(limit = 3)
        log.open()
        for (id in 1..5) assertTrue(log.add(line(id)))
        assertFalse(log.add(line(5)))
        assertEquals(listOf("3", "4", "5"), log.lines.map { it.id })
    }

    @Test fun aClosedOrNewRoomHoldsNothingFromTheLast() {
        val log = RoomChatLog()
        assertFalse(log.add(line(1)))
        log.open()
        log.add(line(1))
        log.close()
        assertTrue(log.lines.isEmpty())
        assertFalse(log.add(line(2)))
        log.open()
        assertTrue(log.lines.isEmpty())
    }
}
