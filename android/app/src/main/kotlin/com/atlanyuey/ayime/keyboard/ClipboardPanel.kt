package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.RectF
import android.text.Layout as TextLayout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import com.atlanyuey.ayime.sync.Clip
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Over the keys: the texts copied on this device and on the others of the group, newest first. A tap types one;
 * pushed away to the left it is removed.
 */
class ClipboardPanel(context: Context, style: Style) : Part(context, style) {
    /** [origin]: the name of the device; null: this one. */
    data class Item(val clip: Clip, val origin: String?)

    var onPick: (String) -> Unit = {}
    var onClose: () -> Unit = {}
    var onRead: () -> Unit = {}
    var onRemove: (Clip) -> Unit = {}
    var onClear: () -> Unit = {}
    var onPress: () -> Unit = {}
    var header = 52f
        set(value) {
            field = value
            place()
        }

    private var items: List<Item> = emptyList()
    private var summary: String? = null
    private var armed = -10.0
    private val rows = ArrayList<StaticLayout>()
    private var tops = floatArrayOf(0f)
    private val body = Pen.paint(Fonts.system(400), 16f)

    private val list = Scroller(this, vertical = true).apply {
        item = { _, y -> tops.indexOfLast { it <= y }.takeIf { it in items.indices } }
        onPress = { this@ClipboardPanel.onPress() }
        onSelect = { items.getOrNull(it)?.let { i -> onPick(i.clip.text) } }
    }
    private val buttons = Buttons(this)
    private val close = buttons.add(Buttons.Button("收起剪贴板", Icon.UP) { onClose() })
    private val clear = buttons.add(Buttons.Button("清空", Icon.TRASH, "清空", reach = 3f) { clearPressed() })
    private val read = buttons.add(Buttons.Button("读取当前剪贴板", Icon.PASTE, "读取", reach = 3f) { onRead() })

    /** A row that a finger pushes away, and how far. */
    private var pushed = -1
    private var pusher = -1
    private var push = 0f

    /** [summary]: which devices are connected; null if there are no others. */
    fun update(items: List<Item>, summary: String?) {
        this.summary = summary
        if (items != this.items) {
            this.items = items
            pushed = -1
            measure()
        }
        place()
    }

    override fun styled() {
        measure()
        place()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        measure()
        place()
    }

    private fun measure() {
        val width = (w - 32).toInt()
        rows.clear()
        tops = FloatArray(items.size + 1)
        if (width <= 0) return
        items.forEachIndexed { i, item ->
            // Runs of blanks become one, so that texts of many lines stay readable in two.
            val s = item.clip.text.take(400).trim().replace(Regex("\\s+"), " ")
            val layout = StaticLayout.Builder.obtain(s, 0, s.length, body, width).setMaxLines(2).setEllipsize(TextUtils.TruncateAt.END)
                .setIncludePad(false).setBreakStrategy(TextLayout.BREAK_STRATEGY_SIMPLE).build()
            rows += layout
            tops[i + 1] = tops[i] + layout.height + META + 22
        }
    }

    private fun place() {
        val size = Buttons.ROUND
        close.frame.set(w - 12 - size, (header - size) / 2, w - 12, (header + size) / 2)
        var right = close.frame.left - 8
        clear.visible = items.isNotEmpty()
        clear.text = if (Pen.now() - armed < 3) "确认清空" else "清空"
        for (b in listOf(clear, read)) {
            if (!b.visible) continue
            val width = pen.font(12.5f, 500).measureText(b.text) + 38
            b.frame.set(right - width, header / 2 - 15, right, header / 2 + 15)
            right = b.frame.left - 6
        }
        list.frame.set(0f, header, w, h)
        list.length = tops.last()
        invalidate()
    }

    private fun clearPressed() {
        if (Pen.now() - armed < 3) {
            armed = -10.0
            onClear()
        } else {
            armed = Pen.now()
            postDelayed(::place, 3050)
        }
        place()
    }

    override fun down(f: Finger) {
        if (!buttons.down(f) && f.y > header) list.down(f)
    }

    override fun move(f: Finger) {
        if (buttons.has(f)) return buttons.move(f)
        if (pusher < 0 && f.dx < -12 && abs(f.dx) > abs(f.dy) * 1.5f && f.startY > header) {
            val i = list.item(0f, f.startY - header + list.offset)
            if (i != null) {
                list.drop()
                pushed = i
                pusher = f.id
            }
        }
        if (pusher != f.id) return list.move(f)
        push = min(0f, f.dx + 12)
        invalidate()
    }

