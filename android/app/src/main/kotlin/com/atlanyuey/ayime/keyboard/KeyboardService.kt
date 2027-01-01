package com.atlanyuey.ayime.keyboard

import android.inputmethodservice.InputMethodService
import android.os.Build
import android.view.View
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
    }

    override fun onDestroy() {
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
        val frame = FrameLayout(this)
        frame.addView(view, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT))
        val window = window?.window
        if (window != null && Build.VERSION.SDK_INT >= 30) WindowCompat.setDecorFitsSystemWindows(window, false)
        ViewCompat.setOnApplyWindowInsetsListener(frame) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            frame.setPadding(bars.left, 0, bars.right, 0)
            view.bottomSpace = bars.bottom
            barHeight = bars.bottom
            refreshGlobe()
            insets
        }
        controller.attach(view)
        paintFrame(frame, style)
        return frame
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
