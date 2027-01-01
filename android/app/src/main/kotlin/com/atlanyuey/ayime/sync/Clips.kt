package com.atlanyuey.ayime.sync

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.text.Html
import com.atlanyuey.ayime.engine.Folders
import com.atlanyuey.ayime.engine.writeWhole
import java.io.File
import java.util.concurrent.Executors
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * The copied texts (clips.json) and the clipboard of Android, which tells the keyboard in use when something
 * is copied and lets it read that without a question. Main thread only.
 */
object Clips {
    enum class Look { NOTHING, COPIED, PROTECTED }

    private const val PLACED = "com.atlanyuey.ayime.placed"
    private const val SENSITIVE = "android.content.extra.IS_SENSITIVE"
    private lateinit var context: Context
    private val board by lazy { context.getSystemService(ClipboardManager::class.java) }
    private val file get() = File(Folders.root, "clips.json")
    private val queue = Executors.newSingleThreadExecutor { Thread(it, "clips") }
    private val main = Handler(Looper.getMainLooper())
    private val log by lazy { runCatching { json.decodeFromString<ClipLog>(file.readText()) }.getOrDefault(ClipLog()) }
    private val state by lazy { MutableStateFlow(log.items) }
    val flow: StateFlow<List<Clip>> get() = state
    val now: Long get() = System.currentTimeMillis()

    /** Something is on the clipboard that was not there before; not for what [place] puts there. */
    var onCopied: () -> Unit = {}

    fun init(context: Context) {
        this.context = context.applicationContext
        board.addPrimaryClipChangedListener { onCopied() }
    }

    /** Changes the log, and writes it if it is another one now. */
    fun <T> update(change: (ClipLog) -> T): T {
        val before = json.encodeToString(log)
        val result = change(log)
        val after = json.encodeToString(log)
        if (after != before) {
            queue.execute { runCatching { file.writeWhole(after.encodeToByteArray()) } }
            state.value = log.items
        }
        return result
    }

    /** Asks without changing anything. */
    fun <T> ask(question: (ClipLog) -> T): T = question(log)

    // ---- the clipboard

    private fun ClipDescription.says(what: String) = extras?.getBoolean(what) == true

    /** Pictures and files have no text, and nobody is to open them for one. */
    private fun text(clip: ClipData?): String? {
        val item = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0) ?: return null
        return item.text?.toString() ?: item.htmlText?.let { Html.fromHtml(it, Html.FROM_HTML_MODE_COMPACT).toString().trim() }
    }

    /** The text on the clipboard, for the user who wants to paste it. */
    fun text(then: (String?) -> Unit) = queue.execute {
        val text = runCatching { text(board.primaryClip) }.getOrNull()
        main.post { then(text) }
    }

    /** Looks whether something was copied, and reads it. [share]: for the other devices, too. */
    fun look(me: String, share: Boolean, again: Boolean = false, then: (Look) -> Unit) {
        val about = runCatching { board.primaryClipDescription }.getOrNull() ?: return then(Look.NOTHING)
        // Android notes when something was copied.
        val time = about.timestamp
        if (time == log.looked && !again) return then(Look.NOTHING)
        if (about.says(PLACED) || about.says(SENSITIVE)) {
            update {
                if (!about.says(PLACED)) it.boardChanged(time)
                it.looked = time
            }
            return then(if (about.says(SENSITIVE)) Look.PROTECTED else Look.NOTHING)
        }
        text { text ->
            val isNew = time != log.looked
            if (text.isNullOrBlank()) {
                update {
                    if (isNew) it.boardChanged(time)
                    it.looked = time
                }
                return@text then(Look.NOTHING)
            }
            val id = SyncCrypto.clipId(text)
            if (!isNew && log.items.any { it.id == id }) return@text then(Look.NOTHING)
            update {
                it.copied(id, text, me, share, if (isNew) minOf(time, now) else now)
                it.looked = time
            }
            then(Look.COPIED)
        }
    }

    private fun put(text: String, mark: String?) {
        val clip = ClipData.newPlainText(null, text)
        if (mark != null) clip.description.extras = PersistableBundle().apply {
            putBoolean(mark, true)
            if (mark == PLACED && Build.VERSION.SDK_INT >= 34) putBoolean(ClipDescription.EXTRA_IS_REMOTE_DEVICE, true)
        }
        runCatching { board.setPrimaryClip(clip) }
        update { it.looked = runCatching { board.primaryClipDescription?.timestamp }.getOrNull() ?: it.looked }
    }

    /** Copied with the keyboard or the app itself. */
    fun copy(text: String, me: String, share: Boolean) {
        put(text, null)
        update { it.copied(SyncCrypto.clipId(text), text, me, share, now) }
    }

    /** From a password field: nobody's business. */
    fun copySecretly(text: String) {
        put(text, SENSITIVE)
        update { it.boardChanged(now) }
    }

    /** A text of another device, so that 粘贴 gives it in every app. */
    fun place(text: String) = put(text, PLACED)

    /** Takes over texts of another device; true if there was something new. The newest goes on the
     *  clipboard, unless something was copied here since. */
    fun take(clips: List<Clip>, me: String): Boolean {
        if (clips.isEmpty()) return false
        var newest: Clip? = null
        val isNew = update { log -> log.take(clips, now).also { if (it) newest = log.forBoard(me) } }
        newest?.let { place(it.text) }
        return isNew
    }
}
