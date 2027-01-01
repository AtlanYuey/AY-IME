package com.atlanyuey.ayime.keyboard

import android.inputmethodservice.InputMethodService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import com.atlanyuey.ayime.predict.TextMirror
import com.atlanyuey.ayime.predict.characters
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * The text field. Every call to it goes to another program, and questions wait for the answer: so the
 * keyboard keeps the text around the caret itself ([TextMirror]) and asks only in the background, when
 * the program reports a caret that the own edits do not explain.
 */
class Editor(private val service: InputMethodService) {
    val text = TextMirror()
    var info = EditorInfo()
        private set

    /** What is there is no text field but something that takes keys, a terminal for example. */
    var takesKeys = false
        private set

    /** Something else than the keyboard changed the text or moved the caret. */
    var onMoved: () -> Unit = {}

    /** The text around the caret became known. */
    var onTold: () -> Unit = {}

    /** The app shows a selection that the keyboard did not make. */
    var hasSelection = false
        private set

    /** Where choosing with the arrows began. */
    private var anchor = -1
    val isChoosing: Boolean get() = anchor >= 0

    /** The pinyin in the text field. */
    private var marked = ""
    private var markedCaret = 0
    val hasMarked: Boolean get() = marked.isNotEmpty()

    private val connection: InputConnection? get() = service.currentInputConnection
    private val main = Handler(Looper.getMainLooper())
    private val queue = Executors.newSingleThreadExecutor { Thread(it, "text") }

    // ---- the field

    fun start(info: EditorInfo) {
        this.info = info
        takesKeys = info.inputType and InputType.TYPE_MASK_CLASS == InputType.TYPE_NULL
        marked = ""
        anchor = -1
        text.reset()
        val from = min(info.initialSelStart, info.initialSelEnd)
        position = from
        end = max(info.initialSelStart, info.initialSelEnd)
        hasSelection = position != end
        if (Build.VERSION.SDK_INT >= 30) {
            val before = info.getInitialTextBeforeCursor(TextMirror.MEMORY, 0)
            if (before != null) return text.told(before, info.getInitialTextAfterCursor(TextMirror.MEMORY, 0), from)
        }
        ask()
    }

    fun stop() {
        main.removeCallbacks(again)
        marked = ""
        anchor = -1
        text.reset()
    }

    /** What the app reported last. */
    private var position = -1
    private var end = -1
    private val again = Runnable { ask() }

    /** Asks for the text around the caret. */
    private fun ask() {
        main.removeCallbacks(again)
        val connection = connection ?: return
        if (hasMarked) return   // it would count as text; asked again after the word
        val edits = text.edits
        queue.execute {
            val answer = runCatching { read(connection) }.getOrNull()
            main.post {
                if (connection !== this.connection || answer == null) return@post
                if (edits != text.edits || hasMarked) {
                    main.postDelayed(again, 200)   // typed on meanwhile
                } else {
                    text.told(answer.before, answer.after, if (answer.caret >= 0) answer.caret else position)
                    onTold()
                }
            }
        }
    }

    private class Answer(val before: CharSequence, val after: CharSequence?, val caret: Int)

    private fun read(connection: InputConnection): Answer? {
        if (Build.VERSION.SDK_INT >= 31) connection.getSurroundingText(TextMirror.MEMORY, TextMirror.MEMORY, 0)?.let { s ->
            val from = min(s.selectionStart, s.selectionEnd).coerceIn(0, s.text.length)
            val to = max(s.selectionStart, s.selectionEnd).coerceIn(from, s.text.length)
            return Answer(s.text.subSequence(0, from), s.text.subSequence(to, s.text.length), if (s.offset >= 0) s.offset + from else -1)
        }
        val before = connection.getTextBeforeCursor(TextMirror.MEMORY, 0) ?: return null
        return Answer(before, connection.getTextAfterCursor(TextMirror.MEMORY, 0), -1)
    }

    /** From the app, after every change, in order but a moment late. */
    fun reported(start: Int, end: Int, markedStart: Int, markedEnd: Int) {
        if (start < 0) return
        val at = min(start, end)
        position = at
        this.end = max(start, end)
        if (text.reported(if (isChoosing && at == anchor) this.end else at)) {
            if (!isChoosing) hasSelection = start != end
            return
        }
        // The caret in the pinyin, or behind it.
        if (hasMarked && markedStart >= 0 && at in markedStart..markedEnd) return
        anchor = -1
        hasSelection = start != end
        onMoved()
        main.removeCallbacks(again)
        main.postDelayed(again, 30)
    }

