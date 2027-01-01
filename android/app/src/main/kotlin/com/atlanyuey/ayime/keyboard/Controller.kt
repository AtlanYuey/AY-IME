package com.atlanyuey.ayime.keyboard

import android.content.Intent
import android.inputmethodservice.InputMethodService
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.text.InputType
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.Ai
import com.atlanyuey.ayime.ai.AiData
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.ai.Translator
import com.atlanyuey.ayime.cloud.Cloud
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.Engine
import com.atlanyuey.ayime.engine.EngineUser
import com.atlanyuey.ayime.engine.RimeKey
import com.atlanyuey.ayime.engine.Sense
import com.atlanyuey.ayime.engine.Snapshot
import com.atlanyuey.ayime.predict.AddedSpaces
import com.atlanyuey.ayime.predict.LatinWords
import com.atlanyuey.ayime.predict.LetterModel
import com.atlanyuey.ayime.predict.ModeKeys
import com.atlanyuey.ayime.predict.NextWords
import com.atlanyuey.ayime.predict.Pairs
import com.atlanyuey.ayime.predict.SymbolGuess
import com.atlanyuey.ayime.predict.T9Pinyin
import com.atlanyuey.ayime.predict.TextMirror
import com.atlanyuey.ayime.predict.Typeset
import com.atlanyuey.ayime.predict.UnitGuess
import com.atlanyuey.ayime.predict.WordHistory
import com.atlanyuey.ayime.predict.characters
import com.atlanyuey.ayime.predict.count
import com.atlanyuey.ayime.sync.Clips
import com.atlanyuey.ayime.ui.MainActivity
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope

/** What the app says about its text field. */
class Field(val info: EditorInfo) {
    private val type = info.inputType and InputType.TYPE_MASK_CLASS
    private val variation = info.inputType and InputType.TYPE_MASK_VARIATION
    private val action = info.imeOptions and EditorInfo.IME_MASK_ACTION
    private val isText = type == InputType.TYPE_CLASS_TEXT
    private val searches = action == EditorInfo.IME_ACTION_SEARCH || action == EditorInfo.IME_ACTION_GO

    val isSecure = (isText && (variation == InputType.TYPE_TEXT_VARIATION_PASSWORD || variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD)) ||
        (type == InputType.TYPE_CLASS_NUMBER && variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD)

    val kind = when {
        type == InputType.TYPE_CLASS_NUMBER || type == InputType.TYPE_CLASS_DATETIME -> FieldKind.NUMBER
        type == InputType.TYPE_CLASS_PHONE -> FieldKind.PHONE
        info.imeOptions and EditorInfo.IME_FLAG_FORCE_ASCII != 0 -> FieldKind.ASCII
        !isText -> FieldKind.TEXT
        variation == InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS || variation == InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS -> FieldKind.EMAIL
        // The address bar of a browser is there to look for things, too.
        variation == InputType.TYPE_TEXT_VARIATION_URI -> if (searches) FieldKind.WEB_SEARCH else FieldKind.URL
        variation == InputType.TYPE_TEXT_VARIATION_FILTER -> FieldKind.WEB_SEARCH
        variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD -> FieldKind.ASCII
        variation == InputType.TYPE_TEXT_VARIATION_PERSON_NAME -> FieldKind.NAME
        else -> FieldKind.TEXT
    }

    /** What is typed here is not to be remembered. */
    val isPrivate = isSecure || variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD && isText ||
        info.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING != 0

    /** Translation is for ordinary text: never for passwords, numbers, addresses or links. */
    val translates = !isSecure && kind !in setOf(FieldKind.NUMBER, FieldKind.PHONE, FieldKind.EMAIL, FieldKind.URL)

    /** 自动排版 is for sentences: names of accounts and what is looked for stay as they are typed. */
    val typesets = translates && kind !in setOf(FieldKind.WEB_SEARCH, FieldKind.ASCII, FieldKind.NAME) && !searches

    /** Where a capital letter comes by itself. */
    val capitals = if (isText) info.inputType and CAPITALS else 0

    fun returnTitle(language: Language): Pair<String, Boolean> {
        val chinese = language == Language.CHINESE
        val spanish = language == Language.SPANISH
        fun title(zh: String, en: String, es: String) = if (chinese) zh else if (spanish) es else en
        info.actionLabel?.toString()?.trim()?.takeIf { it.isNotEmpty() && it.length <= 8 }?.let { return it to true }
        if (info.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION != 0) return title("换行", "return", "intro") to false
        return when (action) {
            EditorInfo.IME_ACTION_GO -> title("前往", "go", "ir") to true
            EditorInfo.IME_ACTION_SEARCH -> title("搜索", "search", "buscar") to true
            EditorInfo.IME_ACTION_SEND -> title("发送", "send", "enviar") to true
            EditorInfo.IME_ACTION_DONE -> title("完成", "done", "OK") to true
            EditorInfo.IME_ACTION_NEXT -> title("下一项", "next", "siguiente") to false
            EditorInfo.IME_ACTION_PREVIOUS -> title("上一项", "back", "anterior") to false
            else -> title("换行", "return", "intro") to false
        }
    }

    companion object {
        const val CAPITALS = InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS or InputType.TYPE_TEXT_FLAG_CAP_WORDS or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
    }
}

/**
 * What the keys do: letters go to the engine, its words into the text, and everything that helps with
 * that (next words, symbols, pairs, typesetting, Spanish, translation) is decided here. The counterpart
 * of ios/Keyboard/KeyboardViewController.swift. Main thread only.
 */
class Controller(private val service: InputMethodService, scope: CoroutineScope) : EngineUser {
    val editor = Editor(service)
    private var settings = Settings.now
    private var view: KeyboardView? = null
    private var field = Field(EditorInfo())
    private val feedback = Feedback(service)
    private val sync = KeyboardSync
    private val translator = Translator(scope, Ai::translate)
    private val tap = KeyModel(KeyAction.None)

    private var language = Language.CHINESE
    private val chinese get() = language == Language.CHINESE
    private var preferred = Language.CHINESE
    private var page = Page.LETTERS
    private var symbolsReturn = Page.NUMBERS
    private var shift = Shift.OFF
    private var shiftIsAuto = false
    private var lastShiftTap = 0L
    private var lastSpaceTap = 0L
    private var lastKey = 0L
    private var nineKeys = settings.input.defaultLayout == AYSettings.Layout.T9
    private var snapshot = Snapshot()
    private var sideItems: List<String> = emptyList()
    private var isVisible = false

    /** The system shows no button to change the keyboard, and there is another one. */
    var needsGlobe = false
        set(value) {
            if (field == value) return
            field = value
            refreshLayout()
        }

    /** Typed while the engine was not ready. */
    private sealed interface Pending {
        data class Key(val code: Int) : Pending
        data class Text(val text: String) : Pending
        data object Space : Pending
    }

