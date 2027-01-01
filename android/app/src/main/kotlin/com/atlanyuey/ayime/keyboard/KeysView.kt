package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.graphics.Canvas
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import com.atlanyuey.ayime.predict.Flick
import com.atlanyuey.ayime.predict.KeyTargets
import com.atlanyuey.ayime.predict.Tap
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * The keys, and what fingers on them mean.
 *
 * A key counts when the finger leaves it, and at once when the next finger lands (two thumbs). The
 * finger may slide to a neighbour (a real slide: a fingertip that rolls stays on its key); likely letters
 * have larger areas ([KeyTargets]); delete repeats while it is held, with a tick for every character. A
 * swipe up or down types the small character of a key; on delete, up clears everything before the
 * caret and down brings it back. Dragging the space bar moves the caret. Keys with choices show them in a
 * bubble when held, the language key as soon as the finger moves up.
 */
class KeysView(context: Context, style: Style, private val overlay: Overlay) : Part(context, style) {
    var onAction: (KeyAction) -> Unit = {}

    /** Every press and every repeat: click and tick. */
    var onKeyDown: (KeyModel) -> Unit = {}

    /** A finger lands on a key. */
    var onPress: (KeyModel) -> Unit = {}

    /** … and before that: what other fingers rest on counts now. */
    var onTouch: () -> Unit = {}
    var onCaretMode: (Boolean) -> Unit = {}
    var onCaret: (Int) -> Unit = {}
    var onCaretVertical: (Int) -> Unit = {}

    /** Another thing in the bubble. */
    var onChoice: () -> Unit = {}
    var onShiftChordEnd: () -> Unit = {}
    var onListSelect: (Int) -> Unit = {}
    var onGlobeHeld: () -> Unit = {}

    /** How unlikely each letter is now (-ln p); null: every key counts the same. */
    var letterCosts: () -> DoubleArray? = { null }
    var balloons = true

    var layout: Layout = Layouts.make(LayoutContext())
        private set
    private var frames: List<RectF> = emptyList()
    private val glow = Glow<Int>(this, 0.12)
    private val list = Scroller(this, vertical = true).apply {
        item = { _, y -> (y / listRow).toInt().takeIf { it in listItems.indices } }
        onSelect = { onListSelect(it) }
        onTouch = { commitWaiting() }
    }
    private val listFrame = RectF()
    private var listItems: List<String> = emptyList()
    private val listRow: Float get() = max(34f, listFrame.height() / 4)

    private enum class DeleteSwipe { NONE, UP, DOWN }

    private class Tracked(
        val finger: Finger, var index: Int,
        /** Landed right after another key. */
        val typing: Boolean,
    ) {
        /** Moved up or down far enough for the small character; … down. */
        var alternate = false
        var isDown = false

        /** The bubble with the choices is open; … and the finger has moved since. */
        var choosing = false
        var aimed = false
        var caret = false
        var caretMoved = false
        var lastX = finger.x
        var lastY = finger.y
        var fired = false
        var swipe = DeleteSwipe.NONE
        var chord = false
        var off = false
    }

    private val tracked = LinkedHashMap<Int, Tracked>()
    private var lastLanding = -1.0
    private var generation = 0

    private val handler = Handler(Looper.getMainLooper())
    private var repeat: Runnable? = null
    private var hold: Runnable? = null
    private var choiceHold: Runnable? = null

    // ---- what it shows

    fun update(new: Layout) {
        if (new == layout) return
        val same = new.sameShape(layout)
        layout = new
        if (!same) {
            cancelAll()
            generation++
            glow.clear()
            place()
        }
        invalidate()
    }

    fun setList(items: List<String>) {
        if (items == listItems) return
        listItems = items
        list.changed()
        measureList()
        invalidate()
    }

