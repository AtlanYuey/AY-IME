package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.RectF
import android.text.TextPaint
import android.text.TextUtils
import com.atlanyuey.ayime.engine.AYSettings.ToolbarAlignment
import com.atlanyuey.ayime.engine.Candidate
import com.atlanyuey.ayime.engine.Snapshot
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/**
 * The strip above the keys. While something is being typed: the pinyin (unless that is in the text field)
 * and a row of candidates; after a word, in the same row, what often follows it, and above the
 * number keypad punctuation. Otherwise a toolbar: the mark of the app, which opens the settings, round
 * buttons (layout, 繁, translation, clipboard, editing) and one that hides the keyboard.
 */
class CandidateBar(context: Context, style: Style) : Part(context, style) {
    enum class Tool { SETTINGS, LAYOUT, TRADITIONAL, TRANSLATE, CLIPBOARD, EDIT, HIDE, SUGGESTION, DISMISS_SUGGESTION }

    var onSelect: (Int) -> Unit = {}
    var onNextWord: (String) -> Unit = {}
    var onSymbol: (String) -> Unit = {}
    var onDismiss: () -> Unit = {}
    var onPress: () -> Unit = {}
    var onTouch: () -> Unit = {}
    var onExpand: () -> Unit = {}
    var onMore: () -> Unit = {}
    var onDelete: (Int) -> Unit = {}
    var onTool: (Tool) -> Unit = {}

    var showPinyin = true
        set(value) {
            if (field == value) return
            field = value
            place()
        }
    var alignment = ToolbarAlignment.CENTER
        set(value) {
            if (field == value) return
            field = value
            place()
        }

    // ---- the row

    private var candidates: List<Candidate> = emptyList()
    private var starts = floatArrayOf(0f)
    private var highlighted = 0
    private var composing = false
    private var suggesting = false
    private var symbolic = false
    private var input = ""
    private var preedit = ""
    private var more = false
    private var asked = -1
    val showsCandidates: Boolean get() = composing || suggesting

    private val row = Scroller(this, vertical = false).apply {
        item = { x, _ -> find(x) }
        onTouch = { this@CandidateBar.onTouch() }
        onPress = { this@CandidateBar.onPress() }
        onSelect = ::select
        onLongPress = { i -> if (composing) candidates.getOrNull(i)?.let { onDelete(it.index) } }
        onScrolled = ::askForMore
    }

    private val rowButtons = Buttons(this)
    private val expand = rowButtons.add(Buttons.Button("展开候选", Icon.DOWN, reach = 0f) { if (suggesting) onDismiss() else onExpand() })

    // ---- the toolbar

    private val toolbar = Buttons(this)
    private fun tool(name: String, icon: Icon?, tool: Tool, text: String = "") =
        toolbar.add(Buttons.Button(name, icon, text) { onTool(tool) })

    private val mark = tool("打开设置", Icon.MARK, Tool.SETTINGS)
    private val layout = tool("切换九键或全键盘", Icon.NINE_KEYS, Tool.LAYOUT)
    private val traditional = tool("繁体输出", null, Tool.TRADITIONAL, "繁")
    private val translate = tool("AI 翻译", null, Tool.TRANSLATE, "译")
    private val clipboard = tool("剪贴板", Icon.CLIPBOARD, Tool.CLIPBOARD)
    private val edit = tool("文字编辑", Icon.CURSOR, Tool.EDIT)
    private val hide = tool("收起键盘", Icon.DOWN, Tool.HIDE)
    private val chip = tool("", Icon.PASTE, Tool.SUGGESTION)
    private val chipClose = tool("忽略粘贴建议", Icon.CLOSE, Tool.DISMISS_SUGGESTION)
    private val group = listOf(layout, traditional, translate, clipboard, edit)
    private var message: String? = null
    private var suggestion: String? = null

    private var candidatePaint = Pen.paint(style.candidateFont, style.fontSize)

    override fun styled() {
        candidatePaint = Pen.paint(style.candidateFont, style.fontSize)
        measure(0)
        place()
    }

