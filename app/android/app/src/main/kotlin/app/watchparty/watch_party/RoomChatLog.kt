package app.watchparty.watch_party

data class RoomChatLine(val id: String, val name: String, val text: String, val at: Long, val mine: Boolean)

/** The latest chat of one open room, in memory only. */
class RoomChatLog(private val limit: Int = 30) {
    private val entries = ArrayDeque<RoomChatLine>()
    val lines: List<RoomChatLine> get() = entries.toList()

    /** Whether a room with chat is open in the app. */
    var isOpen = false
        private set

    fun open() {
        entries.clear()
        isOpen = true
    }

    fun close() {
        entries.clear()
        isOpen = false
    }

    /** False for a message this room already has, or when no room is open. */
    fun add(line: RoomChatLine): Boolean {
        if (!isOpen || entries.any { it.id == line.id }) return false
        entries.addLast(line)
        if (entries.size > limit) entries.removeFirst()
        return true
    }
}
