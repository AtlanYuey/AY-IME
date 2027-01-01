package com.atlanyuey.ayime.keyboard

import com.atlanyuey.ayime.R

/** The signs on keys and buttons (tools/icon/android_icons.py). */
enum class Icon(val id: Int) {
    SHIFT(R.drawable.ic_shift), SHIFT_ON(R.drawable.ic_shift_on), CAPS_LOCK(R.drawable.ic_caps_lock), DELETE(R.drawable.ic_delete),
    GLOBE(R.drawable.ic_globe), BACK(R.drawable.ic_back), UP(R.drawable.ic_up), DOWN(R.drawable.ic_down), LEFT(R.drawable.ic_left),
    RIGHT(R.drawable.ic_right), EXPAND(R.drawable.ic_expand), NINE_KEYS(R.drawable.ic_nine_keys), KEYBOARD(R.drawable.ic_keyboard),
    CLIPBOARD(R.drawable.ic_clipboard), PASTE(R.drawable.ic_paste), CURSOR(R.drawable.ic_cursor), CLOSE(R.drawable.ic_close),
    LINE_START(R.drawable.ic_line_start), LINE_END(R.drawable.ic_line_end), TEXT_START(R.drawable.ic_text_start),
    TEXT_END(R.drawable.ic_text_end), COPY(R.drawable.ic_copy), CUT(R.drawable.ic_cut), TRASH(R.drawable.ic_trash),
    SEND(R.drawable.ic_send), RETRY(R.drawable.ic_retry), MARK(R.drawable.ic_mark),
}