    /** The own edits cannot tell what is there now. */
    private fun forget() {
        text.reset()
        main.removeCallbacks(again)
        main.postDelayed(again, 60)
    }

    // ---- writing

    fun write(s: String) {
        val connection = connection ?: return
        if (s.isEmpty()) return
        marked = ""
        anchor = -1
        hasSelection = false
        connection.commitText(s, 1)   // in place of the pinyin, if there is some
        text.wrote(s)
    }

    /** The pinyin that is being typed, in the text field; "" takes it away. */
    fun mark(s: String, caret: Int) {
        if (s == marked && (s.isEmpty() || caret == markedCaret)) return
        val connection = connection ?: return
        if (s.isEmpty()) {
            marked = ""
            connection.commitText("", 1)
            return
        }
        anchor = -1
        hasSelection = false
        connection.beginBatchEdit()
        if (s != marked) connection.setComposingText(s, 1)
        if (text.caret >= 0 && (caret < s.length || s == marked)) connection.setSelection(text.caret + caret, text.caret + caret)
        connection.endBatchEdit()
        marked = s
        markedCaret = caret
    }

    /** The caret left the pinyin: it stays as it is, and is ours no more. */
    fun letGo() {
        if (!hasMarked) return
        marked = ""
        connection?.finishComposingText()
        main.removeCallbacks(again)
        main.postDelayed(again, 60)
    }

    /** Takes [count] characters away in front of the caret, or what is selected. */
    fun delete(count: Int = 1) {
        val connection = connection ?: return
        if (hasSelection && !takesKeys) {
            hasSelection = false
            connection.commitText("", 1)
            return
        }
        val units = characters(text.before.takeLast(64 * count)).takeLast(count).sumOf { it.length }
        if (takesKeys || units == 0) {
            // Nothing known to be there: the program may still have a use for the key.
            repeat(count) { key(KeyEvent.KEYCODE_DEL) }
            if (text.isKnown && text.caret == 0) return
            return if (takesKeys) text.deletedBefore(units) else forget()
        }
        connection.deleteSurroundingText(units, 0)
        text.deletedBefore(units)
    }

    /** An empty pair, the caret in its middle. */
    fun deleteAround() {
        val connection = connection ?: return
        connection.deleteSurroundingText(1, 1)
        text.deletedAfter(1)
        text.deletedBefore(1)
    }

    /** What [body] does is one change for the app. */
    fun together(body: () -> Unit) {
        val connection = connection ?: return body()
        connection.beginBatchEdit()
        body()
        connection.endBatchEdit()
    }

    fun enter() {
        if (takesKeys) {
            key(KeyEvent.KEYCODE_ENTER)
            return
        }
        write("\n")
    }

    /** What return does here instead of a new line; null: a new line. */
    val action: Int?
        get() = when {
            takesKeys -> null
            info.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION != 0 -> null
            info.actionLabel != null -> info.actionId
            else -> (info.imeOptions and EditorInfo.IME_MASK_ACTION).takeIf { it != EditorInfo.IME_ACTION_NONE }
        }

    fun perform(action: Int) {
        connection?.performEditorAction(action)
    }

    private fun key(code: Int, meta: Int = 0) {
        val connection = connection ?: return
        val now = android.os.SystemClock.uptimeMillis()
        for (action in listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) {
            connection.sendKeyEvent(
                KeyEvent(now, now, action, code, 0, meta, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, KeyEvent.FLAG_SOFT_KEYBOARD or KeyEvent.FLAG_KEEP_TOUCH_MODE),
            )
        }
    }

    // ---- the caret

    private fun place(units: Int) {
        val to = text.caret + units
        text.moved(units)
        if (isChoosing) connection?.setSelection(min(anchor, to), max(anchor, to)) else connection?.setSelection(to, to)
        hasSelection = isChoosing && anchor != to
    }

    private val canPlace: Boolean get() = !takesKeys && text.isKnown && text.caret >= 0

