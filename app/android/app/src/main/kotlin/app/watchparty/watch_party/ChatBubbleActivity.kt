package app.watchparty.watch_party

import android.app.Activity
import android.os.Bundle
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ListView
import android.widget.TextView

/**
 * The chat inside a bubble. The Flutter engine can draw in one activity at a
 * time, so this small native view reads the same messages instead.
 */
class ChatBubbleActivity : Activity() {
    private lateinit var messages: ArrayAdapter<RoomChatLine>
    private lateinit var input: EditText
    private lateinit var send: Button
    private lateinit var status: TextView
    private val refresh: () -> Unit = { render() }
    private var sending = false

    /** A reply that timed out, with this account's latest message before it. */
    private var unconfirmed: Pair<String, String?>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.chat_bubble)
        input = findViewById(R.id.chat_input)
        send = findViewById(R.id.chat_send)
        status = findViewById(R.id.chat_status)
        messages = object : ArrayAdapter<RoomChatLine>(this, R.layout.chat_bubble_line, R.id.chat_line) {
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View =
                super.getView(position, convertView, parent).also {
                    showLine(it.findViewById(R.id.chat_line), getItem(position)!!)
                }

            override fun isEnabled(position: Int) = false
        }
        findViewById<ListView>(R.id.chat_messages).adapter = messages
        send.setOnClickListener { submit() }
        input.setOnEditorActionListener { _, action, _ ->
            (action == EditorInfo.IME_ACTION_SEND).also { if (it) submit() }
        }
    }

    override fun onStart() {
        super.onStart()
        RoomChat.onChange = refresh
        render()
    }

    override fun onStop() {
        if (RoomChat.onChange === refresh) RoomChat.onChange = null
        super.onStop()
    }

    private fun render() {
        messages.setNotifyOnChange(false)
        messages.clear()
        messages.addAll(RoomChat.log.lines)
        messages.notifyDataSetChanged()
        settleLateReply()
        val open = RoomChat.log.isOpen
        input.isEnabled = open
        send.isEnabled = open && !sending
        send.alpha = if (send.isEnabled) 1f else 0.5f
        if (!open) showStatus(R.string.chat_closed)
    }

    /** Your messages sit at the end in violet, as they do in the room. */
    private fun showLine(view: TextView, line: RoomChatLine) {
        view.text = if (line.mine) {
            line.text
        } else {
            SpannableStringBuilder()
                .append(line.name, ForegroundColorSpan(getColor(R.color.yapcorn_pink)), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                .append("\n")
                .append(line.text)
        }
        view.contentDescription = "${if (line.mine) "You" else line.name}: ${line.text}"
        view.setBackgroundResource(if (line.mine) R.drawable.chat_line_mine else R.drawable.chat_line)
        view.layoutParams = (view.layoutParams as FrameLayout.LayoutParams).apply {
            gravity = if (line.mine) Gravity.END else Gravity.START
        }
    }

    private fun lastOwn() = RoomChat.log.lines.lastOrNull { it.mine }

    private fun settleLateReply() {
        val (text, before) = unconfirmed ?: return
        val own = lastOwn() ?: return
        if (own.id == before || own.text != text) return
        unconfirmed = null
        status.visibility = View.GONE
        if (input.text.toString().trim() == text) input.text.clear()
    }

    private fun submit() {
        val text = input.text.toString().trim()
        if (text.isEmpty() || sending) return
        sending = true
        send.isEnabled = false
        status.visibility = View.GONE
        val before = lastOwn()?.id
        RoomChat.reply(text) { result ->
            sending = false
            if (isDestroyed) return@reply
            // Keep the words on failure, and anything typed while waiting.
            val sent = result == RoomChat.Reply.SENT
            if (sent && input.text.toString().trim() == text) input.text.clear()
            unconfirmed = if (result == RoomChat.Reply.UNCONFIRMED) text to before else null
            if (!sent) showStatus(RoomChat.message(result))
            render()
        }
    }

    private fun showStatus(message: Int) {
        status.setText(message)
        status.visibility = View.VISIBLE
    }
}
