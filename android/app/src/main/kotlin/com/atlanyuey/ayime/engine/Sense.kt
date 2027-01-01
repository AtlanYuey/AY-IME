package com.atlanyuey.ayime.engine

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.util.concurrent.Executors

/**
 * The small language model that reads the whole text in front of the caret (shared/sense). The engine
 * asks it while it sorts its words; between two words the text is read here, in the background, so that
 * the first letter does not have to wait.
 */
object Sense {
    /** After the memory was given back the model stays away for this long. */
    private const val REST = 600_000L

    private val queue = Executors.newSingleThreadExecutor { Thread(it, "sense") }
    private val main = Handler(Looper.getMainLooper())
    private val answers get() = File(Folders.cache, "ay-sense")
    private var closedAt = -REST

    /** Main thread only. */
    private var opening = false
    var isOpen = false
        private set

    /** Where the answers are, for the engine; empty while there is nobody to ask. */
    val path: String get() = if (isOpen) answers.path else ""

    fun open(context: Context) {
        if (isOpen || opening || SystemClock.elapsedRealtime() - closedAt < REST) return
        opening = true
        queue.execute {
            val opened = runCatching {
                DataInstaller.installSense(context)
                Folders.senseModel.exists() && Native.senseOpen(Folders.senseModel.utf8(), answers.utf8())
            }.getOrDefault(false)
            if (!opened) Log.w("AYIME", "The small model is not used: this processor is too old, or the file is broken")
            main.post {
                opening = false
                isOpen = opened
                if (!opened) closedAt = SystemClock.elapsedRealtime()
            }
        }
    }

    /** Gives the memory back, [again]: the user turned it off and may turn it on again. */
    fun close(again: Boolean = false) {
        closedAt = if (again) -REST else SystemClock.elapsedRealtime()
        if (!isOpen) return
        isOpen = false
        queue.execute { Native.senseClose() }
    }

    fun follow(line: String) {
        if (isOpen) Native.senseFollow(line.encodeToByteArray())
    }

    /** Reads the text before the next word begins. */
    fun readSoon(text: String) {
        if (isOpen && text.isNotEmpty()) queue.execute { Native.senseRead(text.encodeToByteArray()) }
    }

    /** What is likely to come after [text], the best word first. */
    fun next(text: String, then: (List<String>) -> Unit) {
        if (!isOpen) return
        queue.execute {
            val words = Native.senseNext(text.encodeToByteArray())?.decodeToString()?.split('\t')?.filter(String::isNotEmpty).orEmpty()
            if (words.isNotEmpty()) main.post { then(words) }
        }
    }

    /** How long an answer took lately, in milliseconds; 0: not known. */
    fun time(): Float = if (isOpen) Native.senseTime() else 0f
}
