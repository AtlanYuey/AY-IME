package com.atlanyuey.ayime.keyboard

import android.graphics.RectF
import android.os.Handler
import android.os.Looper

/** The buttons on a part that is no keyboard: every finger that lands counts, also a second one. */
class Buttons(private val part: Part) {
    enum class Kind {
        /** When the finger leaves it. */
        UP,

        /** As soon as it is touched. */
        DOWN,

        /** The same, and again while it is held. */
        REPEATING,
    }

    class Button(var name: String, var icon: Icon? = null, var text: String = "", val kind: Kind = Kind.UP, val reach: Float = 6f, val action: () -> Unit) {
        val frame = RectF()
        var visible = true
        var on = false
    }

    private val all = ArrayList<Button>()
    private val touches = HashMap<Int, Button>()
    val glow = Glow<Button>(part, 0.15)
    private val handler = Handler(Looper.getMainLooper())
    private var repeat: Runnable? = null

    fun add(button: Button): Button = button.also(all::add)

    fun at(x: Float, y: Float): Button? = all.firstOrNull { it.visible && near(it, x, y, it.reach) }

    private fun near(b: Button, x: Float, y: Float, reach: Float) =
        x >= b.frame.left - reach && x < b.frame.right + reach && y >= b.frame.top - reach && y < b.frame.bottom + reach

    /** Whether the finger is on a button. */
    fun down(f: Finger): Boolean {
        val b = at(f.x, f.y) ?: return false
        touches[f.id] = b
        glow.press(b)
        if (b.kind != Kind.UP) b.action()
        if (b.kind == Kind.REPEATING) start(f.id, b)
        return true
    }

    fun has(f: Finger): Boolean = f.id in touches

    fun move(f: Finger) {
        val b = touches[f.id] ?: return
        if (b.kind == Kind.UP) if (near(b, f.x, f.y, 16f)) glow.press(b) else glow.release(b)
    }

    fun up(f: Finger) {
        val b = touches.remove(f.id) ?: return
        ended(b)
        if (b.kind == Kind.UP && b.visible && near(b, f.x, f.y, 16f)) b.action()
    }

    fun cancel(f: Finger) {
        ended(touches.remove(f.id) ?: return)
    }

    private fun ended(b: Button) {
        glow.release(b)
        if (b.kind == Kind.REPEATING) stop()
    }

    private fun start(id: Int, b: Button) {
        stop()
        var times = 0
        repeat = object : Runnable {
            override fun run() {
                if (touches[id] !== b) return
                times++
                b.action()
                handler.postDelayed(this, if (times < 12) 65 else 35)
            }
        }.also { handler.postDelayed(it, 300) }
    }

    private fun stop() {
        repeat?.let(handler::removeCallbacks)
        repeat = null
    }

    fun clear() {
        stop()
        touches.clear()
        glow.clear()
    }

    fun spots(): List<Spot> = all.filter { it.visible && !it.frame.isEmpty }.map { Spot(it.frame, it.name, it.on, it.action) }

    companion object {
        /** The size of a round button. */
        const val ROUND = 32f
    }
}
