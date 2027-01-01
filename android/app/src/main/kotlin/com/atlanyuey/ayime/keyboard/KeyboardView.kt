package com.atlanyuey.ayime.keyboard

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import com.atlanyuey.ayime.engine.Snapshot
import com.atlanyuey.ayime.predict.Tap
import kotlin.math.ceil

/**
 * The whole keyboard, also as a picture in the app: strip, bar, keys, and what may lie over them. It alone sees
 * the fingers and gives each to the part where it landed.
 */
@SuppressLint("ViewConstructor")
class KeyboardView(context: Context, style: Style) : ViewGroup(context) {
    /** What is shown in the place of the keys, or over keys and bar. */
    enum class Panel { NONE, CANDIDATES, CLIPBOARD, EDIT, CHOICES }

    private val overlay = Overlay(context, style)
    val bar = CandidateBar(context, style)
    val keys = KeysView(context, style, overlay)
    val candidates = CandidatePanel(context, style)
    val clipboard = ClipboardPanel(context, style)
    val edit = EditPanel(context, style)
    val strip = TranslateStrip(context, style)
    val choices = TranslateChoices(context, style)
    private val parts = listOf<Part>(strip, bar, keys, edit, choices, candidates, clipboard, overlay)
    private val density = resources.displayMetrics.density

    var style = style
        private set
    private var showPinyin = true
    private var snapshot = Snapshot()
    var panel = Panel.NONE
        private set
    var translating = false
        private set

    /** Room under the keys: the navigation bar. */
    var bottomSpace = 0
        set(value) {
            if (field == value) return
            field = value
            requestLayout()
        }

    private val landscape get() = resources.configuration.run { screenWidthDp > screenHeightDp }
    private val tablet get() = resources.configuration.smallestScreenWidthDp >= 600
    private val barHeight get() = CandidateBar.height(style, showPinyin)
    private val stripHeight get() = if (translating) TranslateStrip.height(landscape && !tablet) else 0f

    init {
        setBackgroundColor(style.ground)
        isMotionEventSplittingEnabled = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        for (p in parts) addView(p)
        for (p in listOf(strip, edit, choices, candidates, clipboard)) p.visibility = GONE
        overlay.onHidden = keys::invalidate
        bar.onExpand = { show(Panel.CANDIDATES) }
        candidates.onCollapse = { show(Panel.NONE) }
        clipboard.onClose = { show(Panel.NONE) }
        // Two fingers at once: the one that landed first counts first.
        bar.onTouch = keys::commitWaiting
        keys.onTouch = bar::finishTap
    }

    // ---- what it shows

    fun update(style: Style, layout: Layout, showPinyin: Boolean) {
        val higher = style.fontSize != this.style.fontSize || style.heightScale != this.style.heightScale || showPinyin != this.showPinyin
        this.style = style
        this.showPinyin = showPinyin
        setBackgroundColor(style.ground)
        for (p in parts) p.style = style
        bar.showPinyin = showPinyin
        candidates.showPinyin = showPinyin
        candidates.header = barHeight
        clipboard.header = barHeight
        keys.update(layout)
        if (higher) requestLayout()
        changed()
    }

    /** [nextWords]: what may follow the word just typed, [symbols]: punctuation instead of it; shown while
     *  nothing is being typed. */
    fun update(snapshot: Snapshot, nextWords: List<String> = emptyList(), symbols: List<String> = emptyList(), highlight: Int = -1) {
        this.snapshot = snapshot
        bar.update(snapshot, nextWords, symbols, highlight)
        if (panel == Panel.CANDIDATES) if (snapshot.isComposing) candidates.update(snapshot) else show(Panel.NONE)
        changed()
    }

    private fun part(p: Panel): Part? = when (p) {
        Panel.NONE -> null
        Panel.CANDIDATES -> candidates
        Panel.CLIPBOARD -> clipboard
        Panel.EDIT -> edit
        Panel.CHOICES -> choices
    }

    private fun covers(p: Panel) = p == Panel.CANDIDATES || p == Panel.CLIPBOARD

    fun show(new: Panel) {
        if (new == panel) return
        val old = part(panel)
        panel = new
        if (new == Panel.CANDIDATES) candidates.update(snapshot)
        if (new == Panel.CHOICES) choices.scrollToTop()
        if (old === edit) edit.reset()
        if (new != Panel.NONE) keys.cancelAll()
        old?.let { v -> v.animate().cancel(); v.visibility = GONE }
        part(new)?.let { v ->
            v.visibility = VISIBLE
            v.alpha = 0f
            v.translationY = (if (new == Panel.CANDIDATES) -10 else 10) * density
            v.animate().alpha(1f).translationY(0f).setDuration(180).start()
        }
        keys.visibility = if (new == Panel.NONE) VISIBLE else INVISIBLE
        bar.visibility = if (covers(new)) INVISIBLE else VISIBLE
        strip.visibility = if (!translating) GONE else if (covers(new)) INVISIBLE else VISIBLE
        if (new == Panel.NONE) {
            keys.alpha = 0.4f
            keys.animate().alpha(1f).setDuration(140).start()
        }
        onPanel(new)
        changed()
    }

