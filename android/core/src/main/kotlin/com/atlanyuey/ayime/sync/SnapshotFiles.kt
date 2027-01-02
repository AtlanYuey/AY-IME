package com.atlanyuey.ayime.sync

import com.atlanyuey.ayime.engine.writeWhole
import java.io.ByteArrayOutputStream
import java.io.File

/** A Rime user-dictionary snapshot (`*.userdb.txt`). */
class DictFile(val name: String, val data: ByteArray) {
    /** Personal words in the snapshot ("code \tword\tc=<commits> d=… t=…"); removed ones have c <= 0. */
    val wordCount: Int
        get() = lines(data).count { line ->
            if (line.startsWith("#")) return@count false
            val i = line.indexOf("\tc=")
            i >= 0 && line.getOrNull(i + 3) in '1'..'9'
        }

    companion object {
        fun isValidName(name: String): Boolean = name.endsWith(".userdb.txt") && !name.startsWith(".") && name.length <= 128 &&
            name.all { it in '0'..'9' || it in 'A'..'Z' || it in 'a'..'z' || it in "-_." }

        /** Bytes as characters one to one: lines are only compared and copied. */
        internal fun lines(data: ByteArray): Sequence<String> = String(data, Charsets.ISO_8859_1).splitToSequence('\n').filter { it.isNotEmpty() }
    }
}

/**
 * The files that librime's dictionary merge reads and writes, as in windows/server/Snapshots.h. It merges
 * everything that lies in `sync`, its own export included, and no key works until it is done. So only what
 * is new gets there, and only until it was merged; the own words go to `export`. Several devices send at
 * the same time, and while librime merges: one thread at a time.
 */
class SnapshotFiles(private val user: File) {
    private val sync get() = File(user, "sync")

    /** Our own words, as of the last merge. */
    val export get() = File(user, "export")

    val hasExport: Boolean get() = File(export, WORDS).exists()

    /** What the others sent last, to tell what is new the next time. */
    private val received get() = File(user, "received")
    private val info get() = File(user, "installation.yaml")

    /** `installation_id` from installation.yaml, which librime writes when it compiles. */
    fun installationId(): String? {
        val text = runCatching { info.readText() }.getOrNull() ?: return null
        val line = text.removePrefix("\uFEFF").lineSequence().map(String::trim).firstOrNull { it.startsWith("installation_id:") } ?: return null
        return line.removePrefix("installation_id:").substringBefore('#').trim(' ', '"', '\'', '\t').takeIf(Member::isValidId)
    }

    private fun snapshots(dir: File) = dir.listFiles { f: File -> DictFile.isValidName(f.name) }.orEmpty().sortedBy { it.name }

    /** Our own exported snapshots, no more than fit into one message. */
    @Synchronized
    fun own(): List<DictFile> {
        var total = 0L
        return snapshots(export).take(MAX_COUNT).takeWhile { total += it.length(); total <= MAX_BYTES }.map { DictFile(it.name, it.readBytes()) }
    }

    /** What librime will merge next. */
    fun others(): List<File> = installationId().let { own -> sync.listFiles { f: File -> f.isDirectory && f.name != own }.orEmpty().toList() }

    /** The same file by file, with the sizes, for [merged]. */
    @Synchronized
    fun waiting(): Map<File, Long> = others().flatMap { it.listFiles().orEmpty().toList() }.associateWith(File::length)

    /** They are in the dictionary now; merging them every time again would only take time. What came meanwhile,
     *  behind the same words or in a new file, stays for the next merge. */
    @Synchronized
    fun merged(files: Map<File, Long>) {
        for ((file, size) in files) if (file.length() == size) file.delete()
        for (dir in others()) dir.delete()   // only the empty ones
    }

    /** Words from elsewhere for the next merge. Returns the folder that they are in. */
    @Synchronized
    fun bring(name: String, words: ByteArray): File = File(sync, name).also {
        it.mkdirs()
        File(it, WORDS).writeWhole(words)
    }

    /** Own words that librime stopped offering go into the next merge ([CloudWords.woken]). */
    @Synchronized
    fun wake() {
        val own = runCatching { File(export, WORDS).readBytes() }.getOrNull() ?: return
        val woken = CloudWords.woken(own) ?: return
        bring("woken", woken)
    }

    /** Merging our own export into the dictionary that it came from takes long and changes nothing. */
    @Synchronized
    fun beforeMerge() {
        val own = installationId() ?: return
        // librime notes the whole path of `sync`.
        val text = runCatching { info.readText() }.getOrDefault("")
        if (!text.contains(sync.path + "\"")) {
            info.writeText((text.lines().filter { it.isNotBlank() && !it.startsWith("sync_dir:") } + "sync_dir: \"${sync.path}\"\n").joinToString("\n"))
        }
        File(sync, own).deleteRecursively()
        // A new dictionary: what the others send counts as new again.
        if (!File(user, "wanxiang.userdb").exists()) received.deleteRecursively()
    }

    @Synchronized
    fun afterMerge() {
        val own = installationId() ?: return
        export.mkdirs()
        for (file in snapshots(File(sync, own))) file.renameTo(File(export, file.name))
    }

    /** Stores what is new in the snapshots of another device where librime merges it from. */
    @Synchronized
    fun store(files: List<DictFile>, installation: String) {
        if (!Member.isValidId(installation) || installation == installationId() || files.size > MAX_COUNT) throw SyncError.Protocol()
        if (files.sumOf { it.data.size.toLong() } > MAX_BYTES) throw SyncError.Protocol()
        for (file in files) {
            if (!DictFile.isValidName(file.name)) continue
            val known = File(File(received, installation), file.name)
            val news = news(file.data, runCatching { known.readBytes() }.getOrDefault(ByteArray(0))) ?: continue
            // Behind what was not merged yet; of two rows for a word the later one counts.
            val target = File(File(sync, installation), file.name)
            for (f in listOf(known, target)) f.parentFile!!.mkdirs()
            target.writeWhole(runCatching { target.readBytes() }.getOrDefault(ByteArray(0)) + news)
            known.writeWhole(file.data)
        }
    }

    companion object {
        const val WORDS = "wanxiang.userdb.txt"
        const val MAX_COUNT = 64
        const val MAX_BYTES = 44L * 1024 * 1024

        /** The rows of [data] that are not in [before], with its head; null if there are none. */
        fun news(data: ByteArray, before: ByteArray): ByteArray? {
            val old = DictFile.lines(before).toHashSet()
            val out = ByteArrayOutputStream()
            var words = false
            for (line in DictFile.lines(data)) {
                if (!line.startsWith("#")) {
                    if (line in old) continue
                    words = true
                }
                out.write(line.toByteArray(Charsets.ISO_8859_1))
                out.write(10)
            }
            return if (words) out.toByteArray() else null
        }
    }
}