    private val pending = ArrayDeque<Pending>()
    private var reloadWhenIdle = false

    /** Text removed by the last swipe up on delete, for a swipe down to bring back. */
    private var clearedText = ""
    private var clearedDraft = false

    /** Deleted by the delete key since it was pressed (part of a later clear). */
    private var deletedThisPress = ""

    /** While a word is being taken for text that goes in together with it, see [takeWord]. */
    private var held: StringBuilder? = null

    /** Words offered after the last one, and what was typed since the last break: [run] is the end of the
     *  text, [lastWord] the last word. */
    private var nextWords: List<String> = emptyList()
    private var run = ""
    private var lastWord = ""
    private var history = WordHistory()
    private var historyLoaded = false
    private var unsavedWords = 0

    /** Spanish: what space replaces and what was put right just now. */
    private var latinReplaces = false
    private var latinUndo: Pair<String, String>? = null
    private var latinSpace = false                 // the last space came with a suggestion
    private val latinKept = HashSet<String>()      // put back by the user: not corrected again

    /** The pairs typed here whose second half may still be behind the caret, innermost last. */
    private val openPairs = ArrayDeque<Pair<Char, Char>>()

    /** 自动排版: the spaces it added in front of the caret, and where none is wanted. */
    private val spaces = AddedSpaces()

    /** The punctuation above the number keypad was closed with ✕ (until the next time it opens). */
    private var symbolRowClosed = false

    private val secure get() = field.isSecure
    private val isT9 get() = nineKeys && chinese && !secure && page == Page.LETTERS
    private val schema get() = if (nineKeys) Engine.NINE_KEYS else Engine.WANXIANG
    override val isComposing get() = snapshot.isComposing
    private val isTranslating get() = translator.isOn && field.translates
    private val hasDraft get() = isTranslating && translator.hasDraft
    private val typesets get() = settings.input.typeset && field.typesets && !isTranslating

    /** While translating the words wait in the strip, so the pinyin stays with them. */
    private val showsPinyinInBar get() = settings.appearance.showPinyin || isTranslating
    private val now get() = SystemClock.uptimeMillis()
    override val pause: Long get() = if (isVisible) now - lastKey else Long.MAX_VALUE

    init {
        Engine.setTraditional(settings.input.traditional)
        editor.onMoved = ::caretMoved
        editor.onTold = {
            updateAutoShift()
            if (page == Page.NUMBERS) showCandidates()
        }
        translator.onChange = ::translatorChanged
        translator.onCommit = ::insertIntoDocument
        sync.onChange = ::syncChanged
        sync.onNotice = ::toast
        feedback.configure(settings.keyboard)
    }

    // ---- lifetime

    fun attach(view: KeyboardView) {
        this.view = view
        wire(view)
        refreshLayout()
        translatorChanged()
        showCandidates()
    }

    fun makeStyle(): Style = Style.make(service, settings)

    /** Another text field, or the same one anew. */
    fun started(info: EditorInfo, restarting: Boolean) {
        val same = restarting && isComposing && !editor.hasMarked && info.fieldId == field.info.fieldId && info.inputType == field.info.inputType
        if (!same) dropWord()
        field = Field(info)
        editor.start(info)
        forgetPairs()
        if (!same) endRun()
    }

    fun appeared(restarting: Boolean) {
        lastKey = now   // somebody is about to type
        isVisible = true
        if (Engine.user !== this) {
            Engine.serve(this)
            forgetWord()
        }
        settings = Settings.now
        Engine.setTraditional(settings.input.traditional)
        if (!historyLoaded || !settings.input.nextWords) loadHistory()
        feedback.configure(settings.keyboard)
        if (!restarting || !sameField()) applyField()
        if (translator.isOn) translator.reload()
        translatorChanged()
        updateAutoShift()
        refreshLayout()
        if (Engine.isStale) Engine.reload() else Engine.start(schema)
        if (Engine.status == Engine.Status.NOT_DEPLOYED) Deployer.ensure()
        applySense()
        sync.appeared(settings.sync)
        Cloud.appeared()
        if (page == Page.NUMBERS) showCandidates()
    }

    fun disappeared() {
        if (!isVisible) return
        isVisible = false
        view?.keys?.cancelAll()
        sync.disappeared()
        Cloud.disappeared()
        translator.stopWaiting()
        pending.clear()
        endRun()
        stopChoosing()
        dropWord()
        saveHistory()
        view?.show(KeyboardView.Panel.NONE)
    }

    fun stopped() {
        dropWord()
        editor.stop()
    }

    private fun dropWord() {
        if (!isComposing) return
        Engine.clear()
        refreshSnapshot()
    }

    /** Something else than the keyboard changed the text or moved the caret: another message, a tap. Slow
     *  apps report the own edits late, so never while typing, or it would lose letters. */
    private fun caretMoved() {
        if (now - lastKey <= 1000) return
        translator.stopWaiting()
        // The pinyin stopped being ours when the caret left it.
        editor.letGo()
        selectingChanged()
        endRun()
        forgetPairs()
        dropWord()
    }

    // ---- wiring

