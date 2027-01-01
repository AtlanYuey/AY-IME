package com.atlanyuey.ayime.predict

/**
 * The text around the caret as the keyboard knows it. Asking the app means waiting for it, which a
 * slow app would make felt with every key, so the keyboard keeps count itself and asks again only
 * when the app reports a caret that none of its own edits explains. Lengths are UTF-16 units.
 */
class TextMirror {
    var before = ""
        private set
    var after = ""
        private set

    /** Where the caret is in the text of the app; -1: the app does not tell. */
    var caret = -1
        private set

    /** False until the app has told its text, and while nobody knows what is there. */
    var isKnown = false
        private set

    /** Counts the own edits: an answer of the app is good only if none was made meanwhile. */
    var edits = 0
        private set

    /** Where the caret was after the own edits that the app has not reported yet. */
    private val expected = ArrayDeque<Int>()

    /** The app says what is there. */
    fun told(before: CharSequence?, after: CharSequence?, caret: Int) {
        this.before = before?.toString().orEmpty().takeLast(MEMORY)
        this.after = after?.toString().orEmpty().take(MEMORY)
        this.caret = caret
        isKnown = before != null
        expected.clear()
    }

    fun reset() {
        before = ""
        after = ""
        caret = -1
        isKnown = false
        edits++
        expected.clear()
    }

    private fun went(by: Int) {
        edits++
        if (caret < 0) return
        caret = maxOf(0, caret + by)
        expected += caret
        if (expected.size > 64) expected.removeFirst()
    }

    fun wrote(text: String) {
        before = (before + text).takeLast(MEMORY)
        went(text.length)
    }

    fun deletedBefore(units: Int) {
        before = before.dropLast(units)
        went(-units)
    }

    fun deletedAfter(units: Int) {
        after = after.drop(units)
        edits++
    }

    /** The caret passed this many units, negative to the left. */
    fun moved(units: Int) {
        if (units < 0) {
            val passed = before.takeLast(-units)
            before = before.dropLast(passed.length)
            after = (passed + after).take(MEMORY)
        } else {
            val passed = after.take(units)
            after = after.drop(passed.length)
            before = (before + passed).takeLast(MEMORY)
        }
        went(units)
    }

    /** The app says where the caret is. False: something else than the own edits moved it. */
    fun reported(position: Int): Boolean {
        val at = expected.indexOf(position)
        if (at >= 0) {
            repeat(at + 1) { expected.removeFirst() }
            return true
        }
        return expected.isEmpty() && position == caret
    }

    // ---- where to go

    val toLineStart: Int get() = -lastLine(before).length
    val toLineEnd: Int get() = after.takeWhile { !it.isNewline() }.length

    /** One character to the left (-1) or right, in units; 0 at the end of what is known. */
    fun step(right: Boolean): Int =
        if (right) characters(after.take(32)).firstOrNull()?.length ?: 0 else -(characters(before.takeLast(32)).lastOrNull()?.length ?: 0)

    /** To the same column of the line above or below. */
    fun vertical(up: Boolean): Int {
        val column = -toLineStart
        if (up) {
            if (column >= before.length) return -before.length
            val above = lastLine(before.dropLast(column + 1)).length
            return -(column + 1 + maxOf(0, above - column))
        }
        val here = toLineEnd
        if (here >= after.length) return after.length
        val below = after.drop(here + 1).takeWhile { !it.isNewline() }.length
        return here + 1 + minOf(column, below)
    }

    /** The Chinese characters right in front of the caret, which the engine's language model looks at;
     *  none behind a comma, a number or a Latin word. */
    val chinese: String get() = chinese(before)

    /** What the small model reads. */
    val line: String get() = before.takeLast(SENSE)

    /** The letters right in front of the caret, and the text in front of them. */
    val word: String get() = before.takeLastWhile(LatinWords::isLetter)
    val front: String get() = before.dropLast(word.length)

    companion object {
        const val MEMORY = 1000
        private const val CONTEXT = 8
        private const val SENSE = 80

        fun chinese(line: String): String =
            line.takeLast(CONTEXT).takeLastWhile { it in '\u4e00'..'\u9fff' || it in '\u3400'..'\u4dbf' || it == '〇' }
    }
}
