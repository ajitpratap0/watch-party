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

    /** The failed reply that the status line is about. */
    private var unsent: String? = null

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
        restoreUnsent()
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
        settleUnsent()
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
        view.contentDescription = "${if (line.mine) getString(R.string.chat_you) else line.name}: ${line.text}"
        view.setBackgroundResource(if (line.mine) R.drawable.chat_line_mine else R.drawable.chat_line)
        view.layoutParams = (view.layoutParams as FrameLayout.LayoutParams).apply {
            gravity = if (line.mine) Gravity.END else Gravity.START
        }
    }

    /** Puts back words that failed here or in the notification. */
    private fun restoreUnsent() {
        if (input.text.isNotBlank()) return
        val reply = RoomChat.log.unsent.lastOrNull() ?: return
        input.setText(reply.text)
        input.setSelection(input.text.length)
        unsent = reply.text
        showStatus(
            RoomChat.message(if (reply.unconfirmed) RoomChat.Reply.UNCONFIRMED else RoomChat.Reply.REFUSED),
        )
    }

    /** A late copy has arrived, or the app has taken over. */
    private fun settleUnsent() {
        val text = unsent ?: return
        if (RoomChat.log.unsent.any { it.text == text }) return
        unsent = null
        status.visibility = View.GONE
        val arrived = RoomChat.log.lines.lastOrNull { it.mine }?.text == text
        if (arrived && input.text.toString().trim() == text) input.text.clear()
    }

    private fun submit() {
        val text = input.text.toString().trim()
        if (text.isEmpty() || sending) return
        // Edited words replace the ones that failed.
        unsent?.let { if (it != text) RoomChat.log.forget(it) }
        unsent = null
        sending = true
        send.isEnabled = false
        status.visibility = View.GONE
        RoomChat.reply(text) { result ->
            sending = false
            if (isDestroyed) return@reply
            // Keep the words on failure, and anything typed while waiting.
            if (result == RoomChat.Reply.SENT) {
                if (input.text.toString().trim() == text) input.text.clear()
                restoreUnsent()
            } else {
                unsent = text
                showStatus(RoomChat.message(result))
            }
            render()
        }
    }

    private fun showStatus(message: Int) {
        status.setText(message)
        status.visibility = View.VISIBLE
    }
}