    private fun wire(v: KeyboardView) {
        v.keys.onAction = ::handle
        v.keys.onKeyDown = feedback::keyDown
        v.keys.onPress = { if (it.action == KeyAction.Backspace) deletedThisPress = "" }
        v.keys.onCaretMode = { if (it) feedback.pulse() }
        v.keys.onCaret = ::moveHorizontally
        v.keys.onCaretVertical = { n -> if (!isComposing) repeat(abs(n)) { moveVertically(down = n > 0) } }
        v.keys.onChoice = feedback::pulse
        v.keys.onShiftChordEnd = ::consumeShift
        v.keys.onGlobeHeld = { service.getSystemService(InputMethodManager::class.java).showInputMethodPicker() }
        v.keys.onListSelect = ::sideListSelected
        v.keys.letterCosts = ::letterCosts
        v.bar.onPress = { feedback.keyDown(tap) }
        v.bar.onNextWord = ::typeNextWord
        v.bar.onSymbol = { symbol ->
            lastKey = now
            typeSymbol(typeset(symbol, Typeset.Kind.KEY))
            showCandidates()
        }
        v.bar.onDismiss = {
            if (page == Page.NUMBERS) symbolRowClosed = true
            nextWords = emptyList()
            showCandidates()
        }
        v.bar.onSelect = ::candidateTapped
        v.bar.onMore = ::loadMore
        v.bar.onDelete = ::deleteCandidate
        v.bar.onTool = { tool ->
            feedback.keyDown(tap)
            when (tool) {
                CandidateBar.Tool.SETTINGS -> openApp()
                CandidateBar.Tool.LAYOUT -> toggleLayout()
                CandidateBar.Tool.TRADITIONAL -> toggleTraditional()
                CandidateBar.Tool.TRANSLATE -> toggleTranslate()
                CandidateBar.Tool.HIDE -> service.requestHideSelf(0)
                CandidateBar.Tool.CLIPBOARD -> toggleClipboard()
                CandidateBar.Tool.EDIT -> toggleEditing()
                CandidateBar.Tool.SUGGESTION -> pasteSuggestion()
                CandidateBar.Tool.DISMISS_SUGGESTION -> sync.dismissSuggestion()
            }
        }
        v.strip.onAction = { action ->
            feedback.keyDown(tap)
            when (action) {
                TranslateStrip.Action.CHOOSE -> toggleChoices()
                TranslateStrip.Action.INSERT -> {
                    if (isComposing) commitHighlighted()
                    translator.commit()
                }
                TranslateStrip.Action.INSERT_ORIGINAL -> {
                    if (isComposing) commitHighlighted()
                    translator.commitOriginal()
                }
                TranslateStrip.Action.RETRY -> translator.retry()
            }
        }
        v.choices.onLanguage = {
            feedback.keyDown(tap)
            translator.useLanguage(it)
            v.show(KeyboardView.Panel.NONE)
        }
        v.choices.onService = {
            feedback.keyDown(tap)
            translator.useService(it)
            updateChoices()
        }
        v.edit.onFeedback = { feedback.keyDown(tap) }
        v.edit.onCommand = ::edit
        v.clipboard.onPress = { feedback.keyDown(tap) }
        v.clipboard.onRemove = { sync.remove(it); reloadClipboard() }
        v.clipboard.onClear = { sync.clear(); reloadClipboard() }
        v.clipboard.onRead = {
            sync.readClipboard { look ->
                toast(
                    when (look) {
                        Clips.Look.COPIED -> if (sync.isSharing) "已读取，其他设备也能看到" else "已读取当前剪贴板"
                        Clips.Look.PROTECTED -> "剪贴板包含受保护内容，已跳过"
                        Clips.Look.NOTHING -> "剪贴板里没有新的文字"
                    },
                )
                reloadClipboard()
            }
            sync.reconnect()
        }
        v.clipboard.onPick = { text ->
            insertIntoDocument(text)   // pasted text stays as it is, translating or not
            v.show(KeyboardView.Panel.NONE)
            updateAutoShift()
        }
        v.candidates.onPress = { feedback.keyDown(tap) }
        v.candidates.onSelect = ::candidateTapped
        v.candidates.onMore = ::loadMore
        v.candidates.onDelete = ::deleteCandidate
        v.candidates.onBackspace = { handle(KeyAction.Backspace) }
        v.candidates.onReinput = { handle(KeyAction.Reinput) }
        v.onPanel = { panel ->
            if (panel != KeyboardView.Panel.EDIT) stopChoosing()
            refreshLayout()
            if (page == Page.NUMBERS) showCandidates()
        }
    }

    // ---- the field

    private var applied: Pair<Int, Int>? = null
    private fun sameField() = applied == (field.info.inputType to field.info.imeOptions)

    private fun applyField() {
        applied = field.info.inputType to field.info.imeOptions
        when (field.kind) {
            FieldKind.NUMBER, FieldKind.PHONE -> {
                language = Language.ENGLISH
                page = Page.NUMBERS
            }
            FieldKind.EMAIL, FieldKind.URL, FieldKind.ASCII -> {
                language = Language.ENGLISH
                page = Page.LETTERS
            }
            else -> {
                language = if (secure) Language.ENGLISH else preferred
                page = Page.LETTERS
            }
        }
        symbolRowClosed = false
        shift = Shift.OFF
        shiftIsAuto = false
    }

    // ---- appearance

    private fun layoutContext(): LayoutContext {
        val (title, accented) = when {
            chinese && isComposing -> "确认" to false
            hasDraft -> (if (translator.state is Translator.State.Failed) "原文" else "译文") to true
            else -> field.returnTitle(language)
        }
        return LayoutContext(
            language, page, symbolsReturn, shift, nineKeys, settings.keyboard.bottomRow, needsGlobe, field.kind, title, accented,
        )
    }

    fun refreshLayout() {
        val v = view ?: return
        v.keys.balloons = settings.keyboard.keyPopup
        v.bar.alignment = settings.keyboard.toolbarAlignment
        v.update(makeStyle(), Layouts.make(layoutContext()), showsPinyinInBar)
        v.bar.setToolbar(
            nineKeys, settings.input.traditional, isTranslating, v.panel == KeyboardView.Panel.EDIT, v.panel == KeyboardView.Panel.CLIPBOARD,
            selectionMessage() ?: banner(), sync.suggestion?.text,
        )
        refreshSideList()
    }

    private fun refreshSideList() {
        val v = view ?: return
        sideItems = when {
            page == Page.NUMBERS -> Layouts.numberSymbols(chinese && !secure)
            isT9 -> if (isComposing) T9Pinyin.choices(snapshot.input) else T9Pinyin.idlePunctuation
            else -> return
        }
        v.keys.setList(sideItems)
    }

    private fun banner(): String? {
        if (secure || Engine.isSwitching) return null
        return when (Engine.status) {
            Engine.Status.NOT_DEPLOYED -> Deployer.state.value.let { s ->
                if (s is Deployer.State.Failed) "词库没有准备好，请打开月影输入法重试" else "正在准备词库，第一次大约一分钟"
            }
            Engine.Status.LOADING -> "正在加载词库…"
            Engine.Status.FAILED -> "词库加载失败，请在 App 的「词库与热词」里重建"
            Engine.Status.IDLE, Engine.Status.READY -> null
        }
    }

    // ---- news

    fun settingsChanged() {
        val new = Settings.now
        if (new == settings) return
        settings = new
        feedback.configure(new.keyboard)
        Engine.setTraditional(new.input.traditional)
        if (!new.input.nextWords) loadHistory()
        val wantsNine = new.input.defaultLayout == AYSettings.Layout.T9
        if (wantsNine != nineKeys && !isComposing) {
            nineKeys = wantsNine
            Engine.select(schema)
        }
        if (isVisible) applySense()
        updateMarked()
        refreshLayout()
        sync.setupChanged(new.sync)
    }

    private fun applySense() {
        if (settings.input.sense) Sense.open(service) else Sense.close(again = true)
    }

    override fun deployed() {
        if (isComposing) reloadWhenIdle = true else Engine.reload()
    }

    override fun engineChanged() {
        if (Engine.isReady && pending.isNotEmpty()) {
            val keys = pending.toList()
            pending.clear()
            for (k in keys) when (k) {
                is Pending.Key -> sendToRime(k.code)
                is Pending.Text -> typeBehindWord(k.text)
                Pending.Space -> typeSpace()
            }
        }
        refreshLayout()
    }

    /** The first compiling goes on or failed. */
    fun deployChanged() {
        if (isVisible && Engine.status == Engine.Status.NOT_DEPLOYED) refreshLayout()
    }

