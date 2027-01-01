package com.atlanyuey.ayime.ai

import com.atlanyuey.ayime.predict.characters
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Translate as you type. While it is on, finished words collect in a draft above the keys; a short pause
 * translates the draft, and return puts the translation in the text. Main thread only.
 */
class Translator(private val scope: CoroutineScope, private val translate: suspend (String) -> String) {
    sealed interface State {
        data object Idle : State
        data object Translating : State
        data object Ready : State
        data class Failed(val why: String) : State
    }

    var isOn = false
        private set
    var draft = ""
        private set

    /** The latest translation; it belongs to an older draft unless [state] is Ready. */
    var translation = ""
        private set
    var state: State = State.Idle
        private set
    var data = AiStore.now
        private set

    /** The draft, the translation or the settings changed. */
    var onChange: () -> Unit = {}

    /** Text that goes into the document. */
    var onCommit: (String) -> Unit = {}

    /** A word is still being typed: wait for it. */
    var isComposing = false
        set(value) {
            if (field == value) return
            field = value
            if (value) pause?.cancel() else if (state == State.Idle) schedule()
        }

    private var pause: Job? = null
    private var work: Job? = null

    /** Return was pressed before the translation was there. */
    var isWaiting = false
        private set

    val languageName: String get() = AiStore.catalog.languageName(data.prefs.target)
    val hasDraft: Boolean get() = draft.isNotEmpty()
    val canTranslate: Boolean get() = data.activeId != null

    // ---- on and off

    fun reload() {
        val latest = AiStore.now
        if (latest == data) return
        val changed = latest.activeId != data.activeId || latest.prefs.target != data.prefs.target
        data = latest
        if (hasDraft && changed) restart()
        onChange()
    }

    fun turnOn() {
        reload()
        isOn = true
        onChange()
    }

    /** Returns the words that were not translated yet. */
    fun turnOff(): String {
        val rest = draft
        reset()
        isOn = false
        onChange()
        return rest
    }

    fun useService(id: String) {
        data = AiStore.change { d, now -> d.use(id, now) }
        restart()
    }

    fun useLanguage(id: String) {
        data = AiStore.change { d, now -> d.target(id, now) }
        restart()
    }

    // ---- the draft

    /** Takes text for the draft. False if it belongs in the document: punctuation or a space at the
     *  start is not something to translate, and neither is a whole article. */
    fun accept(text: String): Boolean {
        if (!isOn || (draft.isEmpty() && text.none(Char::isLetterOrDigit))) return false
        if ((draft + text).toByteArray().size > AiClient.MAX_TEXT) return false
        draft += text
        restart()
        return true
    }

    fun deleteBackward() {
        if (!hasDraft) return
        draft = draft.dropLast(characters(draft.takeLast(32)).last().length)
        if (draft.isBlank()) draft = ""
        restart()
    }

    /** Empties the draft and returns it. */
    fun takeDraft(): String {
        val text = draft
        reset()
        onChange()
        return text
    }

    /** The keyboard went away or the user moved to another field: nothing goes in by itself. */
    fun stopWaiting() {
        if (!isWaiting) return
        isWaiting = false
        onChange()
    }

    // ---- into the document

    /** Return: the translation, waiting for it if need be. After an error the words as typed. */
    fun commit() {
        if (!hasDraft) return
        when (state) {
            State.Ready -> {
                val text = translation
                reset()
                onCommit(text)
                onChange()
            }
            is State.Failed -> commitOriginal()
            else -> {
                isWaiting = true
                if (state == State.Idle) start()
                onChange()
            }
        }
    }

    fun commitOriginal() {
        if (!hasDraft) return
        val text = draft
        reset()
        onCommit(text)
        onChange()
    }

    /** Asks again after an error. */
    fun retry() {
        if (hasDraft && state is State.Failed) start()
    }

    // ---- work

    private fun reset() {
        pause?.cancel()
        work?.cancel()
        isWaiting = false
        draft = ""
        translation = ""
        state = State.Idle
    }

    /** The draft or the settings changed: what is on its way is out of date. */
    private fun restart() {
        work?.cancel()
        isWaiting = false
        state = State.Idle
        if (draft.isEmpty()) translation = ""
        schedule()
        onChange()
    }

    private fun schedule() {
        pause?.cancel()
        if (!isOn || !hasDraft || isComposing) return
        pause = scope.launch {
            delay(500)
            start()
        }
    }

    private fun start() {
        val waiting = pause
        pause = null
        work?.cancel()
        state = State.Translating
        onChange()
        val source = draft
        work = scope.launch {
            val result = try {
                Result.success(translate(source))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Result.failure(e)
            }
            if (draft != source) return@launch
            val text = result.getOrNull()
            if (text != null) {
                translation = text
                state = State.Ready
                if (isWaiting) {
                    isWaiting = false
                    return@launch commit()
                }
            } else {
                isWaiting = false
                translation = ""
                state = State.Failed(result.exceptionOrNull()?.message ?: "翻译失败")
            }
            onChange()
        }
        waiting?.cancel()
    }
}