    // ---- what it shows

    /** [highlight]: the one of [nextWords] that the space bar takes. */
    fun update(snapshot: Snapshot, nextWords: List<String> = emptyList(), symbols: List<String> = emptyList(), highlight: Int = -1) {
        composing = snapshot.isComposing
        symbolic = !composing && symbols.isNotEmpty()
        suggesting = symbolic || (!composing && nextWords.isNotEmpty())
        val list = if (suggesting) (if (symbolic) symbols else nextWords).mapIndexed { i, s -> Candidate(i, s) } else snapshot.candidates
        more = !suggesting && snapshot.hasMore
        highlighted = if (!suggesting) snapshot.highlighted else if (symbolic) -1 else highlight
        preedit = snapshot.preedit
        // Only some more at the end: the list stays where it is.
        val longer = snapshot.input == input && candidates.isNotEmpty() && list.size > candidates.size && list.subList(0, candidates.size) == candidates
        input = snapshot.input
        if (list != candidates) {
            val from = if (longer) candidates.size else 0
            candidates = list
            measure(from)
            if (!longer) row.changed()
            asked = -1
        }
        expand.icon = if (suggesting) Icon.CLOSE else Icon.DOWN
        expand.name = if (symbolic) "关闭标点" else if (suggesting) "关闭联想" else "展开候选"
        place()
    }

    private fun measure(from: Int) {
        val out = starts.copyOf(candidates.size + 1)
        out[0] = EDGE
        for (i in from until candidates.size) {
            val width = ceil(candidatePaint.measureText(candidates[i].text))
            out[i + 1] = out[i] + if (symbolic) max(41f, width + 18) else max(42f, width + 24)
        }
        starts = out
    }

    /** [message] takes the place of the round buttons; [suggestion] is a text just copied on another device. */
    fun setToolbar(
        nineKeys: Boolean, isTraditional: Boolean, translating: Boolean, editing: Boolean, clipboardOpen: Boolean, message: String?, suggestion: String? = null,
    ) {
        layout.icon = if (nineKeys) Icon.KEYBOARD else Icon.NINE_KEYS
        layout.name = if (nineKeys) "切换到全键盘" else "切换到九键"
        traditional.on = isTraditional
        translate.on = translating
        edit.on = editing
        clipboard.on = clipboardOpen
        this.message = message
        val flat = suggestion?.trim()?.replace(Regex("\\s+"), " ").orEmpty()
        this.suggestion = flat.take(40).takeIf { message == null && flat.isNotEmpty() && !editing }
        chip.text = this.suggestion.orEmpty()
        chip.name = "粘贴另一台设备上复制的：${flat.take(80)}"
        place()
    }

    // ---- places

    private val rowTop: Float get() = if (showPinyin && composing) PINYIN else style.topInset

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = place()

    private fun place() {
        row.frame.set(0f, rowTop, max(0f, w - EXPAND), h)
        row.length = starts[candidates.size] + EDGE
        expand.frame.set(w - EXPAND, rowTop, w, h)

        val size = Buttons.ROUND
        // The keys begin a little below the bar: that space counts, too.
        val middle = h / 2 + style.topInset / 2
        fun circle(b: Buttons.Button, x: Float, s: Float) = b.frame.set(x, middle - s / 2, x + s, middle + s / 2)
        circle(mark, 10f, size)
        circle(hide, w - 10 - size, size)
        val start = mark.frame.right + 10
        val end = hide.frame.left - 10
        val n = group.size
        val each = min(size, max(28f, floor((end - start - (n - 1) * 4) / n)))
        val space = ((end - start - n * each) / n).coerceIn(4f, 12f)   // one group, wherever it stands
        val whole = n * each + (n - 1) * space
        val x = when (alignment) {
            ToolbarAlignment.LEADING -> start
            ToolbarAlignment.CENTER -> (w - whole) / 2
            ToolbarAlignment.TRAILING -> end - whole
        }.coerceAtMost(end - whole).coerceAtLeast(start)
        val chipShown = suggestion != null
        group.forEachIndexed { i, b ->
            circle(b, x + i * (each + space), each)
            b.visible = message == null && !chipShown
        }
        chip.visible = chipShown
        chipClose.visible = chipShown
        if (chipShown) {
            val width = min(end - start - 32, pen.font(14f).measureText(chip.text) + 44)
            chip.frame.set(start, middle - 17, start + width, middle + 17)
            circle(chipClose, chip.frame.right + 2, 28f)
        }
        invalidate()
    }