    // ---- sync

    private fun syncChanged() {
        refreshLayout()
        if (page == Page.NUMBERS) showCandidates()
        if (view?.panel == KeyboardView.Panel.CLIPBOARD) reloadClipboard()
    }

    private fun toggleClipboard() {
        val v = view ?: return
        if (v.panel == KeyboardView.Panel.CLIPBOARD) return v.show(KeyboardView.Panel.NONE)
        sync.hideSuggestion()
        if (isComposing) commitHighlighted()
        sync.readClipboard { if (it == Clips.Look.COPIED) reloadClipboard() }
        reloadClipboard()
        v.show(KeyboardView.Panel.CLIPBOARD)
        sync.reconnect()
    }

    private fun reloadClipboard() {
        view?.clipboard?.update(sync.clips.map { ClipboardPanel.Item(it, sync.origin(it)) }, sync.summary)
    }

    private fun pasteSuggestion() {
        val text = sync.useSuggestion() ?: return
        if (isComposing) commitHighlighted()
        insertIntoDocument(text)
        updateAutoShift()
    }

    // ---- AI translation

    fun aiChanged() {
        if (translator.isOn) translator.reload()
    }

    private fun toggleTranslate() {
        if (translator.isOn) {
            if (isComposing) commitHighlighted()
            insertIntoDocument(translator.turnOff())
            return
        }
        if (!field.translates) return toast("这个输入框不翻译")
        translator.reload()
        if (!translator.canTranslate) return toast("请先在 App 的「AI 翻译」里添加服务")
        translator.turnOn()
    }

    private fun toggleChoices() {
        val v = view ?: return
        if (isComposing) commitHighlighted()
        updateChoices()
        v.show(if (v.panel == KeyboardView.Panel.CHOICES) KeyboardView.Panel.NONE else KeyboardView.Panel.CHOICES)
    }

    private fun updateChoices() {
        val data = translator.data
        val services = data.visible.map { TranslateChoices.Item(it.id, it.name, it.id == data.activeId) }.toMutableList()
        if (data.account) services += TranslateChoices.Item(AiData.CHATGPT, "ChatGPT", data.activeId == AiData.CHATGPT)
        view?.choices?.update(services, AiStore.catalog.languages.map { TranslateChoices.Item(it.id, it.name, it.id == data.prefs.target) })
    }

    private fun translatorChanged() {
        val v = view ?: return
        val state = translator.state
        v.strip.content = TranslateContent(
            language = translator.languageName,
            source = translator.draft,
            translation = if (state is Translator.State.Failed) state.why else translator.translation,
            phase = if (!translator.hasDraft) TranslateContent.Phase.EMPTY else when (state) {
                Translator.State.Idle -> TranslateContent.Phase.TYPING
                Translator.State.Translating -> TranslateContent.Phase.TRANSLATING
                Translator.State.Ready -> TranslateContent.Phase.READY
                is Translator.State.Failed -> TranslateContent.Phase.FAILED
            },
            sending = translator.isWaiting,
        )
        v.translate(isTranslating)
        refreshLayout()
    }

    // ---- 繁简

    private fun toggleTraditional() {
        settings = Settings.change { it.copy(input = it.input.copy(traditional = !it.input.traditional)) }
        Engine.setTraditional(settings.input.traditional)
        refreshSnapshot()
        refreshLayout()
    }

    // ---- editing panel

    private fun toggleEditing() {
        val v = view ?: return
        if (isComposing) commitHighlighted()
        stopChoosing()
        v.show(if (v.panel == KeyboardView.Panel.EDIT) KeyboardView.Panel.NONE else KeyboardView.Panel.EDIT)
    }

    private fun edit(command: EditPanel.Command) {
        lastKey = now
        when (command) {
            EditPanel.Command.LEFT -> moveHorizontally(-1)
            EditPanel.Command.RIGHT -> moveHorizontally(1)
            EditPanel.Command.UP -> moveVertically(down = false)
            EditPanel.Command.DOWN -> moveVertically(down = true)
            EditPanel.Command.LINE_START -> move(editor::lineStart)
            EditPanel.Command.LINE_END -> move(editor::lineEnd)
            EditPanel.Command.TEXT_START -> move(editor::textStart)
            EditPanel.Command.TEXT_END -> move(editor::textEnd)
            EditPanel.Command.SELECT -> if (editor.isChoosing) stopChoosing() else {
                if (!editor.choose()) toast("这个输入框不支持选择")
                selectingChanged()
            }
            EditPanel.Command.COPY, EditPanel.Command.CUT -> copySelection(cut = command == EditPanel.Command.CUT)
            EditPanel.Command.PASTE -> Clips.text { text ->
                if (!isVisible) return@text
                if (text.isNullOrEmpty()) return@text toast("剪贴板是空的")
                insertIntoDocument(text)
                selectingChanged()
                updateAutoShift()
            }
            EditPanel.Command.DELETE -> if (!deleteSelection()) deleteOne()
            EditPanel.Command.CLOSE -> view?.show(KeyboardView.Panel.NONE)
        }
        updateAutoShift()
    }

    // ---- caret

    private fun move(body: () -> Unit) {
        spaces.forget()
        body()
        selectingChanged()
    }

    /** By characters; while composing, the caret in the pinyin. */
    private fun moveHorizontally(steps: Int) {
        if (steps == 0) return
        lastKey = now
        if (isComposing) return repeat(abs(steps)) { sendToRime(if (steps < 0) RimeKey.LEFT else RimeKey.RIGHT) }
        move { editor.step(steps) }
    }

    private fun moveVertically(down: Boolean) {
        lastKey = now
        move { editor.line(down) }
    }

    // ---- choosing text

    private fun selectingChanged() {
        view?.edit?.selecting = editor.isChoosing
        refreshLayout()
    }

    private fun stopChoosing() {
        if (!editor.isChoosing && view?.edit?.selecting != true) return
        editor.stopChoosing()
        selectingChanged()
    }

    private fun selectionMessage(): String? {
        if (!editor.isChoosing) return null
        if (editor.chosenLength == 0) return "移动光标，选中前面或后面的文字"
        val chosen = editor.chosen
        val flat = characters(chosen.replace('\n', '⏎'))
        val shown = if (flat.size > 24) flat.take(11).joinToString("") + "…" + flat.takeLast(11).joinToString("") else flat.joinToString("")
        return "已选 ${if (chosen.length == editor.chosenLength) flat.size else editor.chosenLength} 字：$shown"
    }

    private fun copySelection(cut: Boolean) = editor.selected { text ->
        if (text.isEmpty()) return@selected toast("先点「选择」，再移动光标")
        sync.copy(text, secure)
        if (cut) {
            cleared(text)
            editor.cutSelection()
        }
        stopChoosing()
        selectingChanged()
        toast(if (cut) "已剪切 ${count(text)} 字" else "已复制 ${count(text)} 字")
    }

