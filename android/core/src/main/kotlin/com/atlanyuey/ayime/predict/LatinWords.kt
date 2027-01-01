package com.atlanyuey.ayime.predict

/**
 * Spanish: the words that begin with what was typed, the accents that were left out, and what comes
 * next. Tables made by tools/latin/build_spanish.py. ios/Shared/Predict/LatinWords.swift and
 * windows/server/Latin.cpp do exactly the same; tools/latin/cases.txt keeps them together.
 */
class LatinWords(private val b: ByteArray, private val next: NextWords) {
    /** [replaces]: Space writes the first item in place of what was typed: only its accents were missing. */
    data class Offer(val items: List<String> = emptyList(), val replaces: Boolean = false)

    private class Found(val word: String, val score: Int, val whole: Boolean)

    /** Suggestions for [typed], the letters in front of the caret; [line] is the text in front of them. */
    fun offer(typed: String, line: String): Offer {
        val key = fold(typed)
        if (key == null || key.isEmpty()) return Offer()
        val expected = sentence(line)?.let(::continuations).orEmpty()
        val low = typed.lowercase()
        var found = beginning(key, low, expected)
        val own = found.firstOrNull { it.whole && it.word == low }
        found = found.filter { it.word != low && it.score != 0 }
        val items = ArrayList<String>()
        var replaces = false
        val best = found.firstOrNull()
        if (best != null && best.whole && (own == null || best.score - own.score >= CLEARLY)) {
            replaces = true
            items += best.word
            found = found.drop(1)
        }
        items += typed
        if (own == null && !replaces && key.size > 2) items += corrections(key).take(if (found.isEmpty()) 5 else 2)
        for (f in found) if (f.word !in items) items += f.word
        val shown = LinkedHashSet<String>()
        for (item in items) if (shown.size < LIMIT) shown += if (item == typed) typed else shape(item, typed)
        return Offer(shown.toList(), replaces && shown.first() != typed)
    }

    // ---- what comes next

    /** Words that often follow the end of [line]. Nothing right behind a letter, a comma or a number. */
    fun follow(line: String): List<String> {
        val words = sentence(line)
        if (words == null || (line.isNotEmpty() && isLetter(line.last()))) return emptyList()
        val found = continuations(words).take(LIMIT)
        return if (words.isEmpty()) found.map(::capital) else found
    }

    /** The last two words of the sentence at the end of [line], fewer at its beginning; null if what
     *  comes before cannot be followed. */
    private fun sentence(line: String): List<String>? {
        val words = ArrayDeque<String>()
        var end = line.length
        while (end > 0) {
            var start = end
            while (start > 0 && isLetter(line[start - 1])) start--
            if (start < end) {
                words.addFirst(line.substring(start, end).lowercase())
                if (words.size == 2) return words
                end = start
                continue
            }
            val c = line[end - 1]
            if (c != ' ' && c != '\u00a0') {
                if (c in ".!?¿¡\n…") return words
                // Behind a comma, a number or another script: nothing to go by, but the words behind it count.
                return words.takeIf { it.isNotEmpty() }
            }
            end--
        }
        return words
    }

    private fun continuations(words: List<String>): List<String> {
        val keys = when (words.size) {
            0 -> listOf("^")
            1 -> listOf("^ " + words[0], words[0])
            else -> listOf(words[0] + " " + words[1], words[1])
        }
        return keys.flatMap(next::continuations).distinct()
    }

    // ---- the table

    private class Line(val start: Int, val end: Int, val score: Int, val whole: Boolean)

    /** All words that begin with [key], best first. Accents that were typed have to be there. */
    private fun beginning(key: ByteArray, typed: String, expected: List<String>): List<Found> {
        // The best few; the table is in order, so equal ones stay that way.
        val best = ArrayList<Line>()
        val keep = 24
        var at = lowerBound(key)
        while (at < b.size) {
            var end = at
            var letters = 0
            var fits = true
            while (b[end] != TAB) {
                val value = letter(end)
                if (letters < key.size) {
                    if (plain(value) != key[letters].toInt()) {
                        fits = false
                        break
                    }
                    // á was typed: not a. An accent that is in the word only may have been left out.
                    if (typed[letters].code > 0x7f && typed[letters].code != lower(value)) fits = false
                }
                letters++
                end += if (value > 0x7f) 2 else 1
            }
            if (letters < key.size) break   // past the last one
            val whole = letters == key.size
            val score = (b[end + 1].toInt() and 0xff) - 33 + if (whole) 40 else 0
            if (fits && (score > 0 || whole) && (best.size < keep || score > best.last().score || expected.isNotEmpty())) {
                var total = score
                if (expected.isNotEmpty()) {
                    val rank = expected.indexOf(b.decodeToString(at, end))
                    if (rank >= 0) total += maxOf(4, 30 - rank * 3)
                }
                if (best.size < keep || total > best.last().score) {
                    val place = best.indexOfFirst { it.score < total }.let { if (it < 0) best.size else it }
                    best.add(place, Line(at, end, total, whole))
                    if (best.size > keep) best.removeAt(best.size - 1)
                }
            }
            at = end + 3
        }
        // Words that are never offered still count as words.
        return best.map { Found(b.decodeToString(it.start, it.end), if (b[it.end + 1].toInt() == 33) 0 else it.score, it.whole) }
    }

