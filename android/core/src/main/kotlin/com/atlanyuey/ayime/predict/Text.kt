package com.atlanyuey.ayime.predict

import java.text.BreakIterator

/** What a person takes for one character: an emoji is one, whatever it is made of. */
fun characters(text: String): List<String> {
    if (text.all(::standsAlone)) return text.map(Char::toString)
    val breaks = BreakIterator.getCharacterInstance()
    breaks.setText(text)
    val out = ArrayList<String>(text.length)
    var start = breaks.first()
    while (true) {
        val end = breaks.next()
        if (end == BreakIterator.DONE) return out
        out += text.substring(start, end)
        start = end
    }
}

/** How many of them there are. */
fun count(text: String): Int = if (text.all(::standsAlone)) text.length else characters(text).size

private fun standsAlone(c: Char): Boolean =
    c in '\u4e00'..'\u9fff' || (c < '\u0300' && c != '\r' && c != '\u00a9' && c != '\u00ae') || c in '\u3001'..'\u3029' || c in '\uff01'..'\uff5e'

internal fun Char.isNewline(): Boolean = this in '\n'..'\r' || this == '\u0085' || this == '\u2028' || this == '\u2029'

internal fun Char.isDigitKey(): Boolean = this in '0'..'9'
internal fun Char.isLatinKey(): Boolean = this in 'a'..'z' || this in 'A'..'Z'

/** The line that the caret is on. */
internal fun lastLine(text: String): String = text.takeLastWhile { !it.isNewline() }

internal fun String.lastPoint(): Int? = if (isEmpty()) null else codePointBefore(length)
internal fun String.withoutLastPoint(): String = if (isEmpty()) this else dropLast(Character.charCount(codePointBefore(length)))

fun isChinese(u: Int): Boolean =
    u in 0x4e00..0x9fff || u in 0x3400..0x4dbf || u == 0x3007 || u in 0xf900..0xfaff || u in 0x20000..0x3ffff