    private fun cleared(text: String) {
        clearedText = if (secure) "" else text
        clearedDraft = false
    }

    /** Deletes the chosen text. False if there is none. */
    private fun deleteSelection(): Boolean {
        if (!editor.hasSelection) {
            stopChoosing()
            return false
        }
        if (editor.chosen == " ") {   // 自动排版: none is wanted here
            val line = editor.text.line
            spaces.decline(if (editor.text.after.startsWith(" ") && !line.endsWith(" ")) line else line.dropLast(1))
        }
        editor.selected { cleared(it) }
        editor.cutSelection()
        selectingChanged()
        return true
    }

    private fun toast(text: String) {
        view?.toast(text)
    }

    // ---- actions

    private fun handle(action: KeyAction) {
        lastKey = now
        sync.hideSuggestion()
        if (action != KeyAction.Space) lastSpaceTap = 0
        val had = nextWords.isNotEmpty() || page == Page.NUMBERS
        nextWords = emptyList()
        if (language == Language.SPANISH) {
            if (!performSpanish(action)) perform(action)
            offerSpanish()
            if (had || nextWords.isNotEmpty()) showCandidates()
            return
        }
        perform(action)
        if ((had || page == Page.NUMBERS) && !isComposing && nextWords.isEmpty()) showCandidates()
    }

    private fun perform(action: KeyAction) {
        when (action) {
            is KeyAction.Character -> typeCharacter(action.text)
            is KeyAction.Digit -> RimeKey.code(action.digit)?.let { sendToRime(it) }
            KeyAction.Separator -> if (isComposing) sendToRime('\''.code) else insert(typeset("，", Typeset.Kind.KEY))
            KeyAction.Backspace -> backspace()
            KeyAction.ClearAll -> clearAll()
            KeyAction.Restore -> restoreDeleted()
            KeyAction.Space -> typeSpace()
            KeyAction.Return -> typeReturn()
            KeyAction.Shift -> tapShift()
            is KeyAction.ToPage -> switchPage(action.page)
            KeyAction.ToggleLanguage -> use(if (chinese) Language.ENGLISH else Language.CHINESE)
            is KeyAction.Use -> use(action.language)
            KeyAction.NextKeyboard -> switchKeyboard()
            KeyAction.Reinput -> {
                pending.clear()
                dropWord()
            }
            KeyAction.None -> {}
        }
    }

    private fun switchKeyboard() {
        if (Build.VERSION.SDK_INT >= 28) {
            service.switchToNextInputMethod(false)
        } else {
            service.getSystemService(InputMethodManager::class.java).showInputMethodPicker()
        }
    }

    private fun backspace() {
        if (pending.isNotEmpty() && !Engine.isReady) {
            pending.removeLast()
        } else if (isComposing) {
            sendToRime(RimeKey.BACKSPACE)
        } else if (hasDraft) {
            endRun()
            translator.deleteBackward()
        } else if (editor.hasSelection) {
            deleteSelection()
        } else {
            val last = characters(editor.text.before.takeLast(16)).lastOrNull()
            if (last != null && !secure) deletedThisPress = last + deletedThisPress
            if (deleteEmptyPair()) deletedThisPress = "" else if (deleteOne()) deletedThisPress = " $deletedThisPress"
        }
        updateAutoShift()
    }

    /** Swipe up on delete: the composition, or everything in front of the caret. */
    private fun clearAll() {
        val earlier = deletedThisPress
        deletedThisPress = ""
        endRun()
        forgetPairs()
        pending.clear()
        if (isComposing) return dropWord()
        if (hasDraft) {
            clearedText = translator.takeDraft()
            clearedDraft = true
            return
        }
        if (earlier.isNotEmpty()) cleared(earlier)
        editor.clearBefore { removed ->
            cleared(removed + earlier)
            updateAutoShift()
            if (page == Page.NUMBERS) showCandidates()
        }
    }

    /** Swipe down on delete: puts back what the last clear or held delete removed. */
    private fun restoreDeleted() {
        val restored = clearedText + deletedThisPress
        deletedThisPress = ""
        if (isComposing || restored.isEmpty()) return
        if (clearedDraft) insert(restored) else insertIntoDocument(restored)
        clearedText = ""
        clearedDraft = false
        updateAutoShift()
    }

    // ---- writing

    /** Typed text: into the draft while translating, otherwise into the document. */
    private fun insert(text: String) {
        if (text.isEmpty()) return
        held?.let { it.append(text); return }
        if (isTranslating) {
            if (translator.accept(text)) return
            if (translator.hasDraft) {   // too long for one translation
                translator.commitOriginal()
                toast("内容太长，已直接输入原文")
            }
        }
        insertIntoDocument(text)
    }

    private fun insertIntoDocument(typed: String) {
        val settled = Typeset.settle(typed)
        repeat(settled.backs) {
            spaces.deleted()
            rawDelete(1)
        }
        val text = spaces.take(settled.text)
        if (text.isEmpty()) return
        editor.write(text)
        if (view?.edit?.selecting == true) selectingChanged()
        if (chinese && !secure) Sense.readSoon(editor.text.line)
    }

    /** 自动排版: [text] as it should stand behind [line]. */
    private fun typeset(text: String, kind: Typeset.Kind, line: String = textInFront()): String =
        if (typesets) Typeset.fit(text, line, kind, spaces.wanted(line)) else text

    private fun textInFront(): String = lineBefore() + if (isComposing) Typeset.plain(held?.toString().orEmpty()) else ""
    private fun lineBefore(): String = if (hasDraft) translator.draft.takeLast(80) else editor.text.line

    /** The delete key. An added space goes with the only character behind it, then the result is true; the
     *  space itself, once deleted, does not come back. */
    private fun deleteOne(): Boolean {
        val line = lineBefore()
        var also = spaces.deleted()
        if (also && line.dropLast(1).lastOrNull() != ' ') {   // the caret is not where we thought
            also = false
            spaces.forget()
        }
        if (!also && line.endsWith(" ")) spaces.decline(line.dropLast(1))
        rawDelete(if (also) 2 else 1)
        return also
    }

    private fun rawDelete(count: Int) {
        endRun()
        editor.delete(count)
    }

    private fun deleteBackward(count: Int = 1) {
        if (count <= 0) return
        spaces.forget()
        rawDelete(count)
    }

    // ---- paired symbols

