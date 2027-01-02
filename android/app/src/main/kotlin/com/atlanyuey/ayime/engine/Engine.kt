package com.atlanyuey.ayime.engine

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine

/** The keyboard on the screen, as the engine sees it. */
interface EngineUser {
    fun engineChanged()

    /** There is newly compiled data: [Engine.reload] as soon as no word is being typed. */
    fun deployed()

    /** A word is being typed. */
    val isComposing: Boolean

    /** Milliseconds since the last key; very many when the keyboard is gone. */
    val pause: Long
}

/**
 * Owns the one session of librime. Opening takes a moment and happens in the background, so the
 * keyboard appears at once; when it is ready, every call is made on the main thread. The two never
 * overlap. Everything here is called on the main thread.
 */
object Engine {
    enum class Status { IDLE, LOADING, READY, NOT_DEPLOYED, FAILED }

    private val queue = Executors.newSingleThreadExecutor { Thread(null, it, "rime", 4L shl 20) }
    private val main = Handler(Looper.getMainLooper())

    var status = Status.IDLE
        private set

    /** Closed for a moment: it changes over to newly compiled data or merges dictionaries. Keys typed
     *  meanwhile wait as they do while loading, but nothing is shown. */
    var isSwitching = false
        private set
    var schema = WANXIANG
        private set

    /** 繁体输出 */
    var traditional = false
        private set

    private var session = 0L
    private var isOpen = false
    private var loaded = 0L
    private var loading = 0L
    private var reloadAfter = false

    /** The keyboard on the screen, or the one that was there last. */
    var user: EngineUser? = null
        private set

    /** [new] appears. What another one left half typed is not its business. */
    fun serve(new: EngineUser) {
        if (user === new) return
        user = new
        clear()
    }

    val isReady: Boolean get() = status == Status.READY && session != 0L

    private fun set(new: Status) {
        if (new != Status.LOADING) isSwitching = false
        if (new == status) return
        status = new
        user?.engineChanged()
    }

    fun start(schema: String) {
        this.schema = schema
        if (status == Status.LOADING) return
        val state = EngineState.load()
        if (state.deployed == 0L) return set(Status.NOT_DEPLOYED)
        if (status == Status.READY && loaded == state.deployed) return select(schema)
        set(Status.LOADING)
        val old = session
        session = 0
        loading = state.deployed
        val traditional = traditional
        val wasOpen = isOpen
        isOpen = true
        queue.execute {
            if (old != 0L) Native.destroySession(old)
            if (wasOpen) Native.close()
            Native.setUp(state.buildDir, "keyboard")
            Native.open()
            val new = newSession(schema, traditional)
            main.post { finish(new, state.deployed, schema) }
        }
    }

    private fun newSession(schema: String, traditional: Boolean): Long {
        val new = Native.createSession()
        if (new != 0L) {
            Native.selectSchema(new, schema.encodeToByteArray())
            applyOptions(new, traditional)
        }
        return new
    }

    private fun finish(new: Long, stamp: Long, loadedSchema: String) {
        session = new
        if (reloadAfter) {
            reloadAfter = false
            status = Status.IDLE
            return start(schema)
        }
        isSwitching = false
        if (new == 0L) return set(Status.FAILED)
        loaded = stamp
        status = Status.READY
        if (schema != loadedSchema) select(schema)
        user?.engineChanged()
    }

    /** New data was compiled. Without a keyboard it is read when one appears. */
    fun deployed() {
        if (status != Status.IDLE) user?.deployed()
    }

    val isStale: Boolean get() = status == Status.READY && EngineState.load().deployed != loaded

    fun reload() {
        if (status == Status.READY && !isStale) return
        if (status == Status.LOADING) {
            if (loading != EngineState.load().deployed) reloadAfter = true
            return
        }
        if (status == Status.READY) {
            isSwitching = true
            status = Status.IDLE
        }
        start(schema)
    }

    /**
     * Waits for a pause, then lets librime merge the words of the other devices. Keys pressed
     * meanwhile show only when it has finished, so it never begins between two words.
     */
    suspend fun mergeWhenIdle(before: () -> Unit, after: () -> Unit): Boolean {
        val end = SystemClock.elapsedRealtime() + 90_000
        while (!isReady || user?.let { it.isComposing || it.pause <= 8000 } == true) {
            if (SystemClock.elapsedRealtime() > end) return false
            delay(250)
        }
        isSwitching = true
        status = Status.LOADING
        val old = session
        session = 0
        loading = loaded
        val schema = schema
        val traditional = traditional
        val (ok, new) = suspendCancellableCoroutine { waiting ->
            queue.execute {
                if (old != 0L) Native.destroySession(old)
                val ok = runCatching {
                    before()
                    Native.mergeWords().also { after() }
                }.onFailure { Log.w("AYIME", "The words were not merged", it) }.getOrDefault(false)   // the storage is full, ...
                val new = newSession(schema, traditional)
                main.post { waiting.resume(ok to new) }
            }
        }
        finish(new, loaded, schema)
        return ok
    }

    // ---- while it is ready

    fun select(schema: String) {
        this.schema = schema
        if (!isReady || Native.currentSchema(session).decodeToString() == schema) return
        Native.selectSchema(session, schema.encodeToByteArray())
        applyOptions(session, traditional)
    }

    fun setTraditional(on: Boolean) {
        if (on == traditional) return
        traditional = on
        if (isReady) applyOptions(session, on)
    }

    /** 万象 groups s2s, s2t, s2hk and s2tw; its `super_tips` put notes behind the pinyin of the nine keys, and a
     *  comma then types them. */
    private fun applyOptions(session: Long, traditional: Boolean) {
        for ((name, on) in listOf("ascii_mode" to false, "s2s" to !traditional, "s2t" to traditional, "s2hk" to false, "s2tw" to false, "super_tips" to false)) {
            Native.setOption(session, name.encodeToByteArray(), on)
        }
    }

    /** What the next word follows on: [text] for the language model (data/rime/lua/ay_context.lua), the
     *  whole [line] for signs behind numbers (ay_symbols.lua) and for the small model. */
    fun follow(text: String, line: String) {
        if (!isReady) return
        Sense.follow(line)
        for ((name, value) in listOf("ay_sense" to Sense.path, "ay_line" to line, "ay_before" to text)) {
            Native.setProperty(session, name.encodeToByteArray(), value.encodeToByteArray())
        }
    }

    fun process(code: Int, mask: Int = 0): Boolean = isReady && Native.processKey(session, code, mask)
    fun takeCommit(): String? = if (isReady) Native.takeCommit(session)?.decodeToString() else null
    fun selectCandidate(index: Int) { if (isReady) Native.selectCandidate(session, index) }
    fun deleteCandidate(index: Int): Boolean = isReady && Native.deleteCandidate(session, index)
    fun clear() { if (isReady) Native.clear(session) }
    fun setInput(text: String) { if (isReady) Native.setInput(session, text.encodeToByteArray()) }
    fun snapshot(limit: Int = 40): Snapshot = if (isReady) Native.read(session, limit) else Snapshot()

    /** More candidates, and whether there are still more. */
    fun candidates(from: Int, limit: Int = 60): Pair<List<Candidate>, Boolean> =
        if (isReady) Native.Parcel(Native.candidates(session, from, limit)).candidates() else emptyList<Candidate>() to false

    const val WANXIANG = "wanxiang"
    const val NINE_KEYS = "wanxiang_t9"
}
