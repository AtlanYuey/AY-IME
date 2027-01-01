package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.Canvas
import android.graphics.RectF
import android.text.Layout as TextLayout
import android.text.StaticLayout
import android.text.TextUtils
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** What the strip above the toolbar shows while translation is on. */
data class TranslateContent(
    val language: String = "英语",
    val source: String = "",
    /** … or what went wrong. */
    val translation: String = "",
    val phase: Phase = Phase.EMPTY,
    /** Return was pressed: the text goes in as soon as it is there. */
    val sending: Boolean = false,
) {
    enum class Phase { EMPTY, TYPING, TRANSLATING, READY, FAILED }
}

/**
 * What was typed, and its translation. A tap on the translation (or return) puts it in the text, a tap on the
 * words above it puts those in unchanged; the language opens the choices.
 */
class TranslateStrip(context: Context, style: Style) : Part(context, style) {
    enum class Action { CHOOSE, INSERT, INSERT_ORIGINAL, RETRY }

    var onAction: (Action) -> Unit = {}
    var content = TranslateContent()
        set(value) {
            if (field == value) return
            field = value
            place()
        }

    private val buttons = Buttons(this)
    private val language = buttons.add(Buttons.Button("") { onAction(Action.CHOOSE) })
    private val insert = buttons.add(Buttons.Button("上屏译文", Icon.SEND) { onAction(if (content.phase == TranslateContent.Phase.FAILED) Action.RETRY else Action.INSERT) })
    private val source = buttons.add(Buttons.Button("", reach = 0f) { onAction(Action.INSERT_ORIGINAL) })
    private val result = buttons.add(Buttons.Button("", reach = 0f) {
        when (content.phase) {
            TranslateContent.Phase.EMPTY -> {}
            TranslateContent.Phase.FAILED -> onAction(Action.RETRY)
            else -> onAction(Action.INSERT)
        }
    })
    private var lines: StaticLayout? = null
    private val busy get() = content.phase == TranslateContent.Phase.TRANSLATING || content.sending

    override fun styled() = place()
    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = place()

    private fun place() {
        val c = content
        val empty = c.phase == TranslateContent.Phase.EMPTY
        val failed = c.phase == TranslateContent.Phase.FAILED
        val left = 8f
        val right = w - 8
        val top = 5f
        val bottom = h - 1
        val middle = (top + bottom) / 2
        language.name = "翻译成${c.language}，点按更改"
        val width = min(pen.font(14f, 500).measureText(c.language) + 36, (right - left) * 0.36f)
        language.frame.set(left + 8, middle - 16, left + 8 + width, middle + 16)
        insert.frame.set(right - 40, middle - 16, right - 8, middle + 16)
        insert.icon = if (failed) Icon.RETRY else Icon.SEND
        insert.name = if (failed) "重试" else "上屏译文"
        insert.visible = !empty && !busy
        insert.on = c.phase == TranslateContent.Phase.READY
        source.visible = !empty
        source.name = "原文：${c.source}"
        val x = language.frame.right + 10
        val room = max(1f, (if (empty) right - 10 else insert.frame.left - 8) - x)
        val text = when (c.phase) {
            TranslateContent.Phase.EMPTY -> "正常打字，停一下就会翻译"
            // The previous translation stays in place until the new one is there.
            TranslateContent.Phase.TYPING -> c.translation.ifEmpty { "…" }
            TranslateContent.Phase.TRANSLATING -> c.translation.ifEmpty { "正在翻译…" }
            TranslateContent.Phase.READY -> c.translation
            TranslateContent.Phase.FAILED -> "${c.translation} · 点此重试"
        }
        result.name = text
        val font = pen.font(15f, if (c.phase == TranslateContent.Phase.READY) 500 else 400)
        val most = if (empty || h < 56) 1 else 2
        lines = StaticLayout.Builder.obtain(text, 0, text.length, font, room.toInt()).setMaxLines(most).setEllipsize(TextUtils.TruncateAt.END)
            .setIncludePad(false).setBreakStrategy(TextLayout.BREAK_STRATEGY_SIMPLE).build()
        val height = lines!!.height.toFloat()
        if (empty) {
            result.frame.set(x, middle - height / 2, x + room, middle + height / 2)
        } else {
            val first = middle - (15 + height) / 2
            source.frame.set(x, first, x + room, first + 15)
            result.frame.set(x, first + 15, x + room, first + 15 + height)
        }
        invalidate()
    }

    override fun down(f: Finger) {
        buttons.down(f)
    }

    override fun move(f: Finger) = buttons.move(f)
    override fun up(f: Finger) = buttons.up(f)
    override fun cancel(f: Finger) = buttons.cancel(f)