    /** Text that ends with a symbol: 《 also brings 》 and leaves the caret in between, 》 in front of a 》
     *  steps over it. `（）` as one text does the same. [word] goes in front of it, see [takeWord]. */
    private fun typeSymbol(text: String, word: String = "") {
        val whole = Pairs.isPair(text)
        if (!(whole || (settings.input.pairSymbols && chinese && !secure)) || hasDraft || isTranslating) return insert(word + text)
        val symbol = if (whole) text.first() else text.last()
        val around = editor.text
        val edit = if (whole) Pairs.closeOf(symbol)?.let { Pairs.Edit.Pair(it) } ?: Pairs.Edit.Plain
        else Pairs.plan(symbol, around.before + Typeset.plain(word), around.after)
        when (edit) {
            Pairs.Edit.Plain -> insertIntoDocument(word + text)
            Pairs.Edit.Step -> {
                insertIntoDocument(word)
                spaces.forget()
                editor.step(1)
                if (openPairs.lastOrNull()?.second == symbol) openPairs.removeLast() else forgetPairs()
            }
            is Pairs.Edit.Pair -> {
                editor.together {
                    insertIntoDocument(word + if (whole) text else text + edit.close)
                    spaces.forget()
                    editor.step(-1)
                }
                openPairs += symbol to edit.close
                if (openPairs.size > 16) openPairs.removeFirst()
            }
        }
    }

    /** Delete in an empty pair that was typed here takes both halves; behind it, only the closing one. */
    private fun deleteEmptyPair(): Boolean {
        val last = openPairs.lastOrNull() ?: return false
        val around = editor.text
        if (around.after.firstOrNull() != last.second) {   // the caret left it: an ordinary delete
            forgetPairs()
            return false
        }
        if (!Pairs.isEmpty(around.before, around.after)) return false
        openPairs.removeLast()
        spaces.forget()
        endRun()
        editor.deleteAround()
        return true
    }

    private fun forgetPairs() {
        openPairs.clear()
        spaces.forget()
    }

    // ---- the app

    private fun openApp(page: String = "settings") {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("ayime://$page"), service, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { service.startActivity(intent) }.onFailure { toast("请从主屏幕打开「月影输入法」") }
    }

    /** 拼音显示在输入框: keeps the pinyin in the text field the same as the composition. */
    private fun updateMarked() {
        if (held != null) return   // it is replaced in a moment
        editor.mark(if (isComposing && !showsPinyinInBar && !secure) snapshot.preedit else "", snapshot.caret)
    }

    // ---- looking ahead

    /** How unlikely each letter is now, for the touch areas of the keys. */
    private fun letterCosts(): DoubleArray? {
        if (!settings.keyboard.smartKeys || page != Page.LETTERS || secure) return null
        val model = Prediction.letters ?: return null
        if (chinese) {
            if (nineKeys) return null
            val typed = snapshot.input + pending.mapNotNull { (it as? Pending.Key)?.code?.toChar() }.joinToString("")
            // Behind i (isj) and u (umumu) pinyin begins anew.
            return model.costs(if (typed.startsWith("i") || typed.startsWith("u")) typed.drop(1) else typed, LetterModel.Language.PINYIN)
        }
        if (field.kind in setOf(FieldKind.EMAIL, FieldKind.URL, FieldKind.ASCII, FieldKind.NUMBER, FieldKind.PHONE)) return null
        val line = lineBefore()
        if (language == Language.SPANISH) Prediction.spanishLetters?.let {
            return it.costs(LatinWords.fold(wordIn(line))?.decodeToString().orEmpty(), LetterModel.Language.WORDS)
        }
        return model.costs(line.takeLastWhile { it in 'a'..'z' || it in 'A'..'Z' }, LetterModel.Language.WORDS)
    }

    /** A Chinese word was typed: remember what it followed and offer what may come next. */
    private fun committed(text: String) {
        Cloud.changed()
        nextWords = emptyList()
        if (!settings.input.nextWords || !chinese || secure) return
        if (WordHistory.isWord(text) && lastWord.isNotEmpty() && !field.isPrivate) {
            history.learn(text, lastWord, System.currentTimeMillis() / 1000.0)
            if (++unsavedWords >= 20) saveHistory()
        }
        val end = text.takeLastWhile { WordHistory.isWord(it.toString()) }
        run = (if (end.length == text.length) run + end else end).takeLast(WordHistory.MAX_LENGTH)
        lastWord = if (WordHistory.isWord(text)) text else ""
        if (run.isEmpty()) return
        // The table is in simplified characters, and so is the model.
        val offered = if (settings.input.traditional) emptyList() else Prediction.words?.after(run).orEmpty()
        nextWords = suggestions(offered, text)
        if (!settings.input.sense || settings.input.traditional) return
        // The model has read more than the last word. It answers a moment later, long before anybody
        // has looked at the bar.
        val known = lineBefore()
        val shown = nextWords
        Sense.next(if (known.endsWith(text)) known else known + text) { words ->
            if (isComposing || nextWords != shown || lastWord != text) return@next
            nextWords = suggestions(NextWords.merge(words, offered), text)
            showCandidates()
        }
    }

    /** What the user typed here before, then the likely words, and faces for a mood. */
    private fun suggestions(offered: List<String>, text: String): List<String> {
        val words = (history.words(lastWord) + offered + history.words(lastWord, rest = true)).distinct().take(16).toMutableList()
        if (settings.input.faces) Prediction.faces?.after(text)?.takeIf { it.isNotEmpty() }?.let { words.addAll(minOf(2, words.size), it) }
        return words
    }

    // ---- Spanish: letters go into the text at once; the bar offers whole words for them.

    private fun wordIn(line: String) = line.takeLastWhile(LatinWords::isLetter)
    private fun wholeLine() = if (hasDraft) translator.draft else editor.text.before

    private fun offerSpanish() {
        nextWords = emptyList()
        latinReplaces = false
        val words = Prediction.spanish ?: return
        if (language != Language.SPANISH || page != Page.LETTERS || secure) return
        if (field.kind in setOf(FieldKind.EMAIL, FieldKind.URL, FieldKind.ASCII)) return
        // In the middle of a word its beginning would be replaced and the rest stay.
        if (!hasDraft && editor.text.after.firstOrNull()?.let(LatinWords::isLetter) == true) return
        val line = wholeLine()
        val word = wordIn(line)
        if (word.isEmpty()) {
            if (settings.input.nextWords && line.endsWith(" ")) nextWords = words.follow(line)
            return
        }
        val offer = words.offer(word, line.dropLast(word.length))
        latinReplaces = offer.replaces && word.lowercase() !in latinKept
        nextWords = offer.items
        if (offer.replaces && !latinReplaces && nextWords.size > 1) nextWords = listOf(nextWords[1], nextWords[0]) + nextWords.drop(2)
    }

