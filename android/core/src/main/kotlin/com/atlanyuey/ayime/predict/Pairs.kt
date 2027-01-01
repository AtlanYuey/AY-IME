package com.atlanyuey.ayime.predict

/**
 * Paired symbols: 《 gives 《》 with the caret in between, 》 in front of a 》 steps over it, and
 * deleting in an empty pair takes both halves.
 */
object Pairs {
    private val table = listOf(
        '“' to '”', '‘' to '’', '《' to '》', '〈' to '〉', '（' to '）', '【' to '】',
        '「' to '」', '『' to '』', '〔' to '〕', '〖' to '〗', '［' to '］', '｛' to '｝',
        '(' to ')', '[' to ']', '{' to '}', '"' to '"',
    )

    fun closeOf(open: Char): Char? = table.firstOrNull { it.first == open }?.second
    fun openOf(close: Char): Char? = table.firstOrNull { it.second == close }?.first

    sealed interface Edit {
        /** The symbol alone. */
        data object Plain : Edit

        /** The symbol, and [close] behind the caret. */
        data class Pair(val close: Char) : Edit

        /** Over the closing symbol that is already there. */
        data object Step : Edit
    }

    /** [before] and [after]: the text around the caret; only its own line counts. */
    fun plan(symbol: Char, before: String, after: String): Edit {
        val line = lastLine(before)
        val rest = after.takeWhile { !it.isNewline() }
        val open = openOf(symbol)
        if (open != null && open != symbol) {
            return if (rest.firstOrNull() == symbol && balance(line, open, symbol) > 0) Edit.Step else Edit.Plain
        }
        val close = closeOf(symbol) ?: return Edit.Plain
        // More closed than opened: only the opening one was missing.
        val closes = maxOf(0, -lowest(rest, symbol, close))
        return if (closes > maxOf(0, balance(line, symbol, close))) Edit.Plain else Edit.Pair(close)
    }

    /** The caret is between the halves of an empty pair. */
    fun isEmpty(before: String, after: String): Boolean {
        val open = before.lastOrNull() ?: return false
        return after.isNotEmpty() && closeOf(open) == after[0]
    }

    /** A text such as （） that is typed as a whole, with the caret going into it. */
    fun isPair(text: String): Boolean = text.length == 2 && closeOf(text[0]) == text[1]

    /** How many [open] are open at the end of [text]. */
    private fun balance(text: String, open: Char, close: Char): Int {
        var depth = 0
        for (c in text) if (c == open) depth++ else if (c == close && depth > 0) depth--
        return depth
    }

    /** The deepest point below zero: how many that were opened earlier [text] closes. */
    private fun lowest(text: String, open: Char, close: Char): Int {
        var depth = 0
        var low = 0
        for (c in text) {
            if (c == open) depth++ else if (c == close) depth--
            low = minOf(low, depth)
        }
        return low
    }
}