    override fun paint(c: Canvas) {
        pen.box(c, if (style.dark) 0x1affffff else 0xb8ffffff.toInt(), 8f, 5f, w - 16, h - 6, 14f)
        pen.box(c, style.highlight, language.frame, 16f)
        val font = pen.font(14f, 500)
        val f = language.frame
        Pen.left(c, TextUtils.ellipsize(content.language, font, f.width() - 34, TextUtils.TruncateAt.END).toString(), f.left + 12, f.centerY(), font, style.accentText)
        pen.icon(c, Icon.EXPAND, f.right - 14, f.centerY(), 12f, style.accentText)
        if (source.visible) {
            val small = pen.font(12f)
            Pen.left(c, TextUtils.ellipsize(content.source, small, source.frame.width(), TextUtils.TruncateAt.START).toString(), source.frame.left, source.frame.centerY(), small, style.secondaryText)
        }
        lines?.let {
            it.paint.color = when (content.phase) {
                TranslateContent.Phase.READY -> style.keyText
                TranslateContent.Phase.FAILED -> if (style.dark) 0xffff9f0a.toInt() else 0xffc25e00.toInt()
                else -> style.secondaryText
            }
            c.save()
            c.translate(result.frame.left, result.frame.top)
            it.draw(c)
            c.restore()
        }
        if (insert.visible) CandidateBar.paintRound(c, pen, style, insert, buttons.glow.of(insert))
        if (busy) {
            val turn = (Pen.now() * 1.4 % 1 * 360).toFloat()
            c.save()
            c.rotate(turn, insert.frame.centerX(), insert.frame.centerY())
            pen.icon(c, Icon.RETRY, insert.frame.centerX(), insert.frame.centerY(), 18f, style.secondaryText)
            c.restore()
            postInvalidateOnAnimation()
        }
    }

    override fun spots(): List<Spot> = buttons.spots()

    companion object {
        fun height(landscape: Boolean): Float = if (landscape) 50f else 66f
    }
}

/** In the place of the keys: the language, and the service if there are several. */
class TranslateChoices(context: Context, style: Style) : Part(context, style) {
    data class Item(val id: String, val title: String, val selected: Boolean)

    var onLanguage: (String) -> Unit = {}
    var onService: (String) -> Unit = {}
    private var services: List<Item> = emptyList()
    private var languages: List<Item> = emptyList()
    private val frames = ArrayList<RectF>()
    private val items get() = services + languages

    private val list = Scroller(this, vertical = true).apply {
        item = { x, y -> frames.indexOfFirst { it.contains(x, y) }.takeIf { it >= 0 } }
        onSelect = { i -> if (i < services.size) onService(services[i].id) else languages.getOrNull(i - services.size)?.let { onLanguage(it.id) } }
    }

    fun update(services: List<Item>, languages: List<Item>) {
        this.services = if (services.size > 1) services else emptyList()
        this.languages = languages
        place()
    }

    fun scrollToTop() = list.scrollTo(0f)
    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = place()

    private fun place() {
        frames.clear()
        val columns = max(3, floor((w - 10) / 112).toInt())
        val width = (w - 16 - 6 * (columns - 1)) / columns
        var y = 8f
        for (part in listOf(services, languages)) {
            if (part.isEmpty()) continue
            part.indices.mapTo(frames) { i ->
                val x = 8 + (i % columns) * (width + 6)
                val top = y + i / columns * 46
                RectF(x, top, x + width, top + 40)
            }
            y = frames.last().bottom + 14
        }
        list.frame.set(0f, 0f, w, h)
        list.length = y - 4
        invalidate()
    }

    override fun down(f: Finger) = list.down(f)
    override fun move(f: Finger) = list.move(f)
    override fun up(f: Finger) = list.up(f)
    override fun cancel(f: Finger) = list.cancel(f)
    override fun computeScroll() = list.computeScroll()

    override fun paint(c: Canvas) {
        c.translate(0f, -list.offset)
        items.forEachIndexed { i, item ->
            val f = frames[i]
            pen.box(c, if (item.selected) style.accent else if (list.glow.of(i) > 0) style.pressedKey else style.key, f, 10f)
            Pen.center(c, item.title, f.centerX(), f.centerY(), pen.font(15f, if (item.selected) 600 else 400), if (item.selected) style.onAccent else style.keyText, f.width() - 12)
        }
    }

    override fun spots(): List<Spot> = items.mapIndexedNotNull { i, item ->
        val f = RectF(frames[i]).apply { offset(0f, -list.offset) }
        if (f.bottom < 0 || f.top > h) null else Spot(f, item.title, item.selected) { list.onSelect(i) }
    }
}
