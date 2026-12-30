package app.watchparty.watch_party

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.ListView
import android.widget.TextView

/**
 * The chat inside a bubble. The Flutter engine can draw in one activity at a
 * time, so this small native view reads the same messages instead.
 */
class ChatBubbleActivity : Activity() {
    private lateinit var messages: ArrayAdapter<String>
    private lateinit var input: EditText
    private lateinit var send: Button
    private lateinit var status: TextView
    private val refresh: () -> Unit = { render() }
    private var sending = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.chat_bubble)
        input = findViewById(R.id.chat_input)
        send = findViewById(R.id.chat_send)
        status = findViewById(R.id.chat_status)
        messages = object : ArrayAdapter<String>(this, android.R.layout.simple_list_item_1) {
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View =
                super.getView(position, convertView, parent).also {
                    (it as TextView).setTextColor(Color.WHITE)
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
        messages.addAll(RoomChat.log.lines.map { "${if (it.mine) "You" else it.name}: ${it.text}" })
        messages.notifyDataSetChanged()
        val open = RoomChat.log.isOpen
        input.isEnabled = open
        send.isEnabled = open && !sending
        if (!open) showStatus(R.string.chat_closed)
    }

    private fun submit() {
        val text = input.text.toString().trim()
        if (text.isEmpty() || sending) return
        sending = true
        send.isEnabled = false
        status.visibility = View.GONE
        RoomChat.reply(text) { sent ->
            sending = false
            if (isDestroyed) return@reply
            // Keep the words on failure, and anything typed while waiting.
            if (sent && input.text.toString().trim() == text) input.text.clear()
            if (!sent) showStatus(R.string.chat_not_sent)
            render()
        }
    }

    private fun showStatus(message: Int) {
        status.setText(message)
        status.visibility = View.VISIBLE
    }
}
