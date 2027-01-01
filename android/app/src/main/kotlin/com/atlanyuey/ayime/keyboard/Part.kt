package com.atlanyuey.ayime.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.os.SystemClock
import android.text.TextPaint
import android.view.View
import kotlin.math.max

/** A finger on a part of the keyboard. Places in dp, times in seconds since the phone started. */
class Finger(val id: Int, var x: Float, var y: Float, var time: Double) {
    var startX = x
    var startY = y
    var startTime = time
    val seconds: Double get() = time - startTime
    val dx: Float get() = x - startX
    val dy: Float get() = y - startY
    val moved: Double get() = kotlin.math.hypot(dx, dy).toDouble()
}

/** Something that can be pressed, for TalkBack and for the tests. */
class Spot(val frame: RectF, val name: String, val selected: Boolean = false, val press: () -> Unit)

/**
 * A part of the keyboard: draws itself, in dp, and gets its fingers from [KeyboardView], which alone
 * sees the touches: what one finger pressed has to count before what the next one does, wherever they are.
 */
@SuppressLint("ViewConstructor")
abstract class Part(context: Context, style: Style) : View(context) {
    protected val density = resources.displayMetrics.density
    protected val pen = Pen(context)
    protected val w: Float get() = width / density
    protected val h: Float get() = height / density

    /** As thin as the screen can draw. */
    protected val hair: Float get() = max(1f, density / 3) / density

    var style = style
        set(value) {
            if (field == value) return
            field = value
            styled()
            invalidate()
        }

    init {
        isHapticFeedbackEnabled = false
        isSoundEffectsEnabled = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO   // see KeyboardView
    }

    protected open fun styled() {}

    final override fun onDraw(canvas: Canvas) {
        canvas.scale(density, density)
        paint(canvas)
    }

    protected abstract fun paint(c: Canvas)

    open fun down(f: Finger) {}
    open fun move(f: Finger) {}
    open fun up(f: Finger) {}

    /** The system took the finger away. */
    open fun cancel(f: Finger) {}

    /** What is on it now. */
    open fun spots(): List<Spot> = emptyList()
}

/** Draws texts and icons. */
class Pen(private val context: Context) {
    val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = HashMap<Pair<Float, Int>, TextPaint>()
    private val icons = HashMap<Icon, Drawable>()
    private val rect = RectF()

    fun box(c: Canvas, color: Int, x: Float, y: Float, w: Float, h: Float, radius: Float) {
        fill.color = color
        c.drawRoundRect(x, y, x + w, y + h, radius, radius, fill)
    }

    fun box(c: Canvas, color: Int, r: RectF, radius: Float) = box(c, color, r.left, r.top, r.width(), r.height(), radius)

    /** The font of the phone. */
    fun font(size: Float, weight: Int = 400): TextPaint = text.getOrPut(size to weight) { paint(Fonts.system(weight), size) }

    fun icon(c: Canvas, icon: Icon, x: Float, y: Float, size: Float, color: Int) {
        val drawable = icons.getOrPut(icon) { context.getDrawable(icon.id)!!.mutate() }
        drawable.setTint(color)
        c.save()
        c.translate(x - size / 2, y - size / 2)
        // Drawables take whole numbers: drawn large and scaled down.
        c.scale(size / GRID, size / GRID)
        drawable.setBounds(0, 0, GRID, GRID)
        drawable.draw(c)
        c.restore()
    }

    companion object {
        private const val GRID = 960

        fun paint(font: Typeface, size: Float) = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply {
            typeface = font
            textSize = size
        }

        /** The middle of a character above the line it stands on, for Chinese and for capitals, in every font. */
        private const val MIDDLE = 0.37f

        /** How far to move a mark so that what is visible of it is in the middle. Chinese marks are as wide as
         *  a character with the ink in one corner (，。【》？): on a key they looked pushed aside. */
        private val shifts = HashMap<Triple<String, Typeface?, Float>, Float>()

        private fun shift(s: String, paint: Paint): Float {
            if (s.length > 2 || s.any(Char::isLetterOrDigit)) return 0f
            return shifts.getOrPut(Triple(s, paint.typeface, paint.textSize)) {
                val big = Paint(paint).apply { textSize = 200f }
                val ink = Rect()
                big.getTextBounds(s, 0, s.length, ink)
                if (ink.isEmpty) 0f else (big.measureText(s) / 2 - ink.exactCenterX()) * paint.textSize / 200
            }
        }

        /** [s] with its middle at ([x], [y]), smaller if it is wider than [room]. */
        fun center(c: Canvas, s: String, x: Float, y: Float, paint: TextPaint, color: Int, room: Float = Float.MAX_VALUE, smallest: Float = 0.6f) {
            if (s.isEmpty()) return
            paint.color = color
            val width = paint.measureText(s)
            val left = x - width / 2 + shift(s, paint)
            val base = y + paint.textSize * MIDDLE
            if (width <= room) return c.drawText(s, left, base, paint)
            val scale = (room / width).coerceAtLeast(smallest)
            c.save()
            c.scale(scale, scale, x, y)
            c.drawText(s, left, base, paint)
            c.restore()
        }

        fun left(c: Canvas, s: String, x: Float, y: Float, paint: TextPaint, color: Int) {
            paint.color = color
            c.drawText(s, x, y + paint.textSize * MIDDLE, paint)
        }

        fun now(): Double = SystemClock.uptimeMillis() / 1000.0
    }
}

/** What lights up under a finger: there at once, gone softly. */
class Glow<K>(private val view: View, private val fade: Double = 0.18) {
    private val pressed = HashSet<K>()
    private val released = HashMap<K, Double>()

    fun press(key: K) {
        pressed += key
        released.remove(key)
        view.invalidate()
    }

    fun release(key: K) {
        if (!pressed.remove(key)) return
        released[key] = Pen.now()
        view.invalidate()
    }

    fun clear() {
        pressed.clear()
        released.clear()
        view.invalidate()
    }

    /** 0…1. While something fades, the view is drawn again. */
    fun of(key: K): Float {
        if (key in pressed) return 1f
        val since = Pen.now() - (released[key] ?: return 0f)
        if (since >= fade) {
            released.remove(key)
            return 0f
        }
        view.postInvalidateOnAnimation()
        return (1 - since / fade).toFloat()
    }
}
