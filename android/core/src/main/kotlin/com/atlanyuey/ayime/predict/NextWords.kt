package com.atlanyuey.ayime.predict

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import kotlinx.serialization.Serializable

/**
 * Likely continuations of a word, from the dictionaries (`next_words.tsv`, made by
 * tools/predict/build_predict.py): lines of "word<TAB>next next …", sorted by bytes. The file is
 * mapped, not loaded.
 */
class NextWords(private val data: ByteBuffer) {
    private val size = data.limit()

    /** What follows [text], for its longest ending in the table first. */
    fun after(text: String, limit: Int = 12): List<String> {
        val tail = characters(text.takeLast(16)).takeLast(5)
        val found = LinkedHashSet<String>()
        for (start in tail.indices) {
            for (word in continuations(tail.drop(start).joinToString(""))) {
                found += word
                if (found.size == limit) return found.toList()
            }
            // The last character alone says little once a longer ending is known.
            if (found.size >= 5) break
        }
        return found.toList()
    }

    fun continuations(word: String): List<String> {
        val key = word.toByteArray()
        if (key.isEmpty()) return emptyList()
        var low = 0
        var high = size
        while (low < high) {
            var line = (low + high) ushr 1
            while (line > low && data[line - 1] != NEWLINE) line--
            var end = line
            while (end < size && data[end] != NEWLINE) end++
            val order = compare(line, end, key)
            if (order == 0) return text(line + key.size + 1, end).split(' ').filter(String::isNotEmpty)
            if (order < 0) low = end + 1 else high = line
        }
        return emptyList()
    }

    private fun text(from: Int, to: Int): String {
        if (to <= from) return ""
        val bytes = ByteArray(to - from) { data[from + it] }
        return bytes.decodeToString()
    }

    /** The word of the line against [key]: negative if it comes before. */
    private fun compare(line: Int, end: Int, key: ByteArray): Int {
        var i = 0
        while (line + i < end && data[line + i] != TAB) {
            if (i >= key.size) return 1
            val order = (data[line + i].toInt() and 0xff) - (key[i].toInt() and 0xff)
            if (order != 0) return order
            i++
        }
        return if (i < key.size) -1 else 0
    }

    companion object {
        private const val NEWLINE = '\n'.code.toByte()
        private const val TAB = '\t'.code.toByte()

        fun open(file: File): NextWords? = runCatching {
            RandomAccessFile(file, "r").use { NextWords(it.channel.map(FileChannel.MapMode.READ_ONLY, 0, it.length())) }
        }.getOrNull()?.takeIf { it.size > 0 }

        /** The words of the small model, which has read the whole text, and those of the table in one list.
         *  A word that both have goes ahead; the model counts more (measured with tools/sense). */
        fun merge(model: List<String>, table: List<String>): List<String> {
            val worth = LinkedHashMap<String, Double>()
            for ((list, weight) in listOf(model to 1.0, table to 0.7)) {
                for ((place, word) in list.withIndex()) worth[word] = (worth[word] ?: 0.0) + weight / (3 + place)
            }
            return worth.entries.sortedByDescending { it.value }.map { it.key }
        }
    }
}

/** What the user typed after what, on this device only. */
@Serializable
class WordHistory(private val after: MutableMap<String, List<Entry>> = HashMap()) {
    @Serializable
    data class Entry(val word: String, val count: Int, val time: Double)

    val size get() = after.size
    fun entries(previous: String): List<Entry> = after[previous].orEmpty()

    fun learn(word: String, previous: String, now: Double) {
        if (!isWord(word) || !isWord(previous)) return
        val old = after[previous].orEmpty()
        val entry = Entry(word, (old.firstOrNull { it.word == word }?.count ?: 0) + 1, now)
        val list = (old.filter { it.word != word } + entry)
            .sortedWith(compareByDescending<Entry> { it.count }.thenByDescending { it.time }).toMutableList()
        if (list.size > 8) {   // the newest stays, or nothing new would ever get in
            list.removeAt(if (list.last().word == word) list.size - 2 else list.size - 1)
        }
        after[previous] = list
        if (after.size > MAX_WORDS) {
            after.entries.sortedBy { e -> e.value.maxOfOrNull { it.time } ?: 0.0 }.take(MAX_WORDS / 10).map { it.key }.forEach(after::remove)
        }
    }

    /** Words the user chose at least twice after [previous]; [rest] also gives the others. */
    fun words(previous: String, rest: Boolean = false): List<String> =
        entries(previous).filter { rest || it.count > 1 }.map { it.word }

    companion object {
        const val MAX_WORDS = 1500
        private const val MAX_LENGTH = 8

        fun isWord(text: String): Boolean = text.isNotEmpty() && text.length <= MAX_LENGTH && text.all { it in '\u4e00'..'\u9fff' }
    }
}

/** Emoji and faces that go with a word (`data/rime/ay_faces.txt`, also used by lua/ay_symbols.lua). */
class Faces(text: String) {
    private val table = HashMap<String, List<String>>()

    init {
        for (line in text.lineSequence()) {
            if (line.startsWith("#")) continue
            val parts = line.split('\t').filter(String::isNotEmpty)
            if (parts.size < 2) continue
            for (word in parts[0].split(' ')) if (word.isNotEmpty()) table[word] = parts.drop(1)
        }
    }

    fun after(word: String): List<String> = table[word].orEmpty()
}