    var onPanel: (Panel) -> Unit = {}

    fun translate(on: Boolean) {
        if (on == translating) return
        translating = on
        if (!on && panel == Panel.CHOICES) show(Panel.NONE)
        strip.visibility = if (!on) GONE else if (covers(panel)) INVISIBLE else VISIBLE
        requestLayout()
        changed()
    }

    fun toast(text: String) = overlay.toast(text, stripHeight + barHeight + 10)

    // ---- places

    override fun onMeasure(widthSpec: Int, heightSpec: Int) {
        val height = stripHeight + barHeight + style.keysHeight(landscape, tablet)
        setMeasuredDimension(MeasureSpec.getSize(widthSpec), ceil(height * density).toInt() + bottomSpace)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val w = r - l
        val h = b - t - bottomSpace
        val top = (stripHeight * density).toInt()
        val keysTop = ((stripHeight + barHeight) * density).toInt()
        fun put(v: View, from: Int, to: Int) {
            v.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(to - from, MeasureSpec.EXACTLY))
            v.layout(0, from, w, to)
        }
        put(strip, 0, top)
        put(bar, top, keysTop)
        for (v in listOf(keys, edit, choices)) put(v, keysTop, h)
        for (v in listOf(candidates, clipboard, overlay)) put(v, 0, h)
    }

    // ---- fingers

    private class Held(val finger: Finger, val part: Part)

    private val held = HashMap<Int, Held>()

    private fun hit(x: Float, y: Float): Part? {
        fun Part.holds() = visibility == VISIBLE && y >= top && y < bottom
        part(panel)?.let { if (it.holds()) return it }
        if (strip.holds()) return strip
        if (!bar.holds()) return keys.takeIf { it.visibility == VISIBLE && y >= it.top }   // also below the last row
        // Fingers that mean the first row of keys often land a little above it, in the bar.
        val above = (keys.top - y) / density
        if (keys.visibility == VISIBLE && above < 20 &&
            Tap.reachesKeys(above.toDouble(), bar.isFree(x / density, (y - bar.top) / density), keys.isTyping, bar.showsCandidates)
        ) return keys
        return bar
    }

    override fun onInterceptTouchEvent(e: MotionEvent): Boolean = true

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (!isEnabled) return false   // only a picture: the page scrolls
        val time = e.eventTime / 1000.0
        fun place(h: Held, i: Int) {
            h.finger.x = e.getX(i) / density
            h.finger.y = (e.getY(i) - h.part.top) / density
            h.finger.time = time
        }
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                val i = e.actionIndex
                if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                    for (h in held.values.toList()) h.part.cancel(h.finger)
                    held.clear()
                    requestUnbufferedDispatch(e)   // every millisecond counts
                }
                val part = hit(e.getX(i), e.getY(i)) ?: return true
                val h = Held(Finger(e.getPointerId(i), e.getX(i) / density, (e.getY(i) - part.top) / density, time), part)
                held[h.finger.id] = h
                part.down(h.finger)
            }
            MotionEvent.ACTION_MOVE -> for (i in 0 until e.pointerCount) {
                val h = held[e.getPointerId(i)] ?: continue
                val x = e.getX(i) / density
                val y = (e.getY(i) - h.part.top) / density
                if (x == h.finger.x && y == h.finger.y) continue
                place(h, i)
                h.part.move(h.finger)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                val i = e.actionIndex
                val h = held.remove(e.getPointerId(i)) ?: return true
                place(h, i)
                if (Build.VERSION.SDK_INT >= 33 && e.flags and MotionEvent.FLAG_CANCELED != 0) h.part.cancel(h.finger) else h.part.up(h.finger)
            }
            MotionEvent.ACTION_CANCEL -> {
                val all = held.values.toList()
                held.clear()
                for (h in all) {
                    h.finger.time = time
                    h.part.cancel(h.finger)
                }
            }
        }
        return true
    }

    // ---- TalkBack, and the tests: the keys are drawn, not views

    private val accessibility = context.getSystemService(AccessibilityManager::class.java)
    private var tell = false
    private var hovered = -1
    private var focused = -1

    private fun changed() {
        if (tell || !accessibility.isEnabled) return
        tell = true
        postDelayed({
            tell = false
            val event = event(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
            event.contentChangeTypes = AccessibilityEvent.CONTENT_CHANGE_TYPE_SUBTREE
            event.setSource(this)
            parent?.requestSendAccessibilityEvent(this, event)
        }, 50)
    }

    private fun event(type: Int): AccessibilityEvent =
        (if (Build.VERSION.SDK_INT >= 30) AccessibilityEvent(type) else @Suppress("DEPRECATION") AccessibilityEvent.obtain(type)).apply {
            packageName = context.packageName
            className = KeyboardView::class.java.name
        }

    private fun spot(id: Int): Pair<Part, Spot>? = parts.getOrNull(id / PART)?.takeIf { it.visibility == VISIBLE }?.let { p ->
        p.spots().getOrNull(id % PART)?.let { p to it }
    }

    private fun frame(part: Part, s: RectF) = Rect(
        (s.left * density).toInt(), part.top + (s.top * density).toInt(), (s.right * density).toInt(), part.top + (s.bottom * density).toInt(),
    )

    /** What can be touched now, in pixels of the screen; for the tests. */
    internal fun places(): List<Pair<String, Rect>> {
        val at = IntArray(2)
        getLocationOnScreen(at)
        return parts.filter { it.visibility == VISIBLE }.flatMap { part -> part.spots().map { it.name to frame(part, it.frame).apply { offset(at[0], at[1]) } } }
    }

    override fun getAccessibilityNodeProvider(): AccessibilityNodeProvider = nodes

    private val nodes = object : AccessibilityNodeProvider() {
        override fun createAccessibilityNodeInfo(id: Int): AccessibilityNodeInfo? {
            val host = this@KeyboardView
            if (id == HOST_VIEW_ID) {
                val info = if (Build.VERSION.SDK_INT >= 30) AccessibilityNodeInfo(host) else @Suppress("DEPRECATION") AccessibilityNodeInfo.obtain(host)
                host.onInitializeAccessibilityNodeInfo(info)
                parts.forEachIndexed { p, part ->
                    if (part.visibility == VISIBLE) for (i in part.spots().indices) info.addChild(host, p * PART + i)
                }
                return info
            }
            val (part, spot) = spot(id) ?: return null
            val info = if (Build.VERSION.SDK_INT >= 30) AccessibilityNodeInfo(host, id) else @Suppress("DEPRECATION") AccessibilityNodeInfo.obtain(host, id)
            val at = IntArray(2)
            host.getLocationOnScreen(at)
            info.setParent(host)
            info.packageName = context.packageName
            info.className = "android.widget.Button"
            info.contentDescription = spot.name
            info.setBoundsInScreen(frame(part, spot.frame).apply { offset(at[0], at[1]) })
            info.isEnabled = true
            info.isClickable = true
            info.isSelected = spot.selected
            info.isVisibleToUser = host.isShown
            info.isFocusable = true
            info.isAccessibilityFocused = id == focused
            if (Build.VERSION.SDK_INT >= 29) info.isTextEntryKey = part === keys
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
            info.addAction(
                if (id == focused) AccessibilityNodeInfo.AccessibilityAction.ACTION_CLEAR_ACCESSIBILITY_FOCUS
                else AccessibilityNodeInfo.AccessibilityAction.ACTION_ACCESSIBILITY_FOCUS,
            )
            return info
        }

        override fun performAction(id: Int, action: Int, arguments: Bundle?): Boolean {
            if (id == HOST_VIEW_ID) return performAccessibilityAction(action, arguments)
            val (_, spot) = spot(id) ?: return false
            when (action) {
                AccessibilityNodeInfo.ACTION_CLICK -> {
                    spot.press()
                    send(id, AccessibilityEvent.TYPE_VIEW_CLICKED)
                }
                AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS -> {
                    focused = id
                    send(id, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED)
                }
                AccessibilityNodeInfo.ACTION_CLEAR_ACCESSIBILITY_FOCUS -> {
                    focused = -1
                    send(id, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUS_CLEARED)
                }
                else -> return false
            }
            return true
        }
    }

    private fun send(id: Int, type: Int) {
        if (!accessibility.isEnabled) return
        val event = event(type)
        event.setSource(this, id)
        event.contentDescription = spot(id)?.second?.name
        parent?.requestSendAccessibilityEvent(this, event)
    }

    override fun dispatchHoverEvent(e: MotionEvent): Boolean {
        if (!accessibility.isTouchExplorationEnabled) return super.dispatchHoverEvent(e)
        var id = -1
        if (e.actionMasked != MotionEvent.ACTION_HOVER_EXIT) parts.forEachIndexed { p, part ->
            if (part.visibility == VISIBLE) part.spots().forEachIndexed { i, s ->
                if (frame(part, s.frame).contains(e.x.toInt(), e.y.toInt())) id = p * PART + i
            }
        }
        if (id == hovered) return true
        if (id >= 0) send(id, AccessibilityEvent.TYPE_VIEW_HOVER_ENTER)
        if (hovered >= 0) send(hovered, AccessibilityEvent.TYPE_VIEW_HOVER_EXIT)
        hovered = id
        return true
    }

    private companion object {
        /** Nodes of one part. */
        const val PART = 100_000
    }
}
