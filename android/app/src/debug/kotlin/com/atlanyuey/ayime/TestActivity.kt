package com.atlanyuey.ayime

import android.app.Activity
import android.graphics.Color
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView

/** Text fields of every kind for the tests, as the apps of others have them. */
class TestActivity : Activity() {
    val fields = LinkedHashMap<String, EditText>()

    /** What return did, when it is not a new line. */
    var action = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(32, 120, 32, 32)
        }
        fun field(name: String, type: Int, options: Int = 0, lines: Int = 1) {
            val field = EditText(this).apply {
                hint = name
                inputType = type
                imeOptions = options
                minLines = lines
                gravity = Gravity.TOP
                setOnEditorActionListener { _, id, _ -> action = id; id != EditorInfo.IME_ACTION_UNSPECIFIED }
            }
            fields[name] = field
            column.addView(field, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        val text = InputType.TYPE_CLASS_TEXT
        field("text", text or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES, lines = 3)
        field("send", text, EditorInfo.IME_ACTION_SEND)
        field("search", text, EditorInfo.IME_ACTION_SEARCH)
        field("password", text or InputType.TYPE_TEXT_VARIATION_PASSWORD)
        field("pin", InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD)
        field("number", InputType.TYPE_CLASS_NUMBER)
        field("phone", InputType.TYPE_CLASS_PHONE)
        field("email", text or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS)
        field("url", text or InputType.TYPE_TEXT_VARIATION_URI)
        setContentView(ScrollView(this).apply { addView(column); setBackgroundColor(if (isNight()) Color.BLACK else Color.WHITE) })
    }

    private fun isNight() = resources.configuration.isNightModeActive()
    private fun android.content.res.Configuration.isNightModeActive() =
        uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK == android.content.res.Configuration.UI_MODE_NIGHT_YES
}
