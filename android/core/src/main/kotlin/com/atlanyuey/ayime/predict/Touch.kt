package com.atlanyuey.ayime.predict

import kotlin.math.abs
import kotlin.math.max

/**
 * When a finger that moves up or down on a key means the small character on it, and when it is
 * only a tap that slipped. Fingertips drift by up to half a key while typing fast, nearly always
 * less than a key, and people who mean a flick aim first: they are slower, move farther and
 * go straight. All lengths in dp.
 */
object Flick {
    /** Two keys closer together than this are typing, not aiming (seconds). */
    const val TYPING_INTERVAL = 0.35

    /** How far the finger has to go on a key of this height. */
    fun distance(keyHeight: Double, typing: Boolean): Double = if (typing) max(42.0, keyHeight) else max(30.0, keyHeight * 0.72)

    /** [active]: the small character is already shown; it goes away only when the finger clearly comes back. */
    fun counts(dx: Double, dy: Double, keyHeight: Double, typing: Boolean, active: Boolean = false): Boolean {
        val far = distance(keyHeight, typing)
        return if (active) abs(dy) > far * 0.6 else abs(dy) >= far && abs(dy) > abs(dx) * 1.7
    }
}

/**
 * When a touch is a tap. Whoever types fast slips, holds two fingers down at once and lifts them in
 * any order; none of that may cost a word or a letter.
 */
object Tap {
    /** A finger on something in a list that can scroll. [along]: how far it went in the direction of
     *  scrolling, [across]: in the other one. */
    fun counts(along: Double, across: Double, seconds: Double): Boolean =
        rests(along, across) || (across <= 44 && along <= 26 && seconds < 0.25)

    /** The finger lies still; the item stays pressed. */
    fun rests(along: Double, across: Double): Boolean = along <= 10 && across <= 44

    /** The system took the touch away. It did not do so because of what the finger did when that was
     *  only a short tap: then the letter was meant. */
    fun survivesCancel(moved: Double, seconds: Double): Boolean = moved <= 16 && seconds < 0.5

    /** A finger on the space bar begins to move the caret: not when it only slips in a quick tap. */
    fun dragsCaret(moved: Double, seconds: Double): Boolean = moved > 44 || (moved > 16 && seconds > 0.16)

    /** The caret could be moved, but was not: a slow tap is a space, too. */
    fun isSlowSpace(caretMoved: Boolean, seconds: Double): Boolean = !caretMoved && seconds < 0.6

    /** How far above the first row a finger still means its keys. [typing]: right after another key.
     *  [free]: nothing lies there that could be tapped. */
    fun reachesKeys(above: Double, free: Boolean, typing: Boolean, candidates: Boolean): Boolean =
        above <= 6 || (above <= 14 && (free || (typing && !candidates)))
}

/**
 * Touch areas that follow the text: the more likely a letter is, the further its key reaches.
 *
 * "Usability Guided Key-Target Resizing for Soft Keyboards" (A. Gunawardana, T. Paek, C. Meek,
 * IUI 2010): the key is the one with the highest p(touch | key) · p(key | text)^w, with a normal
 * distribution around the middle of every key for the first factor. The middle of a key is its
 * anchor and always gives that key, so any letter can be typed anywhere.
 */
object KeyTargets {
    /** [letter]: 0…25. */
    class Key(val letter: Int, val x: Double, val y: Double, val width: Double, val height: Double) {
        val midX get() = x + width / 2
        val midY get() = y + height / 2
    }

    /** Spread of the touches around the middle, and the size of the anchor, as shares of the key. */
    private const val SPREAD_X = 0.30
    private const val SPREAD_Y = 0.27
    private const val ANCHOR = 0.5

    /** Weight of the text against the finger. */
    private const val WEIGHT = 0.6

    /** Index in [keys] of the key meant by a touch at ([x], [y]); [costs] is -ln p for a…z. */
    fun key(x: Double, y: Double, keys: List<Key>, costs: DoubleArray): Int? {
        if (costs.size != 26) return null
        var best = -1
        var score = Double.POSITIVE_INFINITY
        for ((i, key) in keys.withIndex()) {
            val dx = (x - key.midX) / key.width
            val dy = (y - key.midY) / key.height
            if (abs(dx) < ANCHOR / 2 && abs(dy) < ANCHOR / 2) return i
            if (abs(dx) >= 1.2 || abs(dy) >= 1.2) continue
            val sx = dx / SPREAD_X
            val sy = dy / SPREAD_Y
            val s = (sx * sx + sy * sy) / 2 + WEIGHT * costs[key.letter]
            if (s < score) {
                score = s
                best = i
            }
        }
        return best.takeIf { it >= 0 }
    }
}

