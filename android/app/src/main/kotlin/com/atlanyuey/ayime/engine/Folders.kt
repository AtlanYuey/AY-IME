package com.atlanyuey.ayime.engine

import android.content.Context
import com.atlanyuey.ayime.sync.json
import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** Where everything lies, all of it in the private folder of the app. */
object Folders {
    lateinit var root: File
        private set
    lateinit var cache: File
        private set

    /** Settings of ours for librime, the user's own words, the compiled data. */
    val rimeUser get() = File(root, "Rime")

    /** Schemas and dictionaries, copied out of the package. */
    val rimeShared get() = File(root, "RimeShared")
    val fonts get() = File(root, "Fonts")
    val logs get() = File(root, "Logs")
    val cloud get() = File(root, "Cloud")
    val senseModel get() = File(root, "Sense/model.gguf")
    val settings get() = File(root, "settings.json")
    val state get() = File(root, "state.json")

    /** Which word the user typed after which (`WordHistory`). */
    val nextWords get() = File(root, "next-words.json")

    fun init(context: Context) {
        root = context.filesDir
        cache = context.cacheDir
        for (dir in listOf(rimeUser, fonts, logs, cloud, senseModel.parentFile!!)) dir.mkdirs()
    }

    /** librime's old logs do not pile up. */
    fun pruneLogs(most: Int = 20, bytes: Long = 5L shl 20) {
        var total = 0L
        logs.listFiles { f: File -> f.isFile }?.sortedByDescending(File::lastModified)?.forEachIndexed { i, file ->
            total += file.length()
            if (i >= most || total > bytes) file.delete()
        }
    }
}

/** What is installed and compiled. */
@Serializable
data class EngineState(
    /** Version of the schema data that was copied out of the package. */
    val dataVersion: String = "",
    /** The generated configuration that the compiled data was made with. */
    val configHash: String = "",
    /** When the data in use was compiled; 0: there is none yet. */
    val deployed: Long = 0,
    /** The folder in use: the other one is compiled into while the keyboard types on. */
    val build: String = BUILDS[0],
    val wordsVersion: String = "",
    /** The words that the compiled data has: less than [wordsVersion] if the system ended the app in between. */
    val deployedWords: String = "",
    val wordsCheckedAt: Long = 0,
    val problem: String? = null,
) {
    val buildDir: File get() = File(Folders.rimeUser, build)
    val otherBuild: String get() = BUILDS.first { it != build }

    companion object {
        private val BUILDS = listOf("build", "build-b")
        private val lock = Any()

        fun load(): EngineState = synchronized(lock) { read() }

        private fun read(): EngineState =
            runCatching { json.decodeFromString<EngineState>(Folders.state.readText()) }.getOrDefault(EngineState())

        fun update(change: (EngineState) -> EngineState): EngineState = synchronized(lock) {
            change(read()).also { Folders.state.writeWhole(json.encodeToString(it).encodeToByteArray()) }
        }
    }
}

/** Compares "2026.10.1" with "2026.9.1" number by number. */
fun compareVersions(a: String, b: String): Int {
    val x = a.split('.')
    val y = b.split('.')
    for (i in 0 until maxOf(x.size, y.size)) {
        val m = x.getOrElse(i) { "0" }
        val n = y.getOrElse(i) { "0" }
        val p = m.toLongOrNull()
        val q = n.toLongOrNull()
        val order = if (p != null && q != null) p.compareTo(q) else m.compareTo(n)
        if (order != 0) return order
    }
    return 0
}