    /** Nothing lies here that a finger could press. */
    fun isFree(x: Float, y: Float): Boolean =
        if (showsCandidates) x < row.frame.right && find(x + row.offset) == null else toolbar.at(x, y) == null

    private fun find(x: Float): Int? {
        if (!showsCandidates || candidates.isEmpty() || x >= starts[candidates.size]) return null
        var low = 0
        var high = candidates.size - 1
        while (low < high) {
            val middle = (low + high + 1) / 2
            if (starts[middle] <= x) low = middle else high = middle - 1
        }
        return low
    }

    private fun select(i: Int) {
        val c = candidates.getOrNull(i) ?: return
        if (symbolic) onSymbol(c.text) else if (suggesting) onNextWord(c.text) else onSelect(c.index)
    }

    private fun askForMore() {
        if (!more || asked == candidates.size) return
        val last = find(row.offset + row.frame.width()) ?: candidates.size
        if (last < candidates.size - 8) return
        asked = candidates.size
        onMore()
    }

    // ---- fingers

    /** A key was pressed: the word another finger still rests on comes first. */
    fun finishTap() = row.finish()

    override fun down(f: Finger) {
        if (showsCandidates) {
            if (!rowButtons.down(f) && f.x < row.frame.right) row.down(f)
        } else {
            toolbar.down(f)
        }
    }

    override fun move(f: Finger) = if (toolbar.has(f)) toolbar.move(f) else if (rowButtons.has(f)) rowButtons.move(f) else row.move(f)
    override fun up(f: Finger) = if (toolbar.has(f)) toolbar.up(f) else if (rowButtons.has(f)) rowButtons.up(f) else row.up(f)
    override fun cancel(f: Finger) = if (toolbar.has(f)) toolbar.cancel(f) else if (rowButtons.has(f)) rowButtons.cancel(f) else row.cancel(f)
    override fun computeScroll() = row.computeScroll()

    // ---- drawing

    override fun paint(c: Canvas) = if (showsCandidates) paintRow(c) else paintToolbar(c)

    private fun paintRow(c: Canvas) {
        if (composing && showPinyin) {
            val font = pen.font(13f)
            val s = TextUtils.ellipsize(preedit, font, w - 28, TextUtils.TruncateAt.START).toString()
            Pen.left(c, s, 14f, 1 + (PINYIN - 1) / 2, font, style.secondaryText)
        }
        val f = row.frame
        c.save()
        c.clipRect(f)
        c.translate(-row.offset, 0f)
        val box = min(f.height() - 2, boxHeight(style.fontSize))
        for (i in (find(row.offset) ?: 0) until candidates.size) {
            if (starts[i] > row.offset + f.width()) break
            paintCandidate(c, pen, style, candidatePaint, candidates[i].text, starts[i] + 2, f.centerY() - box / 2, starts[i + 1] - starts[i] - 4, box, candidates[i].index == highlighted, row.glow.of(i), box * 0.36f)
        }
        c.restore()
        pen.box(c, style.separator, w - EXPAND, rowTop + 10, hair, h - rowTop - 20, 0f)
        val lit = rowButtons.glow.of(expand)
        pen.icon(c, expand.icon!!, expand.frame.centerX(), expand.frame.centerY(), if (suggesting) 17f else 21f, Style.alpha(style.keyText, 1 - 0.6f * lit))
        if (more) askForMore()
    }