    override fun up(f: Finger) {
        if (buttons.has(f)) return buttons.up(f)
        if (pusher != f.id) return list.up(f)
        val item = items.getOrNull(pushed)
        val away = -push > PUSH
        release()
        if (away && item != null) onRemove(item.clip)
    }

    override fun cancel(f: Finger) {
        if (buttons.has(f)) return buttons.cancel(f)
        if (pusher != f.id) return list.cancel(f)
        release()
    }

    private fun release() {
        pusher = -1
        pushed = -1
        push = 0f
        invalidate()
    }

    override fun computeScroll() = list.computeScroll()

    override fun paint(c: Canvas) {
        val about = summary
        val room = (if (read.visible) read.frame.left else clear.frame.left) - 26
        if (about == null) {
            Pen.left(c, "剪贴板", 18f, header / 2, pen.font(15f, 600), style.keyText)
        } else {
            Pen.left(c, "剪贴板", 18f, header / 2 - 8, pen.font(15f, 600), style.keyText)
            val font = pen.font(11f)
            Pen.left(c, TextUtils.ellipsize(about, font, room, TextUtils.TruncateAt.END).toString(), 18f, header / 2 + 10, font, style.secondaryText)
        }
        for (b in listOf(read, clear)) {
            if (!b.visible) continue
            pen.box(c, if (buttons.glow.of(b) > 0) style.pressedRound else style.round, b.frame, 15f)
            val color = if (b === clear && b.text.length > 2) RED else style.keyText
            pen.icon(c, b.icon!!, b.frame.left + 18, header / 2, 14f, color)
            Pen.left(c, b.text, b.frame.left + 28, header / 2, pen.font(12.5f, 500), color)
        }
        CandidateBar.paintRound(c, pen, style, close, buttons.glow.of(close))
        pen.box(c, style.separator, 0f, header - hair, w, hair, 0f)
        if (items.isEmpty()) {
            val s = if (about == null) "复制的文字会出现在这里" else "在任何一台设备上复制的文字都会出现在这里"
            return Pen.center(c, s, w / 2, (header + h) / 2, pen.font(14f), style.secondaryText, w - 56)
        }
        c.save()
        c.clipRect(0f, header, w, h)
        for (i in items.indices) {
            val top = header + tops[i] - list.offset
            val height = tops[i + 1] - tops[i]
            if (top + height < header) continue
            if (top > h) break
            val dx = if (i == pushed) push else 0f
            if (dx < 0) {
                pen.box(c, if (-dx > PUSH) RED else Style.alpha(RED, 0.7f), w + dx, top, -dx, height, 0f)
                if (-dx > 50) Pen.center(c, "删除", w + dx + min(-dx / 2, 40f), top + height / 2, pen.font(15f, 500), Color.WHITE)
            }
            val lit = list.glow.of(i)
            if (lit > 0) pen.box(c, Style.alpha(style.separator, lit * (style.separator ushr 24) / 255), dx, top, w, height, 0f)
            c.save()
            c.translate(16 + dx, top + 10)
            (rows[i].paint as TextPaint).color = style.keyText
            rows[i].draw(c)
            c.restore()
            val meta = listOfNotNull(items[i].origin, ago(items[i].clip.time)).joinToString(" · ")
            Pen.left(c, meta, 16 + dx, top + height - 10 - META / 2, pen.font(12f), style.secondaryText)
            pen.box(c, style.separator, 18f, top + height - hair, w - 36, hair, 0f)
        }
        c.restore()
    }

    override fun spots(): List<Spot> = buttons.spots() + items.indices.mapNotNull { i ->
        val top = header + tops[i] - list.offset
        val bottom = header + tops[i + 1] - list.offset
        if (bottom <= header || top >= h) null else Spot(RectF(0f, max(top, header), w, min(bottom, h)), items[i].clip.text) { onPick(items[i].clip.text) }
    }

    companion object {
        private const val META = 16f
        private const val PUSH = 110f
        private const val RED = 0xffff453a.toInt()

        fun ago(time: Long): String {
            val s = (System.currentTimeMillis() - time) / 1000
            return when {
                s < 60 -> "刚刚"
                s < 3600 -> "${s / 60} 分钟前"
                s < 86400 -> "${s / 3600} 小时前"
                else -> "${s / 86400} 天前"
            }
        }
    }
}
