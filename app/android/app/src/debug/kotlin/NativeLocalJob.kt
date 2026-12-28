package app.watchparty.watch_party

/**
 * Main-thread provider gate shared across debug Activity recreation. Store
 * identity tokens only. ML Kit work can outlive a cancelled Flutter request.
 */
internal object NativeLocalJob {
    private var owner: Any? = null

    fun acquire(token: Any): Boolean {
        if (owner != null) return false
        owner = token
        return true
    }

    fun release(token: Any) {
        if (owner === token) owner = null
    }
}
