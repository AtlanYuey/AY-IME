package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * What floats over the keys and may cover the bar above them: the balloon of a pressed key, the bubble with
 * the choices of a held one, short messages. Nothing can be drawn outside of the keyboard, so above the
 * first row, where there is less room than a balloon needs, it reaches down over the key.
 */
class Overlay(context: Context, style: Style) : Part(context, style) {
    private val handler = Handler(Looper.getMainLooper())
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply { maskFilter = BlurMaskFilter(4f * density, BlurMaskFilter.Blur.NORMAL) }
    private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.style = Paint.Style.STROKE }

    // ---- the balloon

    private var text = ""
    private val key = RectF()
    private val path = Path()
    private val bubble = RectF()

    /** The key it stands on. */
    var owner = -1
        private set
    private val hide = Runnable { hideBalloon() }

    /** [frame] in a part that begins [top] pixels below. */
    fun showBalloon(text: String, frame: RectF, top: Int, owner: Int) {
        handler.removeCallbacks(hide)
        this.text = text
        this.owner = owner
        key.set(frame)
        key.offset(0f, top / density)
        shape()
        invalidate()
    }

    fun hideBalloon(after: Long = 0) {
        handler.removeCallbacks(hide)
        if (owner < 0) return
        if (after > 0) {
            handler.postDelayed(hide, after)
            return
        }
        owner = -1
        onHidden()
        invalidate()
    }

    /** The key under the balloon shows again that it is pressed. */
    var onHidden: () -> Unit = {}

    private fun shape() {
        val k = key
        val spread = min(12f, k.width() * 0.45f)
        val height = max(44f, k.height() * 1.05f)
        val width = k.width() + spread * 2
        // It always covers the key.
        val x = min((k.centerX() - width / 2).coerceIn(3f, max(3f, w - width - 3)), k.left)
        val end = max(x + width, k.right)
        val top = max(k.top - 6 - height, 2f)
        val neck = max(k.top - 6, top + 44)
        bubble.set(x, top, end, neck)
        val r = style.keyRadius
        val foot = min(max(k.top + min(10f, k.height() * 0.3f), neck + 14), k.bottom - r)
        val middle = (neck + foot) / 2
        val round = r + 2
        path.rewind()
        path.moveTo(x, top + round)
        path.arcTo(x, top, x + 2 * round, top + 2 * round, 180f, 90f, false)
        path.lineTo(end - round, top)
        path.arcTo(end - 2 * round, top, end, top + 2 * round, 270f, 90f, false)
        path.lineTo(end, neck)
        path.cubicTo(end, middle, k.right, middle, k.right, foot)
        path.lineTo(k.right, k.bottom - r)
        path.arcTo(k.right - 2 * r, k.bottom - 2 * r, k.right, k.bottom, 0f, 90f, false)
        path.lineTo(k.left + r, k.bottom)
        path.arcTo(k.left, k.bottom - 2 * r, k.left + 2 * r, k.bottom, 90f, 90f, false)
        path.lineTo(k.left, foot)
        path.cubicTo(k.left, middle, x, middle, x, neck)
        path.close()
    }

    // ---- the choices

    private var choices: List<KeyChoice> = emptyList()
    private val choicesFrame = RectF()
    private var choiceWidth = 0f
    private var toLeft = false

    var chosen: Int? = null
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }

    /** The first choice lies right above the key, so that a short swipe takes it; the others beside it,
     *  towards the middle of the keyboard. */
    fun showChoices(list: List<KeyChoice>, frame: RectF, top: Int) {
        choices = list
        val k = RectF(frame).apply { offset(0f, top / density) }
        choiceWidth = min(if (list.any { it.title.length > 1 }) 84f else max(40f, k.width() + 6), (w - 6 - 2 * INSET) / list.size)
        val height = k.height().coerceIn(44f, 52f) + 2 * INSET
        toLeft = k.centerX() > w / 2
        val first = k.centerX() - choiceWidth / 2 - INSET
        val width = choiceWidth * list.size + 2 * INSET
        val x = min(max(if (toLeft) first - choiceWidth * (list.size - 1) else first, 3f), w - 3 - width)
        val y = max(k.top - 8 - height, 2f)
        choicesFrame.set(x, y, x + width, y + height)
        chosen = null
        invalidate()
    }

    fun hideChoices() {
        if (choices.isEmpty()) return
        choices = emptyList()
        chosen = null
        invalidate()
    }

    private fun place(i: Int) = choicesFrame.left + INSET + choiceWidth * if (toLeft) choices.size - 1 - i else i
    fun choiceAt(x: Float): Int? = choices.indices.minByOrNull { abs(place(it) + choiceWidth / 2 - x) }

    // ---- messages

    private var message = ""
    private var messageTop = 0f
    private var messageSince = 0.0

    fun toast(text: String, top: Float) {
        message = text
        messageTop = top
        messageSince = Pen.now()
        invalidate()
    }

    /** What was said last, for the tests. */
    val lastMessage: String get() = message.takeIf { Pen.now() - messageSince < LONG }.orEmpty()

    // ---- drawing

    override fun paint(c: Canvas) {
        if (owner >= 0) {
            shadow.color = Style.alpha(Color.BLACK, if (style.dark) 0.42f else 0.22f)
            c.save()
            c.translate(0f, 1f)
            c.drawPath(path, shadow)
            c.restore()
            pen.fill.color = style.popup
            c.drawPath(path, pen.fill)
            edge.color = style.popupEdge
            edge.strokeWidth = hair
            c.drawPath(path, edge)
            Pen.center(c, text, bubble.centerX(), bubble.centerY() + 2, pen.font(if (text.length > 1) 24f else 34f, 300), style.keyText, bubble.width() - 4, 0.5f)
        }
        if (choices.isNotEmpty()) paintChoices(c)
        if (message.isNotEmpty()) paintMessage(c)
    }

    private fun paintChoices(c: Canvas) {
        val f = choicesFrame
        val r = style.keyRadius + INSET
        shadow.color = Style.alpha(Color.BLACK, if (style.dark) 0.5f else 0.24f)
        c.drawRoundRect(f.left, f.top + 2, f.right, f.bottom + 2, r, r, shadow)
        pen.box(c, style.popup, f, r)
        edge.color = style.popupEdge
        edge.strokeWidth = hair
        c.drawRoundRect(f, r, r, edge)
        choices.forEachIndexed { i, choice ->
            val x = place(i)
            val on = i == chosen
            if (on) pen.box(c, style.accent, x, f.top + INSET, choiceWidth, f.height() - 2 * INSET, style.keyRadius)
            Pen.center(c, choice.title, x + choiceWidth / 2, f.centerY(), pen.font(if (choice.title.length > 1) 17f else 24f), if (on) style.onAccent else style.keyText, choiceWidth - 4)
        }
    }

    private fun paintMessage(c: Canvas) {
        val t = Pen.now() - messageSince
        if (t > LONG) {
            message = ""
            return
        }
        val alpha = min(1.0, min(t / 0.18, (LONG - t) / 0.3)).toFloat()
        val font = pen.font(13f, 500)
        val width = min(w - 40, font.measureText(message) + 30)
        pen.box(c, Style.alpha(0xff1a1a1a.toInt(), 0.88f * alpha), (w - width) / 2, messageTop, width, 32f, 16f)
        Pen.center(c, message, w / 2, messageTop + 16, font, Style.alpha(Color.WHITE, alpha), width - 20)
        if (alpha < 1) postInvalidateOnAnimation() else postInvalidateDelayed(((LONG - 0.3 - t) * 1000).toLong().coerceAtLeast(16))
    }

    private companion object {
        const val INSET = 5f
        const val LONG = 2.0
    }
}
