package app.watchparty.watch_party

data class RoomChatLine(val id: String, val name: String, val text: String, val at: Long, val mine: Boolean)

/** A reply the room never confirmed. [after] is the message it followed. */
data class UnsentReply(val text: String, val unconfirmed: Boolean, val at: Long, val after: String?)

/** The latest chat of one open room, in memory only. */
class RoomChatLog(private val limit: Int = 30) {
    private val entries = ArrayDeque<RoomChatLine>()
    val lines: List<RoomChatLine> get() = entries.toList()

    private val failures = ArrayDeque<UnsentReply>()
    val unsent: List<UnsentReply> get() = failures.toList()

    /** Changes with each room, so a late result can't land in the next one. */
    var generation = 0
        private set

    /** Whether a room with chat is open in the app. */
    var isOpen = false
        private set

    fun open() {
        close()
        isOpen = true
    }

    fun close() {
        entries.clear()
        failures.clear()
        generation++
        isOpen = false
    }

    /** False for a message this room already has, or when no room is open. */
    fun add(line: RoomChatLine): Boolean {
        if (!isOpen || entries.any { it.id == line.id }) return false
        entries.addLast(line)
        if (entries.size > limit) entries.removeFirst()
        // The room has it after all, or a retry got through.
        if (line.mine) forget(line.text)
        return true
    }

    fun fail(text: String, unconfirmed: Boolean, at: Long) {
        if (!isOpen || text.isEmpty()) return
        forget(text)
        failures.addLast(UnsentReply(text, unconfirmed, at, entries.lastOrNull()?.id))
        if (failures.size > limit) failures.removeFirst()
    }

    fun forget(text: String) {
        failures.removeAll { it.text == text }
    }

    fun forgetUnsent() = failures.clear()

    /** The chat with each unsent reply in its place, worded by [label]. */
    fun withUnsent(label: (UnsentReply) -> String): List<RoomChatLine> {
        val known = entries.map { it.id }.toSet()
        fun after(id: String?) = failures.filter { it.after.takeIf(known::contains) == id }
            .map { RoomChatLine("", "", label(it), it.at, true) }
        return after(null) + entries.flatMap { listOf(it) + after(it.id) }
    }
}
