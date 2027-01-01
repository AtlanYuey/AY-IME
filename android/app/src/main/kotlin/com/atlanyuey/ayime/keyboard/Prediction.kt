package com.atlanyuey.ayime.keyboard

import android.content.Context
import com.atlanyuey.ayime.engine.Folders
import com.atlanyuey.ayime.engine.writeWhole
import com.atlanyuey.ayime.predict.Faces
import com.atlanyuey.ayime.predict.LatinWords
import com.atlanyuey.ayime.predict.LetterModel
import com.atlanyuey.ayime.predict.NextWords
import com.atlanyuey.ayime.predict.WordHistory
import com.atlanyuey.ayime.sync.json
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/** The tables made by tools/predict/build_predict.py, out of the package. null until they are read. */
object Prediction {
    @Volatile var letters: LetterModel? = null
        private set
    @Volatile var words: NextWords? = null
        private set
    @Volatile var spanish: LatinWords? = null
        private set
    @Volatile var spanishLetters: LetterModel? = null
        private set
    @Volatile var faces: Faces? = null
        private set
    private var begun = false

    fun load(context: Context) {
        if (begun) return
        begun = true
        val assets = context.applicationContext.assets
        fun read(name: String): ByteArray? = runCatching { assets.open("predict/$name").use { it.readBytes() } }.getOrNull()
        Thread({
            letters = read("letters.bin")?.let(LetterModel::read)
            words = read("next_words.tsv")?.let { NextWords(ByteBuffer.wrap(it)) }
            faces = read("ay_faces.txt")?.let { Faces(it.decodeToString()) }
            val next = read("es_next.tsv")
            val es = read("es_words.tsv")
            if (next != null && es != null) spanish = LatinWords(es, NextWords(ByteBuffer.wrap(next)))
            spanishLetters = read("es_letters.bin")?.let(LetterModel::read)
        }, "prediction").start()
    }
}

/** next-words.json: which word the user typed after which. */
object Histories {
    private val queue = Executors.newSingleThreadExecutor { Thread(it, "history") }

    fun load(): WordHistory = runCatching { json.decodeFromString<WordHistory>(Folders.nextWords.readText()) }.getOrDefault(WordHistory())

    fun save(history: WordHistory) {
        val text = json.encodeToString(history)
        queue.execute { runCatching { Folders.nextWords.writeWhole(text.encodeToByteArray()) } }
    }

    fun clear() = queue.execute { Folders.nextWords.delete() }
}