    private fun paintToolbar(c: Canvas) {
        for (b in listOf(mark, hide) + if (message == null && suggestion == null) group else emptyList()) paintRound(c, pen, style, b, toolbar.glow.of(b))
        message?.let {
            val left = mark.frame.right + 10
            val right = hide.frame.left - 10
            Pen.center(c, it, (left + right) / 2, mark.frame.centerY(), pen.font(13f), style.secondaryText, right - left, 0.7f)
        }
        if (suggestion != null) {
            val f = chip.frame
            pen.box(c, style.highlight, f, f.height() / 2)
            if (toolbar.glow.of(chip) > 0) pen.box(c, Style.alpha(Color.BLACK, 0.1f * toolbar.glow.of(chip)), f, f.height() / 2)
            pen.icon(c, Icon.PASTE, f.left + 20, f.centerY(), 15f, style.keyText)
            val font = pen.font(14f)
            val s = TextUtils.ellipsize(chip.text, font, f.width() - 43, TextUtils.TruncateAt.END).toString()
            Pen.left(c, s, f.left + 32, f.centerY(), font, style.keyText)
            pen.icon(c, Icon.CLOSE, chipClose.frame.centerX(), chipClose.frame.centerY(), 16f, style.secondaryText)
        }
    }

    override fun spots(): List<Spot> = if (!showsCandidates) {
        toolbar.spots() + listOfNotNull(message?.let { Spot(RectF(mark.frame.right, 0f, hide.frame.left, h), it) {} })
    } else {
        candidates.indices.mapNotNull { i ->
            val left = starts[i] - row.offset
            val right = starts[i + 1] - row.offset
            if (right <= 0 || left >= row.frame.right) null
            else Spot(RectF(max(0f, left), row.frame.top, min(right, row.frame.right), row.frame.bottom), candidates[i].text, candidates[i].index == highlighted) { select(i) }
        } + rowButtons.spots()
    }

    companion object {
        const val PINYIN = 17f
        private const val EXPAND = 46f
        private const val EDGE = 6f

        /** The box behind a candidate, sized by its characters: the height of a line differs a lot between fonts. */
        fun boxHeight(size: Float): Float = round(size * 1.62f)

        /** No more than what is in it: the room belongs to the app above the keyboard. */
        fun height(style: Style, showPinyin: Boolean): Float {
            val box = boxHeight(style.fontSize)
            return if (showPinyin) max(Buttons.ROUND + 8, PINYIN + box + 3) else max(Buttons.ROUND, box) + 8
        }

        fun paintCandidate(
            c: Canvas, pen: Pen, style: Style, font: TextPaint, text: String, x: Float, y: Float, w: Float, h: Float, on: Boolean, pressed: Float, radius: Float,
        ) {
            val r = min(radius, w / 2)
            if (on) pen.box(c, style.candidateFill, x, y, w, h, r)
            if (pressed > 0) {
                val color = if (on) Style.alpha(Color.BLACK, 0.22f) else style.pressedCandidate
                pen.box(c, Style.alpha(color, pressed * (color ushr 24) / 255), x, y, w, h, r)
            }
            Pen.center(c, text, x + w / 2, y + h / 2, font, if (on) style.onAccent else style.keyText, w - 4, 0.5f)
        }

        /** A round button; filled with the accent colour while its feature is on. */
        fun paintRound(c: Canvas, pen: Pen, style: Style, b: Buttons.Button, pressed: Float) {
            val f = b.frame
            val x = f.centerX()
            val y = f.centerY()
            val scale = 1 - 0.08f * pressed
            c.save()
            c.scale(scale, scale, x, y)
            pen.box(c, if (b.on) style.accent else if (pressed > 0) style.pressedRound else style.round, f, f.width() / 2)
            val color = if (b.on) style.onAccent else Style.alpha(style.keyText, 0.85f)
            val icon = b.icon
            if (icon != null) pen.icon(c, icon, x, y, if (icon == Icon.MARK) f.width() - 10 else 18f, color)
            else Pen.center(c, b.text, x, y, pen.font(16f, 500), color)
            c.restore()
        }
    }
}