    /** Words one slip away from [key]: a letter too many, missing, wrong or two of them swapped. */
    private fun corrections(key: ByteArray): List<String> {
        val tried = hashSetOf(key.decodeToString())
        val found = ArrayList<Pair<String, Int>>()
        fun attempt(other: ByteArray, bonus: Int) {
            if (!tried.add(other.decodeToString())) return
            val (word, score) = bestWord(other) ?: return
            if (score > 14) found += word to score + bonus
        }
        for (i in key.indices) {
            if (i + 1 < key.size) {   // fingers in the wrong order
                val swapped = key.copyOf()
                swapped[i] = key[i + 1]
                swapped[i + 1] = key[i]
                attempt(swapped, 8)
            }
            for (near in NEIGHBOURS[key[i] - 97]) {
                val other = key.copyOf()
                other[i] = near.code.toByte()
                attempt(other, 6)
            }
            attempt(key.copyOfRange(0, i) + key.copyOfRange(i + 1, key.size), if (i > 0 && key[i] == key[i - 1]) 8 else 0)
            for (c in 97..122) {
                val more = key.copyOfRange(0, i + 1) + c.toByte() + key.copyOfRange(i + 1, key.size)
                attempt(more, if (c == key[i].toInt()) 6 else 2)
            }
        }
        return found.sortedByDescending { it.second }.map { it.first }
    }

    /** The most common word with exactly these letters. */
    private fun bestWord(key: ByteArray): Pair<String, Int>? {
        var at = lowerBound(key)
        var best: Pair<String, Int>? = null
        while (at < b.size) {
            var end = at
            while (b[end] != TAB) end++
            if (compare(at, key) != 0) break
            val score = (b[end + 1].toInt() and 0xff) - 33
            if (score > (best?.second ?: 0)) best = b.decodeToString(at, end) to score
            at = end + 3
        }
        return best
    }

    /** Start of the first line whose word is not before [key]. */
    private fun lowerBound(key: ByteArray): Int {
        var low = 0
        var high = b.size
        while (low < high) {
            var line = (low + high) ushr 1
            while (line > low && b[line - 1] != NEWLINE) line--
            if (compare(line, key) < 0) {
                while (b[line] != NEWLINE) line++
                low = line + 1
            } else {
                high = line
            }
        }
        return low
    }

    private fun compare(line: Int, key: ByteArray): Int {
        var at = line
        var i = 0
        while (b[at] != TAB) {
            if (i >= key.size) return 1
            val value = letter(at)
            val c = plain(value).let { if (it < 0) 0xff else it }
            if (c != key[i].toInt()) return if (c < key[i]) -1 else 1
            at += if (value > 0x7f) 2 else 1
            i++
        }
        return if (i < key.size) -1 else 0
    }

    /** Two bytes long if it is above 0x7f. */
    private fun letter(at: Int): Int = if (b[at].toInt() and 0xff == 0xc3) (b[at + 1].toInt() and 0xff) + 0x40 else b[at].toInt() and 0xff

    companion object {
        /** This much more common than the word as it was typed: "año" and not "ano". */
        private const val CLEARLY = 22
        const val LIMIT = 9
        private const val TAB = '\t'.code.toByte()
        private const val NEWLINE = '\n'.code.toByte()

        private val NEIGHBOURS = listOf(
            "qwsz", "vghn", "xdfv", "serfcx", "wsdr", "drtgvc", "ftyhbv", "gyujnb", "ujko", "huikmn", "jiolm", "kop",
            "njk", "bhjm", "iklp", "ol", "wa", "edft", "awedxz", "rfgy", "yhji", "cfgb", "qase", "zsdc", "tghu", "asx",
        )

        /** One byte per letter: without capitals, á é í ó ú ü as vowels, ñ as n. null for anything else. */
        fun fold(text: String): ByteArray? {
            val out = ByteArray(text.length)
            for ((i, c) in text.withIndex()) out[i] = plain(c.code).also { if (it < 0) return null }.toByte()
            return out
        }

        private fun plain(u: Int): Int = when (u) {
            in 0x61..0x7a -> u
            in 0x41..0x5a -> u + 32
            0xe1, 0xc1 -> 0x61
            0xe9, 0xc9 -> 0x65
            0xed, 0xcd -> 0x69
            0xf3, 0xd3 -> 0x6f
            0xfa, 0xda, 0xfc, 0xdc -> 0x75
            0xf1, 0xd1 -> 0x6e
            else -> -1
        }

        fun isLetter(c: Char): Boolean = plain(c.code) >= 0

        private fun lower(u: Int) = if (u in 0x41..0x5a || u in 0xc0..0xde) u + 32 else u

        /** Capitals as in [typed]; names keep their own. */
        fun shape(word: String, typed: String): String = when {
            typed.isEmpty() || !typed[0].isUpperCase() -> word
            typed.length > 1 && typed == typed.uppercase() -> word.uppercase()
            else -> capital(word)
        }

        fun capital(word: String): String = word.replaceFirstChar { it.uppercaseChar() }
    }
}
