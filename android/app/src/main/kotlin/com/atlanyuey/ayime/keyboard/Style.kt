package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import com.atlanyuey.ayime.engine.AYSettings
import kotlin.math.pow
import kotlin.math.sqrt

/** Colours and measures of the keyboard, in dp: big keys, narrow gutters, one colour for all keys. */
data class Style(
    val dark: Boolean,
    val accent: Int,
    val fontFamily: String,
    val fontSize: Float,
    val fontWeight: Int,
    val heightScale: Float,
) {
    val candidateFont: Typeface get() = Fonts.get(fontFamily, fontWeight)

    val keyRadius get() = 8f
    val rowGap get() = 10 * sqrt(heightScale)
    val padRowGap get() = 6.5f
    val keyGap get() = 5.5f
    val sideInset get() = 4f
    val topInset get() = 4f
    val bottomInset get() = 5f

    fun keysHeight(landscape: Boolean, tablet: Boolean): Float =
        heightScale * if (tablet) (if (landscape) 260f else 244f) else if (landscape) 164f else 228f

    val key = if (dark) white(0.158f) else Color.WHITE
    val pressedKey = if (dark) white(0.3f) else gray(0.8f)
    val keyText = if (dark) Color.WHITE else Color.BLACK
    val spaceText = if (dark) white(0.72f) else black(0.62f)
    val secondaryText = if (dark) white(0.55f) else black(0.5f)
    val separator = if (dark) white(0.14f) else black(0.11f)
    val pressedCandidate = if (dark) white(0.2f) else black(0.13f)
    val popup = if (dark) gray(0.32f) else Color.WHITE
    val popupEdge = if (dark) white(0.16f) else black(0.12f)
    val round = if (dark) white(0.13f) else black(0.07f)
    val pressedRound = if (dark) white(0.24f) else black(0.15f)
    val ground = if (dark) gray(0.09f) else Color.rgb(226, 228, 232)

    /** Behind the first candidate: the accent colour, a little calmer than on a key. */
    val candidateFill = blend(accent, if (dark) Color.BLACK else Color.WHITE, if (dark) 0.14f else 0.06f)
    val highlight = alpha(accent, if (dark) 0.28f else 0.14f)

    /** Text on the accent colour. */
    val onAccent = if (luminance(accent) > 0.36f) gray(0.08f) else Color.WHITE
    val accentPressed = blend(accent, Color.BLACK, if (dark) 0.22f else 0.18f)

    /** The accent colour for text, legible on this ground. */
    val accentText = luminance(accent).let {
        if (!dark && it > 0.26f) blend(accent, Color.BLACK, 0.28f) else if (dark && it < 0.22f) blend(accent, Color.WHITE, 0.28f) else accent
    }

    companion object {
        /** [accent] of settings.json for the colour that Android makes from the wallpaper. */
        const val WALLPAPER = "wallpaper"

        fun make(context: Context, settings: AYSettings): Style {
            val system = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
            val look = settings.appearance
            val dark = when (look.theme) {
                AYSettings.Theme.LIGHT -> false
                AYSettings.Theme.DARK -> true
                AYSettings.Theme.SYSTEM -> system
            }
            return Style(
                dark, accent(context, look.accent, dark), look.fontFamily, look.fontSize.toFloat(), look.fontWeight,
                settings.keyboard.heightScale.toFloat(),
            )
        }

        fun accent(context: Context, value: String, dark: Boolean): Int {
            if (value == WALLPAPER && Build.VERSION.SDK_INT >= 31) {
                return context.getColor(if (dark) android.R.color.system_accent1_300 else android.R.color.system_accent1_600)
            }
            return hex(value) ?: if (dark) 0xff0a84ff.toInt() else 0xff007aff.toInt()
        }

        /** "#RRGGBB" */
        private fun hex(s: String): Int? =
            s.trim().removePrefix("#").takeIf { it.length == 6 }?.toIntOrNull(16)?.let { it or 0xff000000.toInt() }

        private fun gray(v: Float) = (v * 255 + 0.5f).toInt().let { Color.rgb(it, it, it) }
        private fun white(a: Float) = alpha(Color.WHITE, a)
        private fun black(a: Float) = alpha(Color.BLACK, a)
        fun alpha(color: Int, a: Float): Int = (color and 0xffffff) or ((a * 255 + 0.5f).toInt().coerceIn(0, 255) shl 24)

        fun blend(a: Int, b: Int, part: Float): Int {
            fun mix(x: Int, y: Int) = (x + (y - x) * part + 0.5f).toInt()
            return Color.rgb(mix(Color.red(a), Color.red(b)), mix(Color.green(a), Color.green(b)), mix(Color.blue(a), Color.blue(b)))
        }

        /** WCAG 2.1 */
        private fun luminance(c: Int): Float {
            fun linear(v: Int): Double = (v / 255.0).let { if (it <= 0.03928) it / 12.92 else ((it + 0.055) / 1.055).pow(2.4) }
            return (0.2126 * linear(Color.red(c)) + 0.7152 * linear(Color.green(c)) + 0.0722 * linear(Color.blue(c))).toFloat()
        }
    }
}
