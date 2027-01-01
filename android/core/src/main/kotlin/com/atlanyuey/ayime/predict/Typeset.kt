package com.atlanyuey.ayime.predict

/**
 * Automatic typesetting: what is written gets the form that Chinese text should have, by what is in
 * front of it. 我有 3 辆汽车 with spaces, …… for 。。。, no space in front of ，. Only what is being typed
 * and the signs right in front of it are touched, never earlier text.
 * The same as ios/Shared/Predict/Typeset.swift and windows/common/Typeset.h; shared/typeset/cases.txt
 * holds the examples for all three.
 */
object Typeset {
    /** Stands for a space that was added, until the text is written ([AddedSpaces.take]). Both marks
     *  are noncharacters of Unicode: no text of the user can hold one. */
    const val MARK = '\uFDD0'

    /** At the beginning of a text: the character in front of the caret is taken back first. */
    const val BACK = '\uFDD1'

    enum class Kind {
        /** The character of one key while typing Chinese. */
        KEY,

        /** From the engine or the bar, or letters that are taken as they are. */
        WORD,

        /** The character of one key while typing another language: only spaces for it. */
        RAW,
    }

    /** [text] as it should be written behind [before]. [gap]: false where the user has taken the space away. */
    fun fit(text: String, before: String, kind: Kind, gap: Boolean = true): String {
        if (text.isEmpty()) return text
        val line = lastLine(before).takeLast(80)
        if (kind != Kind.RAW) {
            if (text.length == 1) sign(text[0], line)?.let { return it }
            if (text[0] in CLOSING && line.endsWith(' ')) {
                val front = line.dropLast(1).lastPoint()
                if (front != null && (isLatin(front) || isChinese(front))) return BACK + text
            }
            if (kind == Kind.WORD) wideComma(text, line)?.let { return it }
        }
        val inner = if (kind == Kind.WORD) date(text) else text
        return if (gap && needsGap(line, text, kind)) MARK + inner else inner
    }

    class Settled(val backs: Int, val text: String)

    /** How many characters are taken back first, and the text that is written then. */
    fun settle(text: String): Settled {
        var backs = 0
        val out = StringBuilder()
        for (c in text) {
            if (c != BACK) out.append(c) else if (out.isEmpty()) backs++ else out.setLength(out.length - 1)
        }
        return Settled(backs, out.toString())
    }

    /** The text without marks, as it stands in the document. */
    fun plain(text: String): String = settle(text).text.replace(MARK, ' ')

    /** The ellipsis has six dots and the dash is two characters long. */
    private fun sign(c: Char, line: String): String? {
        val twoBack = "$BACK$BACK"
        return when (c) {
            '。' -> when {
                line.endsWith("……。。") -> twoBack   // more of the same dots
                line.endsWith("。。") && !line.endsWith("。。。") -> "$twoBack……"
                else -> null
            }
            '.' -> {
                val front = if (line.endsWith("..")) line.dropLast(2).lastPoint() else null
                if (front != null && (isChinese(front) || front.toChar() in CLOSING)) "$twoBack……" else null
            }
            '…' -> if (line.endsWith("……")) "" else if (line.endsWith('…')) null else "……"
            '—' -> when {
                line.endsWith("——") -> ""
                line.isEmpty() -> "——"
                line.last().isDigitKey() || line.last() == '—' -> null
                else -> "——"
            }
            '-' -> {
                val front = if (line.endsWith('-')) line.dropLast(1).lastPoint() else null
                if (front != null && isChinese(front)) "$BACK——" else null
            }
            else -> null
        }
    }

    private const val CLOSING = "，。！？；：、"

    /** 买了3,然后: behind a number the engine keeps , and : narrow for 1,000 and 12:30. Chinese follows,
     *  so it was a comma of the sentence. */
    private fun wideComma(text: String, line: String): String? {
        val wide = when (text[0]) { ',' -> '，'; ':' -> '：'; else -> return null }
        if (text.length < 2 || !isChinese(text.codePointAt(1))) return null
        if (line.isEmpty() || !line.last().isDigitKey() || line.codePoints().noneMatch(::isChinese)) return null
        return wide + text.drop(1)
    }