    /** By characters, negative to the left. */
    fun step(count: Int) {
        if (count == 0) return
        if (hasSelection && !isChoosing && !takesKeys && position >= 0) {   // to its end, as a caret does
            hasSelection = false
            val at = if (count < 0) position else end
            connection?.setSelection(at, at)
            return forget()
        }
        if (!canPlace) return arrows(if (count < 0) KeyEvent.KEYCODE_DPAD_LEFT else KeyEvent.KEYCODE_DPAD_RIGHT, abs(count))
        val list = if (count < 0) characters(text.before.takeLast(32 * -count)).takeLast(-count) else characters(text.after.take(32 * count)).take(count)
        val units = list.sumOf { it.length }
        if (units > 0) place(if (count < 0) -units else units)
    }

    /** By lines as they are seen. */
    fun line(down: Boolean) {
        if (canPlace && (if (down) text.after else text.before).isEmpty()) return   // the focus would go elsewhere
        if (isChoosing && canPlace) return place(text.vertical(up = !down))
        arrows(if (down) KeyEvent.KEYCODE_DPAD_DOWN else KeyEvent.KEYCODE_DPAD_UP, 1)
    }

    private fun arrows(code: Int, count: Int) {
        repeat(count) { key(code) }
        forget()
    }

    fun lineStart() = if (canPlace) place(text.toLineStart) else arrows(KeyEvent.KEYCODE_MOVE_HOME, 1)
    fun lineEnd() = if (canPlace) place(text.toLineEnd) else arrows(KeyEvent.KEYCODE_MOVE_END, 1)

    fun textStart() {
        if (canPlace && text.before.length < TextMirror.MEMORY) return place(-text.before.length)
        if (isChoosing) connection?.setSelection(0, anchor) else if (!takesKeys) connection?.setSelection(0, 0)
        if (takesKeys) key(KeyEvent.KEYCODE_MOVE_HOME, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON)
        forget()
    }

    fun textEnd() {
        if (canPlace && text.after.length < TextMirror.MEMORY) return place(text.after.length)
        val shift = if (isChoosing) KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON else 0
        key(KeyEvent.KEYCODE_MOVE_END, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON or shift)
        forget()
    }

    /** From here on the arrows choose text. False: this field does not say where its caret is. */
    fun choose(): Boolean {
        if (!canPlace) return false
        anchor = text.caret
        return true
    }

    fun stopChoosing() {
        if (!isChoosing) return
        anchor = -1
        if (!hasSelection) return
        hasSelection = false
        connection?.setSelection(text.caret, text.caret)
    }

    /** What the arrows have chosen, as far as it is known, and its length. */
    val chosen: String
        get() = if (!isChoosing) "" else if (anchor < text.caret) text.before.takeLast(text.caret - anchor) else text.after.take(anchor - text.caret)
    val chosenLength: Int get() = if (isChoosing) abs(text.caret - anchor) else 0

    /** The selected text, whoever selected it. */
    fun selected(then: (String) -> Unit) {
        val connection = connection ?: return then("")
        queue.execute {
            val s = runCatching { connection.getSelectedText(0)?.toString() }.getOrNull().orEmpty()
            main.post { then(s) }
        }
    }

    /** Takes the selected text away. */
    fun cutSelection() {
        anchor = -1
        hasSelection = false
        connection?.commitText("", 1)
        forget()
    }

    // ---- everything in front of the caret

    /** Takes away everything in front of the caret and gives it to [then]. */
    fun clearBefore(then: (String) -> Unit) {
        val connection = connection ?: return
        letGo()
        if (takesKeys) {
            val line = text.before.substringAfterLast('\n')
            if (line.isNotEmpty()) delete(characters(line).size)
            return then(line)
        }
        queue.execute {
            val s = runCatching { connection.getTextBeforeCursor(MOST, 0)?.toString() }.getOrNull().orEmpty()
            main.post {
                if (connection !== this.connection || s.isEmpty()) return@post
                connection.deleteSurroundingText(s.length, 0)
                text.deletedBefore(s.length)
                then(s)
            }
        }
    }

    private companion object {
        /** An answer has to fit into one message between two programs. */
        const val MOST = 100_000
    }
}