    override fun styled() = place()
    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) = place()

    private fun place() {
        val gx = style.keyGap
        val gy = if (layout.isPad) min(style.padRowGap, style.rowGap) else style.rowGap
        val x0 = style.sideInset - gx / 2
        val y0 = style.topInset - gy / 2
        val unit = (w - 2 * style.sideInset + gx) / layout.columns
        val row = (h - style.topInset - style.bottomInset + gy) / layout.rows
        fun frame(x: Float, y: Float, width: Float, height: Float) = RectF(
            x0 + x * unit + gx / 2, y0 + y * row + gy / 2, x0 + (x + width) * unit - gx / 2, y0 + (y + height) * row - gy / 2,
        )
        frames = layout.keys.map { frame(it.x, it.y, it.width, it.height) }
        if (layout.isPad) listFrame.set(frame(0f, 0f, Layouts.PAD_SIDE, 3f)) else listFrame.setEmpty()
        measureList()
    }

    private fun measureList() {
        list.frame.set(listFrame)
        list.length = listItems.size * listRow
    }

    // ---- which key

    private fun model(i: Int): KeyModel = layout.keys[i].model

    /** The nearest key, unless the place is far from all of them. */
    private fun nearest(x: Float, y: Float): Int? {
        if (layout.isPad && listFrame.contains(x, y)) return null
        var best: Int? = null
        var distance = 44f * 44f
        frames.forEachIndexed { i, f ->
            val dx = max(max(f.left - x, x - f.right), 0f)
            val dy = max(max(f.top - y, y - f.bottom), 0f)
            val d = dx * dx + dy * dy
            if (d < distance) {
                distance = d
                best = i
            }
        }
        return best
    }

    private fun letter(m: KeyModel): Int? =
        (m.action as? KeyAction.Character)?.text?.singleOrNull()?.takeIf { m.role == KeyModel.Role.CHARACTER && it in 'a'..'z' }?.let { it - 'a' }

    /** The key meant by a finger that lands here: the nearest one, or between two letters the one that fits
     *  the text better. Takes nothing from the other keys. */
    private fun landing(x: Float, y: Float): Int? {
        val near = nearest(x, y) ?: return null
        if (letter(model(near)) == null) return near
        val costs = letterCosts() ?: return near
        val indices = ArrayList<Int>()
        val keys = ArrayList<KeyTargets.Key>()
        for (i in frames.indices) {
            val f = frames[i]
            keys += KeyTargets.Key(letter(model(i)) ?: continue, f.left.toDouble(), f.top.toDouble(), f.width().toDouble(), f.height().toDouble())
            indices += i
        }
        return KeyTargets.key(x.toDouble(), y.toDouble(), keys, costs)?.let { indices[it] } ?: near
    }

    private fun canSlide(m: KeyModel) = m.role == KeyModel.Role.CHARACTER || m.role == KeyModel.Role.NINE

    /** The key a finger has slid to, once it has clearly left the one where it landed. */
    private fun slide(t: Tracked): Int? {
        val from = model(t.index)
        if (!canSlide(from)) return null
        val f = frames[t.index]
        val dx = abs(t.finger.dx)
        val dy = abs(t.finger.dy)
        if (!(dx > f.width() * 0.6f || (from.alternate == null && dy > f.height() * 0.6f))) return null
        if (from.alternate != null && dx < dy) return null
        return nearest(t.finger.x, t.finger.y)?.takeIf { it != t.index && canSlide(model(it)) }
    }

    /** The finger left a key that is a button (return, 123, 中英): letting go there does nothing. */
    private fun isOff(t: Tracked): Boolean {
        val m = model(t.index)
        if (canSlide(m) || m.role == KeyModel.Role.SPACE || m.repeats || m.action == KeyAction.Shift) return false
        val f = frames[t.index]
        return t.finger.x < f.left - 24 || t.finger.x > f.right + 24 || t.finger.y < f.top - 24 || t.finger.y > f.bottom + 24
    }

    private fun isFlick(t: Tracked) =
        Flick.counts(t.finger.dx.toDouble(), t.finger.dy.toDouble(), frames[t.index].height().toDouble(), t.typing, t.alternate)

    private fun alternate(m: KeyModel, down: Boolean) = if (down) m.alternateDown ?: m.alternate else m.alternate

    // ---- fingers

    /** Another finger landed, on a key or on a candidate: what the earlier ones pressed counts now. */
    fun commitWaiting() {
        val mine = generation
        for ((id, t) in tracked.entries.filter { !it.value.fired }.map { it.key to it.value }) {
            if (generation != mine || t.index !in frames.indices) break
            val m = model(t.index)
            if (m.repeats || m.action == KeyAction.Shift || t.caret) continue
            tracked.remove(id)
            stopChoiceHold()
            stopHold()
            release(t.index, linger = false)
            fire(t)
            if (t.choosing) overlay.hideChoices()
        }
    }

    /** What another finger still rests on in the list comes first. */
    fun finishTap() = list.finish()

    /** A key was pressed a moment ago. */
    val isTyping: Boolean get() = Pen.now() - lastLanding < 0.5

    override fun down(f: Finger) {
        if (layout.isPad && listFrame.contains(f.x, f.y)) return list.down(f)
        if (nearest(f.x, f.y) == null) return
        onTouch()
        list.finish()
        commitWaiting()
        // Counting the earlier keys may have changed the layout.
        val i = landing(f.x, f.y) ?: return
        val m = model(i)
        val t = Tracked(f, i, typing = f.time - lastLanding < Flick.TYPING_INTERVAL)
        lastLanding = f.time
        tracked[f.id] = t
        press(i)
        onPress(m)
        onKeyDown(m)
        when {
            m.action == KeyAction.Shift -> {
                t.fired = true
                onAction(KeyAction.Shift)
            }
            m.repeats -> {
                t.fired = true
                startRepeat(m)
                onAction(m.action)
            }
            m.action == KeyAction.Space -> startHold(t) {
                if (!t.caret) {
                    t.caret = true
                    onCaretMode(true)
                }
            }
            m.action == KeyAction.NextKeyboard -> startHold(t) {
                t.fired = true
                onGlobeHeld()
            }
            m.choices.isNotEmpty() -> startChoiceHold(t, if (m.alternate == null) 300 else 400)
        }
    }

    override fun move(f: Finger) {
        val t = tracked[f.id] ?: return list.move(f)
        if (t.index !in frames.indices) return
        val m = model(t.index)
        when {
            m.action == KeyAction.Backspace -> {
                val swipe = if (f.dy < -26) DeleteSwipe.UP else if (f.dy > 26) DeleteSwipe.DOWN else DeleteSwipe.NONE
                if (swipe == t.swipe) return
                t.swipe = swipe
                if (swipe == DeleteSwipe.NONE) return overlay.hideBalloon()
                stopRepeat()
                onKeyDown(m)
                showBalloon(if (swipe == DeleteSwipe.UP) "清空" else "恢复", t.index)
            }
            m.action == KeyAction.Space -> dragCaret(t)
            t.choosing -> aim(t)
            m.choices.isNotEmpty() && m.alternate == null -> {   // the language key
                if (-f.dy > 9 && -f.dy > abs(f.dx) * 0.6f) {
                    openChoices(t)
                    aim(t)
                } else {
                    light(t, isOff(t))
                }
            }
            m.alternate != null -> {
                if (isFlick(t)) {
                    val down = f.dy > 0
                    if (!t.alternate || t.isDown != down) {
                        t.alternate = true
                        t.isDown = down
                        stopChoiceHold()
                        alternate(m, down)?.let { showBalloon(it, t.index) }
                    }
                } else if (t.alternate) {
                    t.alternate = false
                    if (balloons && m.callout) showBalloon(m.title, t.index) else overlay.hideBalloon()
                } else {
                    slide(t)?.let { slideTo(t, it) }
                }
            }
            m.repeats || t.fired -> {}
            else -> slide(t)?.let { slideTo(t, it) } ?: light(t, isOff(t))
        }
    }

    private fun slideTo(t: Tracked, index: Int) {
        stopChoiceHold()
        release(t.index, linger = false)
        t.index = index
        t.finger.startX = t.finger.x
        t.finger.startY = t.finger.y
        t.alternate = false
        press(index)
    }

    private fun light(t: Tracked, off: Boolean) {
        if (off == t.off) return
        t.off = off
        if (off) glow.release(t.index) else glow.press(t.index)
    }

    private fun dragCaret(t: Tracked) {
        val f = t.finger
        if (!t.caret) {
            if (!Tap.dragsCaret(f.moved, f.seconds)) return
            stopHold()
            t.caret = true
            t.lastX = f.x
            t.lastY = f.y
            onCaretMode(true)
        }
        val x = ((f.x - t.lastX) / CARET_X).toInt()
        if (x != 0) {
            t.caretMoved = true
            t.lastX += x * CARET_X
            onCaret(x)
        }
        val y = ((f.y - t.lastY) / CARET_Y).toInt()
        if (y != 0) {
            t.caretMoved = true
            t.lastY += y * CARET_Y
            onCaretVertical(y)
        }
    }

    override fun up(f: Finger) {
        val t = tracked.remove(f.id) ?: return list.up(f)
        if (t.index !in frames.indices) return
        val m = model(t.index)
        // A quick flick can end between two reports of its place.
        if (t.choosing) {
            aim(t)
        } else if (m.choices.isNotEmpty() && m.alternate == null && -f.dy > 24 && -f.dy > abs(f.dx)) {
            openChoices(t)
            aim(t)
        } else if (m.alternate != null) {
            t.alternate = isFlick(t)
            t.isDown = f.dy > 0
        }
        stopChoiceHold()
        stopHold()
        val off = !t.choosing && isOff(t)
        if (m.repeats) stopRepeat()
        if (t.caret) {
            onCaretMode(false)
            if (Tap.isSlowSpace(t.caretMoved, f.seconds)) t.caret = false
        }
        if (m.action == KeyAction.Shift && t.chord) onShiftChordEnd()
        when (t.swipe) {
            DeleteSwipe.UP -> onAction(KeyAction.ClearAll)
            DeleteSwipe.DOWN -> onAction(KeyAction.Restore)
            DeleteSwipe.NONE -> {}
        }
        release(t.index, linger = m.callout && !t.caret && !t.choosing && t.swipe == DeleteSwipe.NONE)
        if (!t.fired && !t.caret && !off) fire(t)
        if (t.choosing) overlay.hideChoices()
    }

    /** The other fingers stay, and a letter that was only tapped is typed. */
    override fun cancel(f: Finger) {
        val t = tracked.remove(f.id) ?: return list.cancel(f)
        if (t.index !in frames.indices) return
        val m = model(t.index)
        if (m.repeats) stopRepeat()
        stopHold()
        stopChoiceHold()
        if (t.choosing) overlay.hideChoices()
        if (t.caret) onCaretMode(false)
        if (m.action == KeyAction.Shift && t.chord) onShiftChordEnd()
        release(t.index, linger = false)
        // Keys that only write; none that sends a message or leaves the keyboard.
        val writes = m.action is KeyAction.Character || m.action is KeyAction.Digit || m.action == KeyAction.Separator || m.action == KeyAction.Space
        if (writes && !t.fired && !t.caret && !t.alternate && !t.choosing && Tap.survivesCancel(f.moved, f.seconds)) fire(t)
    }

    private fun fire(t: Tracked) {
        if (t.index !in frames.indices) return
        val m = model(t.index)
        if (m.action is KeyAction.Character) {
            for (other in tracked.values) if (other.index in frames.indices && model(other.index).action == KeyAction.Shift) other.chord = true
        }
        when {
            t.choosing -> {
                val choice = overlay.chosen?.let(m.choices::getOrNull)
                if (choice != null) onAction(choice.action) else if (!t.aimed && t.finger.seconds < 0.6) onAction(m.action)   // a slow tap
            }
            t.alternate -> alternate(m, t.isDown)?.let { onAction(KeyAction.Character(it)) }
            else -> onAction(m.action)
        }
    }

    fun cancelAll() {
        stopRepeat()
        stopHold()
        stopChoiceHold()
        overlay.hideChoices()
        overlay.hideBalloon()
        val caret = tracked.values.any { it.caret }
        for (t in tracked.values) glow.release(t.index)
        tracked.clear()
        list.drop()
        if (caret) onCaretMode(false)
    }

    // ---- what the finger sees

    private fun press(i: Int) {
        val m = model(i)
        if (balloons && m.callout) showBalloon(m.title, i) else overlay.hideBalloon()
        glow.press(i)
    }

    private fun release(i: Int, linger: Boolean) {
        glow.release(i)
        if (overlay.owner == i) overlay.hideBalloon(if (linger) 45 else 0)
    }

    private fun showBalloon(text: String, i: Int) = overlay.showBalloon(text, frames[i], top, i)

    private fun openChoices(t: Tracked) {
        stopChoiceHold()
        t.choosing = true
        overlay.hideBalloon()
        overlay.showChoices(model(t.index).choices, frames[t.index], top)
        onChoice()
    }

    /** The finger chooses by its column, wherever it is above the lower edge of the key; below, nothing. */
    private fun aim(t: Tracked) {
        val f = t.finger
        if (!t.aimed) {
            if (f.moved <= 9) return
            t.aimed = true
        }
        val choice = if (f.y > frames[t.index].bottom + 6) null else overlay.choiceAt(f.x)
        if (choice == overlay.chosen) return
        overlay.chosen = choice
        if (choice != null) onChoice()
    }

    // ---- time

    private fun after(ms: Long, body: () -> Unit) = Runnable(body).also { handler.postDelayed(it, ms) }

    private fun startHold(t: Tracked, body: () -> Unit) {
        stopHold()
        hold = after(if (model(t.index).action == KeyAction.Space) 350 else 400) { if (tracked[t.finger.id] === t) body() }
    }

    private fun stopHold() {
        hold?.let(handler::removeCallbacks)
        hold = null
    }

    private fun startChoiceHold(t: Tracked, ms: Long) {
        stopChoiceHold()
        choiceHold = after(ms) {
            if (tracked[t.finger.id] !== t || t.choosing || t.alternate || t.fired || t.index !in frames.indices) return@after
            val m = model(t.index)
            if (m.choices.isEmpty()) return@after
            openChoices(t)
            // Held on a letter: its accent. On the language key nothing is chosen until the finger moves.
            if (m.alternate != null) overlay.chosen = 0
        }
    }

    private fun stopChoiceHold() {
        choiceHold?.let(handler::removeCallbacks)
        choiceHold = null
    }

    private fun startRepeat(m: KeyModel) {
        stopRepeat()
        repeat = object : Runnable {
            override fun run() {
                handler.postDelayed(this, 85)
                onKeyDown(m)
                onAction(m.action)
            }
        }.also { handler.postDelayed(it, 450) }
    }

    private fun stopRepeat() {
        repeat?.let(handler::removeCallbacks)
        repeat = null
    }

    override fun onDetachedFromWindow() {
        cancelAll()
        super.onDetachedFromWindow()
    }

    // ---- drawing

    override fun computeScroll() = list.computeScroll()

    override fun paint(c: Canvas) {
        for (i in frames.indices) paintKey(c, model(i), frames[i], glow.of(i), overlay.owner == i)
        if (layout.isPad) paintList(c)
    }

    private fun paintKey(c: Canvas, m: KeyModel, f: RectF, pressed: Float, covered: Boolean) {
        val accent = m.accented && (m.role == KeyModel.Role.RETURN || m.role == KeyModel.Role.FUNCTION)
        // While a balloon covers the key, the key itself stays as it is.
        val p = if (covered) 0f else pressed
        val base = if (accent) style.accent else style.key
        pen.box(c, if (p <= 0) base else mix(base, if (accent) style.accentPressed else style.pressedKey, p), f, style.keyRadius)
        val color = if (accent) style.onAccent else style.keyText
        val x = f.centerX()
        val y = f.centerY()
        val compact = f.height() < 42
        m.icon?.let { return pen.icon(c, it, x, y, 22f, color) }
        when (m.role) {
            KeyModel.Role.CHARACTER -> {
                val hinted = m.alternate != null && m.subtitle.isNotEmpty()
                val size = if (m.title.length > 1) 18f else if (hinted) 21f else 23f
                if (hinted && m.title.length == 1) {
                    Pen.center(c, m.subtitle, x, f.top + if (compact) 6.5f else 9f, pen.font(if (compact) 9.5f else 10.5f), style.secondaryText)
                    val top = f.top + max((if (compact) 1.5f else 3f) + (if (compact) 9f else 11f), f.height() * if (compact) 0.27f else 0.25f)
                    Pen.center(c, m.title, x, (top + f.bottom - 1) / 2, pen.font(size), color, f.width() - 4)
                } else {
                    Pen.center(c, m.title, x, y - 1, pen.font(size), color, f.width() - 4)
                }
            }
            KeyModel.Role.NINE -> if (m.subtitle.isEmpty()) {
                // One large digit or sign; words as on the other keys.
                Pen.center(c, m.title, x, y - 1, pen.font(if (m.title.length > 1) 16f else 24f), color, f.width() - 8)
            } else {
                val top = f.top + max(2f, f.height() * if (compact) 0.08f else 0.14f)
                val line = if (compact) 10f else 12f
                Pen.center(c, m.subtitle, x, top + line / 2, pen.font(if (compact) 9f else 10f), style.secondaryText)
                val from = top + line - if (compact) 1 else 0
                Pen.center(c, m.title, x, (from + f.bottom - 2) / 2, pen.font(if (m.title.length > 2) 16.5f else 18f), color, f.width() - 8)
            }
            KeyModel.Role.LANGUAGE -> {   // 中 up at the left, 英 down at the right: the language in use is the big one
                val spread = if (compact) 13 else 16
                Pen.center(c, m.title, x - spread + 10, y - spread + 10, pen.font(17f, 500), color)
                Pen.center(c, m.subtitle, x + 8, y + if (compact) 7.5f else 8.5f, pen.font(12f), style.secondaryText)
            }
            KeyModel.Role.SPACE -> Pen.center(c, m.title, x, y, pen.font(15f), style.spaceText, f.width() - 8)
            KeyModel.Role.FUNCTION, KeyModel.Role.RETURN ->
                Pen.center(c, m.title, x, y, pen.font(if (m.title.length == 1) 19f else 16f), color, f.width() - 8)
        }
    }

    private fun paintList(c: Canvas) {
        pen.box(c, style.key, listFrame, style.keyRadius)
        c.save()
        c.clipRect(listFrame)
        val first = max(0, floor(list.offset / listRow).toInt())
        for (i in first until listItems.size) {
            val top = listFrame.top + i * listRow - list.offset
            if (top > listFrame.bottom) break
            val lit = list.glow.of(i)
            if (lit > 0) {
                pen.box(c, Style.alpha(style.pressedKey, lit * (style.pressedKey ushr 24) / 255), listFrame.left + 3, top + 3, listFrame.width() - 6, listRow - 6, style.keyRadius - 2)
            }
            val s = listItems[i]
            Pen.center(c, s, listFrame.centerX(), top + listRow / 2, pen.font(if (s.length == 1) 19f else 16f), style.keyText, listFrame.width() - 8)
            if (i < listItems.size - 1) pen.box(c, style.separator, listFrame.left + 8, top + listRow - hair / 2, listFrame.width() - 16, hair, 0f)
        }
        c.restore()
    }

    private fun mix(a: Int, b: Int, part: Float): Int {
        fun m(shift: Int): Int {
            val x = a ushr shift and 0xff
            val y = b ushr shift and 0xff
            return (x + (y - x) * part + 0.5f).toInt() shl shift
        }
        return m(24) or m(16) or m(8) or m(0)
    }

    override fun spots(): List<Spot> = layout.keys.indices.map { i ->
        Spot(frames[i], model(i).name) { onKeyDown(model(i)); onAction(model(i).action) }
    } + if (!layout.isPad) emptyList() else listItems.mapIndexedNotNull { i, s ->
        val top = listFrame.top + i * listRow - list.offset
        if (top < listFrame.top - listRow / 2 || top > listFrame.bottom - listRow / 2) null
        else Spot(RectF(listFrame.left, top, listFrame.right, top + listRow), s) { onListSelect(i) }
    }

    private companion object {
        /** How far the finger goes for one character, and for one line. */
        const val CARET_X = 9f
        const val CARET_Y = 22f
    }
}
