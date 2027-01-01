package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.RectF
import kotlin.math.floor
import kotlin.math.min

/**
 * In the place of the keys: at the left a pad to move the caret, four arrows (held to repeat) around 选择, from
 * which on the arrows choose text, and in its corners the longer jumps; at the right copy, cut, paste, delete.
 */
class EditPanel(context: Context, style: Style) : Part(context, style) {
    enum class Command { LEFT, RIGHT, UP, DOWN, LINE_START, LINE_END, TEXT_START, TEXT_END, SELECT, COPY, CUT, PASTE, DELETE, CLOSE }

    var onCommand: (Command) -> Unit = {}
    var onFeedback: () -> Unit = {}

    /** The arrows choose text; lights up the middle of the pad. */
    var selecting = false
        set(value) {
            if (field == value) return
            field = value
            disc.text = if (value) "取消" else "选择"
            disc.name = disc.text
            disc.on = value
            invalidate()
        }

    private val buttons = Buttons(this)
    private fun button(command: Command, name: String, icon: Icon?, text: String, kind: Buttons.Kind, reach: Float = 0f) =
        buttons.add(Buttons.Button(name, icon, text, kind, reach) {
            onFeedback()
            onCommand(command)
        })

    private val corners: List<Buttons.Button>
    private val arrows: List<Buttons.Button>
    private val disc: Buttons.Button
    private val rows: List<Buttons.Button>
    private val close: Buttons.Button
    private val grid: List<Buttons.Button>
    private val pad = RectF()
    private val list = RectF()

    init {
        val down = Buttons.Kind.DOWN
        val repeating = Buttons.Kind.REPEATING
        disc = button(Command.SELECT, "选择", null, "选择", down)
        val lineStart = button(Command.LINE_START, "行首", Icon.LINE_START, "行首", down)
        val lineEnd = button(Command.LINE_END, "行尾", Icon.LINE_END, "行尾", down)
        val textStart = button(Command.TEXT_START, "开头", Icon.TEXT_START, "开头", down)
        val textEnd = button(Command.TEXT_END, "末尾", Icon.TEXT_END, "末尾", down)
        val up = button(Command.UP, "光标上移", Icon.UP, "", repeating)
        val left = button(Command.LEFT, "光标左移", Icon.LEFT, "", repeating)
        val right = button(Command.RIGHT, "光标右移", Icon.RIGHT, "", repeating)
        val below = button(Command.DOWN, "光标下移", Icon.DOWN, "", repeating)
        corners = listOf(lineStart, lineEnd, textStart, textEnd)
        arrows = listOf(up, left, right, below)
        grid = listOf(lineStart, up, lineEnd, left, disc, right, textStart, below, textEnd)
        rows = listOf(
            button(Command.COPY, "复制", Icon.COPY, "复制", Buttons.Kind.UP),
            button(Command.CUT, "剪切", Icon.CUT, "剪切", Buttons.Kind.UP),
            button(Command.PASTE, "粘贴", Icon.PASTE, "粘贴", Buttons.Kind.UP),
            button(Command.DELETE, "删除", Icon.DELETE, "删除", repeating),
        )
        close = button(Command.CLOSE, "返回键盘", Icon.KEYBOARD, "返回键盘", Buttons.Kind.UP)
    }

    override fun styled() = place()
    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = place()