    /** Keys that mean more behind a Spanish word. False: the key does what it always does. */
    private fun performSpanish(action: KeyAction): Boolean {
        val undo = latinUndo
        val spaced = latinSpace
        latinUndo = null
        latinSpace = false
        val line = wholeLine()
        val typed = wordIn(line)
        when (action) {
            KeyAction.Space -> {
                offerSpanish()
                val word = nextWords.firstOrNull()?.takeIf { latinReplaces } ?: return false
                nextWords = emptyList()
                replace(typed, "$word ")
                latinUndo = typed to "$word "
                lastSpaceTap = now
            }
            is KeyAction.Character -> {
                val s = action.text
                if (s.length != 1 || s !in ".,;:!?)»") return false
                if (spaced && line.endsWith(" ")) {   // "hola " and a comma: "hola,"
                    replace(" ", s)
                } else {
                    offerSpanish()
                    val word = nextWords.firstOrNull()?.takeIf { latinReplaces } ?: return false
                    nextWords = emptyList()
                    replace(typed, word + s)
                    latinUndo = typed + s to word + s
                }
            }
            KeyAction.Backspace -> {   // right after a correction: what was typed is meant
                if (undo == null || !line.endsWith(undo.second)) return false
                replace(undo.second, undo.first)
                latinKept += undo.first.lowercase().filter(LatinWords::isLetter)
            }
            else -> return false
        }
        updateAutoShift()
        return true
    }

    private fun chooseSpanish(word: String) {
        val typed = wordIn(wholeLine())
        if (word == typed) latinKept += word.lowercase()
        nextWords = emptyList()
        replace(typed, "$word ")
        latinUndo = null
        latinSpace = true
        lastSpaceTap = 0
        consumeShift()
        updateAutoShift()
        refreshLayout()
        offerSpanish()
        showCandidates()
    }

    /** Writes [new] in place of [old], the text right in front of the caret. */
    private fun replace(old: String, new: String) {
        val same = old.zip(new).takeWhile { (a, b) -> a == b }.size
        val gone = old.length - same
        if (hasDraft) {
            repeat(gone) { translator.deleteBackward() }
            insert(new.drop(same))
        } else {
            editor.together {
                deleteBackward(gone)
                insert(new.drop(same))
            }
        }
    }

    private fun typeNextWord(word: String) {
        lastKey = now
        if (language == Language.SPANISH) return chooseSpanish(word)
        insert(typeset(word, Typeset.Kind.WORD))
        committed(word)
        showCandidates()
    }

    /** Something else than a Chinese word was typed: what comes now does not follow on the last one. */
    private fun endRun() {
        run = ""
        lastWord = ""
        if (nextWords.isEmpty()) return
        nextWords = emptyList()
        if (!isComposing) showCandidates()
    }

    private fun loadHistory() {
        historyLoaded = true
        unsavedWords = 0
        history = if (settings.input.nextWords) Histories.load() else WordHistory()
        if (!settings.input.nextWords) endRun()
    }

    private fun saveHistory() {
        if (!historyLoaded || unsavedWords == 0 || !settings.input.nextWords) return
        unsavedWords = 0
        Histories.save(history)
    }

    /** The app emptied what was learned. */
    fun historyCleared() {
        history = WordHistory()
        unsavedWords = 0
        endRun()
    }

    private fun showCandidates() {
        view?.update(snapshot, nextWords, symbolRow(), if (language == Language.SPANISH && latinReplaces) 0 else -1)
    }

    /** Punctuation above the number keypad, the likely ones first. */
    private fun symbolRow(): List<String> {
        if (page != Page.NUMBERS || symbolRowClosed || isComposing || secure || editor.isChoosing || sync.suggestion != null ||
            banner() != null || view?.panel == KeyboardView.Panel.EDIT
        ) return emptyList()
        return SymbolGuess.row(if (hasDraft) translator.draft else editor.text.before.takeLast(80), chinese, settings.input.pairSymbols && !isTranslating)
    }

    /** v and a calculation: digits and signs go on with it, from whichever page. */
    private val isCalculating get() = chinese && !secure && !isT9 && isComposing && ModeKeys.isOpen(snapshot.input)

    private fun typeCharacter(s: String) {
        val useChinese = chinese && !secure
        if (isCalculating) ModeKeys.key(s, snapshot.input)?.let(RimeKey::code)?.let { return sendToRime(it, fallback = false) }
        val c = s.singleOrNull()
        if (useChinese && page == Page.LETTERS && c != null && (c in 'a'..'z' || c in 'A'..'Z')) {
            if (shift != Shift.OFF) {   // capitals are text: after the word that is being typed, no candidates
                if (!waits(Pending.Text(s.uppercase()))) typeBehindWord(s.uppercase())
                return consumeShift()
            }
            if (Engine.isReady) return sendToRime(c.code)
            if (isLoading) {
                pending += Pending.Key(c.code)
                return
            }
            endRun()
            return insert(typeset(s, Typeset.Kind.RAW))   // no engine: still let the user type
        }
        if (useChinese && waits(Pending.Text(s))) return
        typeBehindWord(if (!useChinese && page == Page.LETTERS && shift != Shift.OFF) s.uppercase() else s)
        consumeShift()
        updateAutoShift()
    }

    /** A number, a symbol or a capital: ends the word that is being typed and comes behind it. */
    private fun typeBehindWord(text: String) {
        val line = textInFront()
        val word = if (chinese && !secure) takeWord() else ""
        endRun()
        typeSymbol(typeset(text, if (chinese) Typeset.Kind.KEY else Typeset.Kind.RAW, line + Typeset.plain(word)), word)
        // Behind a number: its unit, by what the number is about.
        if (page != Page.LETTERS || !settings.input.nextWords || !chinese || secure || text.lastOrNull()?.isDigit() != true) return
        nextWords = UnitGuess.after(lineBefore())
        if (nextWords.isNotEmpty()) showCandidates()
    }

    private val isLoading get() = Engine.status == Engine.Status.LOADING

    /** The engine is not ready and letters wait for it: what is typed behind them has to wait, too. */
    private fun waits(next: Pending): Boolean {
        if (pending.isEmpty() || !isLoading) return false
        pending += next
        return true
    }

    private fun typeSpace() {
        val useChinese = chinese && !secure
        if (useChinese && waits(Pending.Space)) return
        if (useChinese && isComposing) return if (settings.input.spaceSelectsFirst) sendToRime(RimeKey.SPACE, fallback = false) else insertRaw()
        endRun()
        if (hasDraft) {
            insert(" ")
            return updateAutoShift()
        }
        val before = editor.text.before
        val previous = before.dropLast(1).lastOrNull()
        if (!useChinese && !secure && now - lastSpaceTap < 400 && before.endsWith(" ") && previous?.isLetterOrDigit() == true) {
            editor.together {
                deleteBackward()
                insert(". ")
            }
            lastSpaceTap = 0
        } else {
            insert(" ")
            lastSpaceTap = now
        }
        if (page == Page.SYMBOLS && !useChinese) {
            page = Page.LETTERS
            refreshLayout()
        }
        updateAutoShift()
    }

    private fun typeReturn() {
        if (isComposing) return if (isT9 || (isCalculating && snapshot.input.length > 1)) commitHighlighted() else insertRaw()
        endRun()
        forgetPairs()
        val action = editor.action
        if (hasDraft) translator.commit() else if (action != null) editor.perform(action) else editor.enter()
        updateAutoShift()
    }

