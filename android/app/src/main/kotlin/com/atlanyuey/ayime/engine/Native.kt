package com.atlanyuey.ayime.engine

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** A candidate; [index] counts from the first one of all. */
data class Candidate(val index: Int, val text: String, val comment: String = "")

/** What is being typed. */
data class Snapshot(
    /** The letters as they were typed, and as they are shown. */
    val input: String = "",
    val preedit: String = "",
    /** In [preedit]. */
    val caret: Int = 0,
    val candidates: List<Candidate> = emptyList(),
    val highlighted: Int = 0,
    val hasMore: Boolean = false,
) {
    val isComposing: Boolean get() = input.isNotEmpty()
}

/**
 * The C++ side (cpp/ayime.cpp): librime and the small language model. librime keeps global state,
 * so only [Engine] and [Builder] talk to it, from one thread at a time.
 */
internal object Native {
    init {
        System.loadLibrary("ayime")
    }

    external fun setUp(shared: ByteArray, user: ByteArray, logs: ByteArray, build: ByteArray, version: ByteArray, name: ByteArray)
    external fun open()
    external fun close()
    external fun compile(): Boolean
    external fun mergeWords(): Boolean
    external fun createSession(): Long
    external fun destroySession(session: Long)
    external fun selectSchema(session: Long, id: ByteArray)
    external fun currentSchema(session: Long): ByteArray
    external fun processKey(session: Long, code: Int, mask: Int): Boolean
    external fun takeCommit(session: Long): ByteArray?
    external fun clear(session: Long)
    external fun setInput(session: Long, text: ByteArray)
    external fun setProperty(session: Long, name: ByteArray, value: ByteArray)
    external fun setOption(session: Long, name: ByteArray, on: Boolean)
    external fun selectCandidate(session: Long, index: Int): Boolean
    external fun deleteCandidate(session: Long, index: Int): Boolean
    external fun candidates(session: Long, from: Int, limit: Int): ByteArray
    external fun snapshot(session: Long, limit: Int): ByteArray

    external fun senseOpen(model: ByteArray, answers: ByteArray): Boolean
    external fun senseClose()
    external fun senseFollow(line: ByteArray)
    external fun senseRead(before: ByteArray)
    external fun senseNext(before: ByteArray): ByteArray?
    external fun senseTime(): Float

    /** Reads what `Writer` in ayime.cpp wrote. */
    class Parcel(bytes: ByteArray) {
        private val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.nativeOrder())
        fun number(): Int = buffer.getInt()
        fun bytes(): ByteArray = ByteArray(buffer.getInt()).also { buffer.get(it) }
        fun text(): String = bytes().decodeToString()

        fun candidates(): Pair<List<Candidate>, Boolean> {
            val more = number() != 0
            return List(number()) { Candidate(number(), text(), text()) } to more
        }
    }

    fun setUp(build: java.io.File, name: String) = setUp(
        Folders.rimeShared.utf8(), Folders.rimeUser.utf8(), Folders.logs.utf8(), build.utf8(),
        com.atlanyuey.ayime.BuildConfig.VERSION_NAME.encodeToByteArray(), name.encodeToByteArray(),
    )

    fun read(session: Long, limit: Int): Snapshot {
        val parcel = Parcel(snapshot(session, limit))
        val input = parcel.text()
        val preedit = parcel.bytes()
        val caret = parcel.number().coerceIn(0, preedit.size)
        val highlighted = parcel.number()
        val (candidates, more) = parcel.candidates()
        return Snapshot(input, preedit.decodeToString(), preedit.decodeToString(0, caret).length, candidates, highlighted, more)
    }
}

internal fun java.io.File.utf8(): ByteArray = path.encodeToByteArray()

/** Keysyms of X11, as librime knows the keys. Printable ASCII has its own codes. */
object RimeKey {
    const val BACKSPACE = 0xff08
    const val LEFT = 0xff51
    const val RIGHT = 0xff53
    const val SPACE = 0x20

    fun code(c: Char): Int? = c.code.takeIf { it in 0x20..0x7e }
}
