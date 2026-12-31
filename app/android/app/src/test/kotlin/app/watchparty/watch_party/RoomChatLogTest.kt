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

    private fun shown(log: RoomChatLog) =
        log.withUnsent { (if (it.unconfirmed) "maybe " else "failed ") + it.text }.map { it.text }

    @Test fun anUnsentReplyStaysInPlaceUntilItArrives() {
        val log = RoomChatLog(limit = 2)
        log.open()
        log.add(line(1))
        log.fail("first", unconfirmed = false, at = 1)
        log.add(line(2))
        log.fail("second", unconfirmed = true, at = 2)
        assertEquals(listOf("hi", "failed first", "hi", "maybe second"), shown(log))

        log.add(RoomChatLine("3", "Dev", "second", 3, true))
        assertEquals(listOf("failed first", "hi", "second"), shown(log))
        log.fail("first", unconfirmed = true, at = 4)
        assertEquals(listOf("hi", "second", "maybe first"), shown(log))
    }

    @Test fun anUnsentReplyNeverReachesTheNextRoom() {
        val log = RoomChatLog()
        log.open()
        val room = log.generation
        log.fail("hello", unconfirmed = false, at = 1)
        log.open()
        assertTrue(log.unsent.isEmpty())
        assertFalse(room == log.generation)
    }
}