    private fun needsGap(line: String, text: String, kind: Kind): Boolean {
        val last = line.lastPoint() ?: return false
        val first = text.codePointAt(0)
        if (isChinese(last)) {
            if (!isLatin(first)) return false
            if (line.endsWith("月影")) {   // 月影Atlan is a name
                val typed = text.lowercase()
                if (typed == "a" || typed.startsWith("atlan")) return false
            }
            // T恤, U盘: the letter is part of a Chinese word.
            return !(isLetter(first) && text.length > 1 && isChinese(text.codePointAt(1)))
        }
        if (isChinese(first)) {
            if (!endsLatin(line)) return false
            // … also when both halves were typed one after the other.
            if (isLetter(last) && line.withoutLastPoint().lastPoint()?.let(::isLatin) != true) {
                return first.toChar() != '型' && (last.toChar().uppercase() + String(Character.toChars(first))) !in ONE_WORD
            }
            return true
        }
        return kind == Kind.WORD && isDigit(last) && text in UNITS && isNumber(line)
    }

    private val ONE_WORD = setOf(
        "A股", "B股", "H股", "N股", "K歌", "K线", "T恤", "T台", "U盘", "X光", "B超", "Q群", "Q币", "Q弹", "Q版",
        "P图", "V领", "C位", "D盘", "C盘", "E盘", "F盘",
    )

    /** Between a number and its unit stands a space as well, but not before ° ℃ %. */
    private val UNITS = setOf(
        "kg", "g", "mg", "km", "m", "cm", "mm", "nm", "L", "mL", "ml", "km/h", "m/s", "mAh", "mA", "A", "V", "W", "kW", "kWh",
        "KB", "MB", "GB", "TB", "Hz", "kHz", "MHz", "GHz", "Mbps", "Gbps", "dB",
    )

    /** 2026年12月31日 in one piece gets the spaces it would have if it were typed. */
    private fun date(text: String): String {
        if ((0 until text.length - 1).none { text[it].isDigitKey() && text[it + 1] in "年月日号时点分秒" }) return text
        return buildString {
            for ((i, c) in text.withIndex()) {
                if (i > 0) {
                    val before = text[i - 1]
                    if (before.isDigitKey() && isChinese(c.code) || isChinese(before.code) && c.isDigitKey()) append(MARK)
                }
                append(c)
            }
        }
    }

    /** The line ends with a letter or a digit, or with a sign that belongs to them: 50%, 30℃, C++. */
    private fun endsLatin(line: String): Boolean =
        line.trimEnd('%', '‰', '°', '℃', '℉', '㎡', '+', '#').lastPoint()?.let(::isLatin) ?: false

    /** The digits at the end are a number and not part of a name such as iPhone15. */
    private fun isNumber(line: String): Boolean =
        line.trimEnd { it.isDigitKey() || it == '.' || it == ',' }.lastPoint()?.let { !isLatin(it) } ?: true

    private fun isDigit(u: Int) = u in 0x30..0x39
    private fun isLetter(u: Int) = u in 0x41..0x5a || u in 0x61..0x7a || (u in 0xc0..0x24f && u != 0xd7 && u != 0xf7)
    private fun isLatin(u: Int) = isDigit(u) || isLetter(u)
}

/** The spaces in front of the caret that typesetting added, and the places where the user did not want one. */
class AddedSpaces {
    /** How many characters stand behind each space, up to the next one. */
    private val runs = ArrayDeque<Int>()
    private val unwanted = ArrayDeque<String>()

    /** Puts the spaces into [text] and remembers them. */
    fun take(text: String): String {
        for ((i, part) in text.split(Typeset.MARK).withIndex()) {
            if (i > 0) runs += count(part) else if (runs.isNotEmpty()) runs[runs.size - 1] += count(part)
        }
        while (runs.size > 32) runs.removeFirst()
        return text.replace(Typeset.MARK, ' ')
    }

    /** One character is deleted. True: it was the only one behind an added space, which goes as well. */
    fun deleted(): Boolean {
        val last = runs.lastOrNull() ?: return false
        if (last > 1) {
            runs[runs.size - 1] = last - 1
            return false
        }
        runs.removeLast()
        return last == 1
    }

    /** The caret went elsewhere. */
    fun forget() = runs.clear()

    /** The user deleted the space behind [line]: none will be added there again. */
    fun decline(line: String) {
        val place = line.takeLast(12)
        if (place in unwanted) return
        unwanted += place
        if (unwanted.size > 16) unwanted.removeFirst()
    }

    /** Whether a space may be added behind [line]. */
    fun wanted(line: String): Boolean {
        if (line.isEmpty()) unwanted.clear()   // a new text
        return line.takeLast(12) !in unwanted
    }
}