    private fun tapShift() {
        shift = when (shift) {
            Shift.LOCKED -> Shift.OFF
            Shift.ON -> if (now - lastShiftTap < 350 && !shiftIsAuto) Shift.LOCKED else Shift.OFF
            Shift.OFF -> if (now - lastShiftTap < 350) Shift.LOCKED else Shift.ON
        }
        shiftIsAuto = false
        lastShiftTap = now
        refreshLayout()
    }

    private fun consumeShift() {
        if (shift != Shift.ON) return
        shift = Shift.OFF
        shiftIsAuto = false
        refreshLayout()
    }

    private fun updateAutoShift() {
        if (secure || chinese || page != Page.LETTERS || shift == Shift.LOCKED) return
        if (!hasDraft && !editor.text.isKnown) return
        var before = wholeLine()
        if (language == Language.SPANISH) before = before.removeSuffix("¿").removeSuffix("¡")   // ¿Qué …
        val last = before.lastOrNull()
        val want = when {
            field.capitals and InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS != 0 -> true
            field.capitals and InputType.TYPE_TEXT_FLAG_CAP_WORDS != 0 -> last == null || last.isWhitespace()
            field.capitals and InputType.TYPE_TEXT_FLAG_CAP_SENTENCES != 0 ->
                last == null || last == '\n' || (last == ' ' && before.trimEnd(' ').lastOrNull().let { it == null || it in ".!?\n" })
            else -> false
        }
        if (want && shift == Shift.OFF) {
            shift = Shift.ON
            shiftIsAuto = true
            refreshLayout()
        } else if (!want && shift == Shift.ON && shiftIsAuto) {
            shift = Shift.OFF
            shiftIsAuto = false
            refreshLayout()
        }
    }

    private fun switchPage(p: Page) {
        if (p != Page.LETTERS && chinese && isComposing && !isCalculating) commitHighlighted()
        if (p == Page.SYMBOLS && page != Page.SYMBOLS) symbolsReturn = page
        if (p != page) symbolRowClosed = false
        page = p
        if (p == Page.LETTERS) updateAutoShift()
        refreshLayout()
    }

    /** A tap on the language key goes from Chinese to English and from anything else back to Chinese. */
    private fun use(new: Language) {
        if (secure) return toast("密码框仅支持英文输入")
        if (new == language) return
        pending.clear()
        if (isComposing) if (isT9) commitHighlighted() else insertRaw()
        language = new
        preferred = new
        page = Page.LETTERS
        shift = Shift.OFF
        shiftIsAuto = false
        endRun()
        updateAutoShift()
        refreshLayout()
    }

    private fun toggleLayout() {
        pending.clear()
        dropWord()
        nineKeys = !nineKeys
        Engine.select(schema)
        settings = Settings.change { it.copy(input = it.input.copy(defaultLayout = if (nineKeys) AYSettings.Layout.T9 else AYSettings.Layout.QWERTY)) }
        refreshLayout()
    }

    // ---- the engine

    private fun sendToRime(code: Int, fallback: Boolean = true) {
        if (!Engine.isReady) {
            if (isLoading) pending += Pending.Key(code)
            return
        }
        if (!isComposing && code in 0x21..0x7e) {   // a word begins
            val line = lineBefore()
            Engine.follow(TextMirror.chinese(line), line)
        }
        val handled = Engine.process(code)
        takeCommit()
        if (!handled && fallback) when (code) {
            RimeKey.BACKSPACE -> deleteBackward()
            in 0x20..0x7e -> insert(code.toChar().toString())
        }
        refreshSnapshot()
    }

    private fun takeCommit() {
        val text = Engine.takeCommit() ?: return
        insert(typeset(text, Typeset.Kind.WORD))
        committed(text)
    }

    /** Types the letters themselves instead of a word. */
    private fun insertRaw() {
        val raw = snapshot.input
        Engine.clear()
        insert(typeset(raw, Typeset.Kind.WORD))
        endRun()
        refreshSnapshot()
    }

    /** Commits what is being typed by choosing the highlighted candidate until nothing is left of it, or
     *  the letters themselves if there is no candidate. */
    private fun commitHighlighted() {
        repeat(16) {
            if (!isComposing) return
            val target = snapshot.candidates.firstOrNull { it.index == snapshot.highlighted } ?: snapshot.candidates.firstOrNull() ?: return insertRaw()
            val before = snapshot.input
            selectCandidate(target.index)
            if (isComposing && snapshot.input == before) return
        }
    }

    /** Ends the composition with its first word like [commitHighlighted], but gives the word back: a number or
     *  symbol typed behind it goes into the text together with it. */
    private fun takeWord(): String {
        if (!isComposing) return ""
        val words = StringBuilder()
        held = words
        commitHighlighted()
        if (isComposing) insertRaw()
        held = null
        if (words.isEmpty()) updateMarked()
        return words.toString()
    }

    private fun candidateTapped(index: Int) {
        lastKey = now
        selectCandidate(index)
    }

    private fun selectCandidate(index: Int) {
        Engine.selectCandidate(index)
        takeCommit()
        refreshSnapshot()
    }

    private fun deleteCandidate(index: Int) {
        if (!Engine.isReady) return
        if (Engine.deleteCandidate(index)) {
            feedback.pulse()
            refreshSnapshot()
            toast("已删除自造词")
        } else {
            toast("系统词条无法删除")
        }
    }

    private fun loadMore() {
        if (!isComposing || !snapshot.hasMore || !Engine.isReady) return
        val (items, more) = Engine.candidates(snapshot.candidates.size)
        snapshot = snapshot.copy(candidates = snapshot.candidates + items, hasMore = more && items.isNotEmpty())
        showCandidates()
    }

    private fun sideListSelected(index: Int) {
        val item = sideItems.getOrNull(index) ?: return
        lastKey = now
        feedback.keyDown(tap)
        if (isComposing && page == Page.LETTERS) {
            val input = T9Pinyin.apply(item, snapshot.input) ?: return
            Engine.setInput(input)
            refreshSnapshot()
        } else if (isCalculating) {
            typeCharacter(item)
        } else {
            endRun()
            typeSymbol(typeset(item, Typeset.Kind.KEY))
            showCandidates()
        }
    }

    /** The engine was with another keyboard. */
    private fun forgetWord() {
        if (!isComposing) return
        snapshot = Snapshot()
        editor.letGo()
        translator.isComposing = false
        showCandidates()
    }

    private fun refreshSnapshot() {
        val was = isComposing
        snapshot = Engine.snapshot()
        updateMarked()
        showCandidates()
        translator.isComposing = isComposing
        if (was == isComposing) return refreshSideList()
        refreshLayout()
        if (!isComposing && reloadWhenIdle) {
            reloadWhenIdle = false
            Engine.reload()
        }
    }
}
