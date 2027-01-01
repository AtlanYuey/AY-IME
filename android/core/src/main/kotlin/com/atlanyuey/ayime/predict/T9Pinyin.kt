package com.atlanyuey.ayime.predict

/**
 * 九键 helpers: maps syllables to digit codes and offers the syllables that
 * match the digits typed so far, for the list on the left of the keypad.
 */
object T9Pinyin {
    val letters: Map<Char, String> = mapOf(
        '2' to "abc", '3' to "def", '4' to "ghi", '5' to "jkl", '6' to "mno", '7' to "pqrs", '8' to "tuv", '9' to "wxyz",
    )
    private val digits: Map<Char, Char> = letters.flatMap { (digit, all) -> all.map { it to digit } }.toMap()

    fun code(syllable: String): String = syllable.mapNotNull(digits::get).joinToString("")

    /** Syllables grouped by digit code. */
    private val byCode: Map<String, List<String>> by lazy { PinyinSyllables.all.groupBy(::code) }
    private val longest = 6

    /** The first run of 2…9 in the raw input: the part still waiting for a spelling. */
    private fun digitRun(input: String): IntRange? {
        val start = input.indexOfFirst { it in '2'..'9' }
        if (start < 0) return null
        var end = start
        while (end < input.length && input[end] in '2'..'9') end++
        return start until end
    }

    /** Syllables that the digits begin with, longest first, then single letters. */
    fun choices(input: String): List<String> {
        val run = digitRun(input) ?: return emptyList()
        val typed = input.substring(run)
        val result = LinkedHashSet<String>()
        for (length in minOf(typed.length, longest) downTo 1) byCode[typed.take(length)]?.let(result::addAll)
        letters[typed[0]]?.forEach { result += it.toString() }
        return result.toList()
    }

    /** Replaces the digits that spell [syllable] with the letters themselves.
     *  A separator keeps the choice apart from letters that come before it. */
    fun apply(syllable: String, input: String): String? {
        val run = digitRun(input) ?: return null
        val needed = code(syllable).length
        if (needed == 0 || run.count() < needed) return null
        val front = input.substring(0, run.first)
        val gap = if (front.isNotEmpty() && front.last().isLetter()) "'" else ""
        return front + gap + syllable + input.substring(run.first + needed)
    }

    /** Punctuation shown in the side list while nothing is being typed. */
    val idlePunctuation = listOf("，", "。", "？", "！", "、", "：", "；", "…", "～", "@")
}