    private fun place() {
        val gap = style.keyGap + 1.5f
        val left = style.sideInset
        val right = w - style.sideInset
        val top = style.topInset
        val bottom = h - style.bottomInset - 1
        val closeHeight = min(42f, (bottom - top) * 0.18f)
        val height = bottom - top - closeHeight - gap
        pad.set(left, top, left + floor((right - left - gap) * 0.62f), top + height)
        list.set(pad.right + gap, top, right, top + height)
        // A cross as wide as its middle; the corners take what is left.
        val inner = RectF(pad).apply { inset(5f, 5f) }
        val mw = min(inner.width() * 0.38f, 96f) / 2
        val mh = inner.height() * 0.18f
        val xs = floatArrayOf(inner.left, inner.centerX() - mw, inner.centerX() + mw, inner.right)
        val ys = floatArrayOf(inner.top, inner.centerY() - mh, inner.centerY() + mh, inner.bottom)
        grid.forEachIndexed { i, b -> b.frame.set(xs[i % 3], ys[i / 3], xs[i % 3 + 1], ys[i / 3 + 1]) }
        val side = min(min(disc.frame.width(), disc.frame.height() + 8), 66f) / 2
        disc.frame.set(inner.centerX() - side, inner.centerY() - side, inner.centerX() + side, inner.centerY() + side)
        rows.forEachIndexed { i, b -> b.frame.set(list.left + 4, list.top + height / 4 * i + 3, list.right - 4, list.top + height / 4 * (i + 1) - 3) }
        close.frame.set(left, bottom - closeHeight, right, bottom)
        invalidate()
    }

    override fun down(f: Finger) {
        buttons.down(f)
    }

    override fun move(f: Finger) = buttons.move(f)
    override fun up(f: Finger) = buttons.up(f)
    override fun cancel(f: Finger) = buttons.cancel(f)
    fun reset() = buttons.clear()

    override fun paint(c: Canvas) {
        pen.box(c, style.key, pad, style.keyRadius + 8)
        pen.box(c, style.key, list, style.keyRadius + 8)
        fun lit(b: Buttons.Button, color: Int, radius: Float) {
            val on = buttons.glow.of(b)
            if (on > 0) pen.box(c, Style.alpha(color, on * (color ushr 24) / 255), b.frame, radius)
        }
        for (b in arrows) {
            lit(b, style.highlight, style.keyRadius + 4)
            pen.icon(c, b.icon!!, b.frame.centerX(), b.frame.centerY(), 30f, style.accentText)
        }
        for (b in corners) {
            lit(b, style.pressedCandidate, style.keyRadius + 4)
            val x = b.frame.centerX()
            val y = b.frame.centerY()
            val font = pen.font(11f)
            if (b.frame.height() < 42) {
                val text = font.measureText(b.text)
                pen.icon(c, b.icon!!, x - (text + 3) / 2, y, 16f, style.secondaryText)
                Pen.left(c, b.text, x - (text + 21) / 2 + 21, y, font, style.secondaryText)
            } else {
                pen.icon(c, b.icon!!, x, y - 9, 18f, style.secondaryText)
                Pen.center(c, b.text, x, y + 10, font, style.secondaryText)
            }
        }
        val round = disc.frame.width() / 2
        pen.box(c, if (selecting) style.accent else style.highlight, disc.frame, round)
        lit(disc, if (selecting) Style.alpha(Color.BLACK, 0.2f) else Style.alpha(style.accent, if (style.dark) 0.5f else 0.3f), round)
        Pen.center(c, disc.text, disc.frame.centerX(), disc.frame.centerY(), pen.font(15f, 500), if (selecting) style.onAccent else style.accentText)

        pen.box(c, if (buttons.glow.of(close) > 0) style.pressedKey else style.key, close.frame, style.keyRadius + 2)
        for (b in rows + close) {
            if (b !== close) lit(b, style.pressedCandidate, style.keyRadius + 4)
            // The titles of the list begin at the same place.
            val space = if (b === close) 7f else 10f
            val font = pen.font(15.5f)
            val x = b.frame.centerX() - (24 + space + font.measureText(b.text)) / 2
            pen.icon(c, b.icon!!, x + 12, b.frame.centerY(), 20f, style.keyText)
            Pen.left(c, b.text, x + 24 + space, b.frame.centerY(), font, style.keyText)
        }
        for (i in 1..3) pen.box(c, style.separator, list.left + 14, list.top + list.height() / 4 * i - hair / 2, list.width() - 28, hair, 0f)
    }

    override fun spots(): List<Spot> = buttons.spots()
}
