package com.atlanyuey.ayime.keyboard

import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.view.VelocityTracker
import android.view.MotionEvent
import android.widget.OverScroller
import com.atlanyuey.ayime.predict.Tap
import kotlin.math.abs
import kotlin.math.max

/**
 * A list on a part of the keyboard that scrolls, and taps on what is in it: candidates, the syllables of
 * the nine keys, copied texts.
 *
 * A tap belongs to the finger: it counts when it ends, or as soon as another finger lands on a key. It is not
 * lost because the finger slipped a little or because the list was filled anew under it (the last letter
 * is still being lifted), which happens all the time to somebody who types fast.
 */
class Scroller(private val part: Part, private val vertical: Boolean) {
    /** Where the list is seen, in the part. */
    val frame = RectF()

    /** How long the whole list is. */
    var length = 0f
        set(value) {
            field = value
            offset = offset.coerceIn(0f, most)
        }
    var offset = 0f
        private set

    /** What lies at a place of the list, counted from its beginning. */
    var item: (x: Float, y: Float) -> Int? = { _, _ -> null }
    var onSelect: (Int) -> Unit = {}

    /** A finger lands: what other fingers pressed comes first. May change the list. */
    var onTouch: () -> Unit = {}

    /** Click and tick: a finger rests on an item. */
    var onPress: () -> Unit = {}
    var onLongPress: ((Int) -> Unit)? = null
    var onScrolled: () -> Unit = {}
    val glow = Glow<Int>(part)

    private class Touch(val finger: Finger, val item: Int?, val list: Int) {
        var along = 0.0
        var across = 0.0
        var rests = true
        var given = false
    }

    private val touches = LinkedHashMap<Int, Touch>()
    private var list = 0
    private var dragging: Int? = null
    private var last = 0f
    private val speed = VelocityTracker.obtain()
    private val fling = OverScroller(part.context)
    private val handler = Handler(Looper.getMainLooper())
    private val density = part.resources.displayMetrics.density
    private val most: Float get() = max(0f, length - if (vertical) frame.height() else frame.width())

    /** Other items are in the list; not when some were only added at the end. */
    fun changed() {
        list++
        glow.clear()
        fling.forceFinished(true)
        offset = 0f
    }

    fun scrollTo(to: Float) {
        fling.forceFinished(true)
        offset = to.coerceIn(0f, most)
        part.invalidate()
    }

    private fun at(x: Float, y: Float): Int? =
        if (vertical) item(x - frame.left, y - frame.top + offset) else item(x - frame.left + offset, y - frame.top)

    // ---- fingers

    fun down(f: Finger) {
        // A tap on a list that still runs only stops it.
        val runs = !fling.isFinished && abs(fling.currVelocity) > 120 * density
        fling.forceFinished(true)
        finish()
        onTouch()
        val touch = Touch(f, if (runs) null else at(f.x, f.y), list)
        touches[f.id] = touch
        touch.item?.let {
            glow.press(it)
            handler.postAtTime({ give(touch) }, touch, android.os.SystemClock.uptimeMillis() + 40)
            onLongPress?.let { act ->
                handler.postAtTime({
                    if (touches[f.id] === touch && touch.rests) {
                        drop()
                        at(f.startX, f.startY)?.let(act)
                    }
                }, touch, android.os.SystemClock.uptimeMillis() + 600)
            }
        }
        if (dragging == null) speed.clear()
        track(f, MotionEvent.ACTION_DOWN)
    }

    private fun give(t: Touch) {
        if (t.given) return
        t.given = true
        onPress()
    }

    private fun track(f: Finger, action: Int) {
        val time = (f.time * 1000).toLong()
        val event = MotionEvent.obtain(time, time, action, f.x * density, f.y * density, 0)
        speed.addMovement(event)
        event.recycle()
    }

    fun move(f: Finger) {
        val t = touches[f.id] ?: return
        t.along = max(t.along, abs(if (vertical) f.dy else f.dx).toDouble())
        t.across = max(t.across, abs(if (vertical) f.dx else f.dy).toDouble())
        if (t.rests && !Tap.rests(t.along, t.across)) {
            t.rests = false
            handler.removeCallbacksAndMessages(t)
            t.item?.let(glow::release)
        }
        val place = if (vertical) f.y else f.x
        if (dragging == null && t.along > 10 && most > 0) {
            dragging = f.id
            last = if (vertical) f.startY else f.startX
        }
        if (dragging != f.id) return
        track(f, MotionEvent.ACTION_MOVE)
        offset = (offset + last - place).coerceIn(0f, most)
        last = place
        onScrolled()
        part.invalidate()
    }

    fun up(f: Finger) = end(f, cancelled = false)
    fun cancel(f: Finger) = end(f, cancelled = true)

    private fun end(f: Finger, cancelled: Boolean) {
        val t = touches.remove(f.id) ?: return
        val dragged = dragging == f.id
        if (dragged) dragging = null
        val counts = t.item != null && Tap.counts(t.along, t.across, f.seconds) &&
            (!cancelled || Tap.survivesCancel(max(t.along, t.across), f.seconds))
        if (counts) return select(t)
        handler.removeCallbacksAndMessages(t)
        t.item?.let(glow::release)
        if (!dragged || cancelled) return
        speed.computeCurrentVelocity(1000)
        val v = -(if (vertical) speed.yVelocity else speed.xVelocity).toInt()
        val from = (offset * density).toInt()
        val end = (most * density).toInt()
        if (vertical) fling.fling(0, from, 0, v, 0, 0, 0, end) else fling.fling(from, 0, v, 0, 0, end, 0, 0)
        part.postInvalidateOnAnimation()
    }

    private fun select(t: Touch) {
        handler.removeCallbacksAndMessages(t)
        t.item?.let(glow::release)
        // The list was filled anew: what lies there now.
        val chosen = (if (t.list == list) t.item else at(t.finger.startX, t.finger.startY)) ?: return
        give(t)
        onSelect(chosen)
    }

    /** Another finger landed, here or on a key: a tap that has not ended counts now. */
    fun finish() {
        val now = Pen.now()
        for (t in touches.values.toList()) {
            if (t.item == null || !Tap.counts(t.along, t.across, now - t.finger.startTime)) continue
            touches.remove(t.finger.id)
            if (dragging == t.finger.id) dragging = null
            select(t)
        }
    }

    /** The fingers did something else. */
    fun drop() {
        for (t in touches.values) {
            handler.removeCallbacksAndMessages(t)
            t.item?.let(glow::release)
        }
        touches.clear()
        dragging = null
    }

    fun computeScroll() {
        if (!fling.computeScrollOffset()) return
        offset = ((if (vertical) fling.currY else fling.currX) / density).coerceIn(0f, most)
        onScrolled()
        part.postInvalidateOnAnimation()
    }
}