/**
 * Which letter probably comes next, in pinyin and in English (es_letters.bin: Spanish): the language
 * model behind the touch areas. Data: `letters.bin`, made by tools/predict/build_predict.py:
 * "AYLM", UInt32 version, UInt32 size of the pinyin table, pinyin table, English table. A table is a
 * UInt32 count and, sorted by code, 30 bytes per context: UInt32 code and 26 bytes of -32·ln p.
 */
class LetterModel private constructor(private val bytes: ByteArray, private val pinyin: Table, private val words: Table) {
    enum class Language { PINYIN, WORDS }

    private class Table(val start: Int, val count: Int)

    /** -ln p for a…z after [typed]: the letters of the word or pinyin so far. */
    fun costs(typed: String, language: Language): DoubleArray? {
        val table = if (language == Language.PINYIN) pinyin else words
        var context = ("^" + typed.lowercase().filter { it in 'a'..'z' }).takeLast(3)
        while (true) {
            val at = find(context.fold(0) { code, c -> code * 28 + if (c == '^') 1 else c.code - 95 }, table)
            if (at >= 0) return DoubleArray(26) { (bytes[at + it].toInt() and 0xff) / 32.0 }
            if (context.isEmpty()) return null
            context = context.drop(1)
        }
    }

    private fun find(code: Int, table: Table): Int {
        var low = 0
        var high = table.count
        while (low < high) {
            val middle = (low + high) / 2
            val at = table.start + middle * 30
            val here = word(bytes, at)
            if (here == code) return at + 4
            if (here < code) low = middle + 1 else high = middle
        }
        return -1
    }

    companion object {
        fun read(b: ByteArray): LetterModel? {
            if (b.size <= 16 || !b.copyOf(5).contentEquals("AYLM\u0001".toByteArray())) return null
            val first = 12
            val second = 12 + word(b, 8)
            if (second < first || second + 4 > b.size) return null
            val pinyin = Table(first + 4, word(b, first))
            val words = Table(second + 4, word(b, second))
            if (pinyin.start + pinyin.count * 30 > second || words.start + words.count * 30 > b.size) return null
            return LetterModel(b, pinyin, words)
        }

        private fun word(b: ByteArray, i: Int): Int =
            (b[i].toInt() and 0xff) or (b[i + 1].toInt() and 0xff shl 8) or (b[i + 2].toInt() and 0xff shl 16) or (b[i + 3].toInt() and 0xff shl 24)
    }
}

/**
 * v and a calculation, a date or a code point (data/rime/lua/ay_modes.lua): the digits and signs of
 * the number page and of the swipes belong to it, they do not end it.
 */
object ModeKeys {
    private val plain = mapOf(
        '×' to '*', '÷' to '/', '（' to '(', '）' to ')', '：' to ':', '。' to '.', '－' to '-', '＋' to '+', '＝' to '=', '％' to '%',
    )

    private fun Char.isHex() = this in '0'..'9' || this in 'a'..'f' || this in 'A'..'F'

    /** [input] is what the engine holds: it may go on with digits. */
    fun isOpen(input: String): Boolean {
        if (!input.startsWith('v')) return false
        val rest = input.drop(1)
        val first = rest.firstOrNull() ?: return true
        if (!first.isLetter() || '(' in rest || rest == "u") return true
        val code = rest.drop(1)
        return first == 'u' && code.all { it.isHex() || it == '+' } && code.any { it.isDigitKey() || it == '+' }
    }

    /** The key for [text] behind [input]; null: it is ordinary text. */
    fun key(text: String, input: String): Char? {
        if (text.length != 1 || !isOpen(input)) return null
        val c = plain[text[0]] ?: text[0]
        val fits = when {
            c.code >= 0x80 -> false
            input.getOrNull(1) == 'u' && '(' !in input -> c.isHex() || (c == '+' && input == "vu")
            input == "v" -> c.isDigitKey() || c in "-+(."
            else -> c.isDigitKey() || c in "-+*/^%().:="
        }
        return c.takeIf { fits }
    }
}
