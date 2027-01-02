package com.atlanyuey.ayime

import android.app.UiAutomation
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.platform.app.InstrumentationRegistry
import com.atlanyuey.ayime.keyboard.Language
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.Engine
import com.atlanyuey.ayime.keyboard.KeyboardService
import com.atlanyuey.ayime.keyboard.KeyboardView
import java.io.File
import java.io.FileInputStream

/** The hand of a test: it finds the keys of the real keyboard and touches them as fingers do. The tests run in
 *  the process of the keyboard. */
object Hand {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val automation = instrumentation.uiAutomation
    val context: Context = instrumentation.targetContext
    private const val IME = "com.atlanyuey.ayime/.keyboard.KeyboardService"
    private val pictures = File(context.getExternalFilesDir(null), "pictures").apply { mkdirs() }

    fun log(text: String) { Log.i("TEST", text) }

    fun shell(command: String): String =
        automation.executeShellCommand(command).use { FileInputStream(it.fileDescriptor).readBytes().decodeToString().trim() }

    fun <T> main(body: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(body) }
        return result!!.getOrThrow()
    }

    fun waitFor(what: String, seconds: Int = 10, body: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + seconds * 1000
        while (!main(body)) {
            if (SystemClock.elapsedRealtime() > end) {
                picture("failed")
                throw AssertionError("$what: did not happen in $seconds s; ${state()}")
            }
            Thread.sleep(40)
        }
    }

    private fun state() = main { "deploy ${Deployer.state.value}, engine ${Engine.status}, view ${view != null}, text '${runCatching { text() }.getOrDefault("-")}'" }

    // ---- start

    private lateinit var activity: TestActivity
    private var field = "text"

    fun start() {
        if (shell("settings get secure default_input_method") != IME) {
            shell("ime enable $IME")
            shell("ime set $IME")
        }
        activity = instrumentation.startActivitySync(
            Intent(context, TestActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        ) as TestActivity
    }

    /** Puts the caret into an empty field and waits for the keyboard. */
    fun open(name: String = "text", with: String = "") {
        field = name
        // From another field: a keyboard keeps the word that is being typed when the same one only starts again.
        main { activity.fields.values.first { it !== activity.fields[name] }.requestFocus() }
        Thread.sleep(120)
        main {
            val f = activity.fields.getValue(name)
            f.setText(with)
            f.requestFocus()
            f.setSelection(f.text.length)
            context.getSystemService(InputMethodManager::class.java).restartInput(f)
        }
        var asked = 0L
        waitFor("the keyboard appears", 40) {
            // Android refuses as long as the window does not have the focus, which takes a while right after the start,
            // and the keyboard of the window before may only be about to go.
            val shown = view?.isShown == true && (view?.height ?: 0) > 0 && isOnScreen()
            if (asked == 0L || (!shown && SystemClock.elapsedRealtime() - asked > 1500)) {
                asked = SystemClock.elapsedRealtime()
                context.getSystemService(InputMethodManager::class.java).showSoftInput(activity.fields.getValue(name), 0)
            }
            shown && SystemClock.elapsedRealtime() - asked > 300
        }
        waitFor("the engine is ready", 300) { Engine.isReady }
        Thread.sleep(350)
        waitFor("every key is above the navigation bar", 2) { view!!.places().maxOf { it.second.bottom } <= free() }
    }

    /** As the app in front sees it. */
    private fun isOnScreen() = Build.VERSION.SDK_INT < 30 || activity.window.decorView.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true

    /** Where the navigation bar begins, or the screen ends. */
    private fun free(): Int {
        val root = view!!.rootView
        val at = IntArray(2).also(root::getLocationOnScreen)
        return at[1] + root.height - ViewCompat.getRootWindowInsets(root)!!.getInsets(WindowInsetsCompat.Type.systemBars()).bottom
    }

    /** The language that was used last stays. */
    fun chinese() {
        if (main { language() } != Language.CHINESE) tap("切换语言，上滑选择", 200)
        waitFor("Chinese", 3) { language() == Language.CHINESE }
    }

    fun text(): String = activity.fields.getValue(field).text.toString()
    fun caret(): Int = activity.fields.getValue(field).selectionStart
    fun moveCaret(to: Int) { main { activity.fields.getValue(field).setSelection(to) }; Thread.sleep(250) }
    val action get() = activity.action

    // ---- the keyboard

    val view: KeyboardView? get() = KeyboardService.current?.view

    fun places(): List<Pair<String, Rect>> = main { view!!.places() }

    fun find(name: String): Rect? = places().firstOrNull { it.first == name }?.second

    /** The key of a letter, which is small in English and Spanish. */
    private fun letter(c: Char): Rect = find(c.uppercase()) ?: find(c.lowercase()) ?: key(c.uppercase())

    fun key(name: String): Rect {
        var found: Rect? = null
        val end = SystemClock.elapsedRealtime() + 3000
        while (found == null && SystemClock.elapsedRealtime() < end) {
            found = find(name)
            if (found == null) Thread.sleep(30)
        }
        return found ?: run {
            picture("missing")
            throw AssertionError("there is no '$name' among ${places().map { it.first }.take(60)}")
        }
    }

    /** Turns the phone on its side and back. */
    fun turn(side: Boolean) {
        automation.setRotation(if (side) UiAutomation.ROTATION_FREEZE_90 else UiAutomation.ROTATION_UNFREEZE)
        Thread.sleep(1500)
    }

    fun has(name: String) = find(name) != null

    /** The candidates in the bar, or what else it offers. */
    fun candidates(): List<String> = main { view!!.bar.spots().map { it.name } }

    /** The same, on the main thread. */
    fun candidatesNow(): List<String> = view!!.bar.spots().map { it.name }

    fun language() = KeyboardService.current?.language

    // ---- fingers

    private fun send(down: Long, action: Int, points: List<Triple<Int, Float, Float>>) {
        val now = SystemClock.uptimeMillis()
        val properties = points.map { p -> MotionEvent.PointerProperties().apply { id = p.first; toolType = MotionEvent.TOOL_TYPE_FINGER } }.toTypedArray()
        val places = points.map { p -> MotionEvent.PointerCoords().apply { x = p.second; y = p.third; pressure = 1f; size = 1f } }.toTypedArray()
        val event = MotionEvent.obtain(down, now, action, points.size, properties, places, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
        automation.injectInputEvent(event, false)
        event.recycle()
    }

    /** One finger along [points]; [step] milliseconds from one to the next. */
    fun finger(vararg points: Pair<Float, Float>, step: Long = 30, hold: Long = 0) {
        val down = SystemClock.uptimeMillis()
        send(down, MotionEvent.ACTION_DOWN, listOf(Triple(0, points[0].first, points[0].second)))
        if (hold > 0) Thread.sleep(hold)
        for (p in points.drop(1)) {
            Thread.sleep(step)
            send(down, MotionEvent.ACTION_MOVE, listOf(Triple(0, p.first, p.second)))
        }
        Thread.sleep(step)
        val last = points.last()
        send(down, MotionEvent.ACTION_UP, listOf(Triple(0, last.first, last.second)))
    }

    fun tap(at: Rect) = finger(at.exactCenterX() to at.exactCenterY())
    fun tap(name: String, pause: Long = 60) { tap(key(name)); Thread.sleep(pause) }

    fun hold(name: String, milliseconds: Long) {
        val r = key(name)
        finger(r.exactCenterX() to r.exactCenterY(), hold = milliseconds)
    }

    /** Up ([by] negative) or down on a key, in dp. */
    fun flick(name: String, by: Int) {
        Thread.sleep(400)   // right after another key a finger has to go farther
        val r = if (name.length == 1 && name[0] in 'A'..'Z') letter(name[0]) else key(name)
        val d = by * context.resources.displayMetrics.density
        finger(r.exactCenterX() to r.exactCenterY(), r.exactCenterX() to r.exactCenterY() + d / 2, r.exactCenterX() to r.exactCenterY() + d, step = 16)
        Thread.sleep(80)
    }

    /** Letters one after the other, at the pace of a quick typist. */
    fun type(letters: String, pause: Long = 70) {
        for (c in letters) tap(letter(c)).also { Thread.sleep(pause) }
    }

    /** Two thumbs: every finger lands [apart] ms after the one before and lifts [length] ms after landing. */
    fun roll(letters: String, apart: Long, length: Long) {
        val keys = places().toMap()
        class Touch(val id: Int, val at: Rect, val from: Long, val to: Long)
        val touches = letters.mapIndexed { i, c -> Touch(i % 8, keys.getValue(c.uppercase()), i * apart, i * apart + length) }
        val start = SystemClock.uptimeMillis()
        val events = (touches.map { Triple(it.from, 0, it) } + touches.map { Triple(it.to, 1, it) }).sortedWith(compareBy({ it.first }, { -it.second }))
        val down = ArrayList<Touch>()
        fun points() = down.map { Triple(it.id, it.at.exactCenterX(), it.at.exactCenterY()) }
        var first = start
        for ((time, kind, touch) in events) {
            val wait = start + time - SystemClock.uptimeMillis()
            if (wait > 0) Thread.sleep(wait)
            if (kind == 0) {
                down += touch
                val i = down.size - 1
                if (i == 0) first = SystemClock.uptimeMillis()
                send(first, if (i == 0) MotionEvent.ACTION_DOWN else MotionEvent.ACTION_POINTER_DOWN or (i shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), points())
            } else {
                val i = down.indexOf(touch)
                send(first, if (down.size == 1) MotionEvent.ACTION_UP else MotionEvent.ACTION_POINTER_UP or (i shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), points())
                down.removeAt(i)
            }
        }
        Thread.sleep(200)
    }

    // ---- pictures

    private var number = 0

    fun picture(name: String) {
        Thread.sleep(250)   // until it is on the screen
        val shot = automation.takeScreenshot() ?: return log("no picture of $name")
        File(pictures, "%02d-%s.png".format(++number, name)).outputStream().use { shot.compress(Bitmap.CompressFormat.PNG, 90, it) }
    }
}
