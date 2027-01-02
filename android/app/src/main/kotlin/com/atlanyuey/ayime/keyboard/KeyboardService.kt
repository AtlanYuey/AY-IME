package com.atlanyuey.ayime.keyboard

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.os.PowerManager
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.widget.FrameLayout
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.Sense
import com.atlanyuey.ayime.sync.Sync
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/** What Android starts when the keyboard is needed. */
class KeyboardService : InputMethodService() {
    private val scope = MainScope()
    private lateinit var controller: Controller
    private var keyboard: KeyboardView? = null
    private var barHeight = 0
    private var wantsSwitcher = false

    override fun onCreate() {
        super.onCreate()
        Prediction.load(this)
        controller = Controller(this, scope)
        current = controller
        scope.launch { Settings.flow.collect { controller.settingsChanged() } }
        scope.launch { AiStore.flow.collect { controller.aiChanged() } }
        scope.launch { Deployer.state.collect { controller.deployChanged() } }
        registerReceiver(screen, IntentFilter(Intent.ACTION_SCREEN_ON).apply { addAction(Intent.ACTION_SCREEN_OFF) })
        Sync.need(Sync.Need.SCREEN, getSystemService(PowerManager::class.java).isInteractive)
    }

    /** As long as this is the keyboard in use, the other devices are connected while somebody uses this one. */
    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = Sync.need(Sync.Need.SCREEN, intent.action == Intent.ACTION_SCREEN_ON)
    }

    override fun onDestroy() {
        unregisterReceiver(screen)
        Sync.need(Sync.Need.SCREEN, false)
        controller.disappeared()
        if (current === controller) current = null
        scope.cancel()
        super.onDestroy()
    }

    /** Again after every turn of the device and every change between light and dark. */
    override fun onCreateInputView(): View {
        val style = controller.makeStyle()
        val view = KeyboardView(this, style)
        keyboard = view
        window?.window?.let { if (Build.VERSION.SDK_INT >= 30) WindowCompat.setDecorFitsSystemWindows(it, false) }
        val frame = Frame(view)
        controller.attach(view)
        paintFrame(frame, style)
        return frame
    }

    /**
     * Leaves room for the navigation bar and the camera, as far as the window itself has not.
     *
     * On Android 14 the first word about them comes when the window has its size already, in the middle of the same
     * pass, and that pass swallows what is asked for meanwhile: the lowest row of keys then stayed under the bar. So
     * this looks before every picture whether everything is right, and asks once more when the pass is over.
     */
    private inner class Frame(private val view: KeyboardView) : FrameLayout(this), ViewTreeObserver.OnPreDrawListener {
        private val at = IntArray(2)
        private var asked = 0

        init {
            addView(view, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
            ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets -> insets.also(::fit) }
        }

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            viewTreeObserver.addOnPreDrawListener(this)
        }

        override fun onDetachedFromWindow() {
            viewTreeObserver.removeOnPreDrawListener(this)
            super.onDetachedFromWindow()
        }

        override fun onPreDraw(): Boolean {
            ViewCompat.getRootWindowInsets(this)?.let(::fit)
            val missing = maxOf(view.measuredHeight - height, at[1] + view.measuredHeight - rootView.height)
            if (missing > 0 && missing != asked) post(::requestLayout)   // once: a tiny window may have no more room
            asked = missing
            return true
        }

        private fun fit(insets: WindowInsetsCompat) {
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            var left = bars.left
            var right = bars.right
            var bottom = bars.bottom
            if (isLaidOut) {
                getLocationInWindow(at)
                left -= at[0]
                right -= maxOf(rootView.width - at[0] - width, 0)
                bottom -= maxOf(rootView.height - at[1] - height, 0)
            }
            setPadding(maxOf(left, 0), 0, maxOf(right, 0), 0)
            view.bottomSpace = maxOf(bottom, 0)
            if (barHeight == bars.bottom) return
            barHeight = bars.bottom
            refreshGlobe()
        }
    }

    private fun paintFrame(frame: View, style: Style) {
        frame.setBackgroundColor(style.ground)
        val window = window?.window ?: return
        @Suppress("DEPRECATION")
        window.navigationBarColor = style.ground
        if (Build.VERSION.SDK_INT >= 29) window.isNavigationBarContrastEnforced = false
        WindowCompat.getInsetsController(window, frame).isAppearanceLightNavigationBars = !style.dark
    }

    override fun setInputView(view: View) {
        super.setInputView(view)
        ViewCompat.requestApplyInsets(view)
    }

    /** Landscape: the app stays visible above the keyboard. */
    override fun onEvaluateFullscreenMode(): Boolean = false

    override fun onStartInput(info: EditorInfo, restarting: Boolean) {
        super.onStartInput(info, restarting)
        controller.started(info, restarting)
    }

    override fun onStartInputView(info: EditorInfo, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        controller.appeared(restarting)
        keyboard?.let { paintFrame(it.parent as View, controller.makeStyle()) }
        refreshGlobe()
    }

    override fun onFinishInputView(finishing: Boolean) {
        controller.disappeared()
        super.onFinishInputView(finishing)
    }

    override fun onFinishInput() {
        controller.stopped()
        super.onFinishInput()
    }

    override fun onUpdateSelection(oldStart: Int, oldEnd: Int, start: Int, end: Int, markedStart: Int, markedEnd: Int) {
        super.onUpdateSelection(oldStart, oldEnd, start, end, markedStart, markedEnd)
        controller.editor.reported(start, end, markedStart, markedEnd)
    }

    override fun onLowMemory() {
        super.onLowMemory()
        Sense.close()
    }

    // ---- changing the keyboard

    override fun onCustomImeSwitcherButtonRequestedVisible(visible: Boolean) {
        wantsSwitcher = visible
        refreshGlobe()
    }

    /** The bar below the keyboard has a button for it nearly everywhere. */
    private fun refreshGlobe() {
        val others = Build.VERSION.SDK_INT >= 28 && shouldOfferSwitchingToNextInputMethod()
        val bar = if (Build.VERSION.SDK_INT >= 30) barHeight else window?.window?.decorView?.rootWindowInsets?.let(::systemBar) ?: 0
        controller.needsGlobe = others && (wantsSwitcher || bar < 40 * resources.displayMetrics.density)
    }

    @Suppress("DEPRECATION")
    private fun systemBar(insets: WindowInsets): Int = insets.stableInsetBottom

    companion object {
        /** The keyboard, if it runs: the app shares its process. */
        var current: Controller? = null
            private set
    }
}
