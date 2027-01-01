package com.atlanyuey.ayime.ui

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import com.atlanyuey.ayime.keyboard.Style

/** The colours of the signs in the lists, the same hues as in the other editions. */
object Hue {
    val blue = Color(0xFF2F7DF6)
    val sky = Color(0xFF19A7D8)
    val teal = Color(0xFF1AA3A0)
    val green = Color(0xFF2EA65A)
    val orange = Color(0xFFF08A24)
    val red = Color(0xFFE5484D)
    val pink = Color(0xFFE0558F)
    val indigo = Color(0xFF5B67E0)
    val gray = Color(0xFF7C8594)

    /** Something needs attention; readable as text, too. */
    val warning @Composable get() = if (isSystemInDarkTheme()) Color(0xFFFFB35C) else Color(0xFFB65A00)
    val good @Composable get() = if (isSystemInDarkTheme()) Color(0xFF6AD38B) else Color(0xFF1C8743)
}

/** The app in the accent of the keyboard, or in the colours of the wallpaper. */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun Theme(accent: String, content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val context = LocalContext.current
    val scheme = if (accent == Style.WALLPAPER && Build.VERSION.SDK_INT >= 31) {
        if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
    } else {
        val main = Color(Style.accent(context, accent, dark))
        val on = if (main.luminance() > 0.45f) Color(0xFF10131A) else Color.White
        fun tint(part: Float, ground: Color) = main.copy(alpha = part).compositeOver(ground)
        if (dark) {
            val ground = Color(0xFF0B0C0F)
            val card = Color(0xFF1B1D22)
            darkColorScheme(
                primary = main, onPrimary = on, primaryContainer = tint(0.30f, card), onPrimaryContainer = tint(0.25f, Color.White),
                secondary = main, onSecondary = on, secondaryContainer = tint(0.26f, card), onSecondaryContainer = tint(0.20f, Color.White),
                tertiary = main, onTertiary = on, tertiaryContainer = tint(0.26f, card), onTertiaryContainer = tint(0.20f, Color.White),
                background = ground, onBackground = Color(0xFFECEDF0), surface = ground, onSurface = Color(0xFFECEDF0),
                surfaceVariant = Color(0xFF2A2D34), onSurfaceVariant = Color(0xFFA9AEB9), surfaceTint = main,
                surfaceBright = card, surfaceDim = ground, surfaceContainerLowest = ground, surfaceContainerLow = Color(0xFF15171B),
                surfaceContainer = ground, surfaceContainerHigh = Color(0xFF22252B), surfaceContainerHighest = Color(0xFF2D3038),
                outline = Color(0xFF6E7480), outlineVariant = Color(0xFF34383F), error = Color(0xFFFF8A85), onError = Color(0xFF3A0907),
            )
        } else {
            val ground = Color(0xFFF1F3F7)
            lightColorScheme(
                primary = main, onPrimary = on, primaryContainer = tint(0.16f, Color.White), onPrimaryContainer = tint(0.75f, Color.Black),
                secondary = main, onSecondary = on, secondaryContainer = tint(0.14f, Color.White), onSecondaryContainer = tint(0.70f, Color.Black),
                tertiary = main, onTertiary = on, tertiaryContainer = tint(0.14f, Color.White), onTertiaryContainer = tint(0.70f, Color.Black),
                background = ground, onBackground = Color(0xFF16181D), surface = ground, onSurface = Color(0xFF16181D),
                surfaceVariant = Color(0xFFE3E6EC), onSurfaceVariant = Color(0xFF5D6470), surfaceTint = main,
                surfaceBright = Color.White, surfaceDim = Color(0xFFDDE0E6), surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFF7F8FA),
                surfaceContainer = ground, surfaceContainerHigh = Color(0xFFE9ECF1), surfaceContainerHighest = Color(0xFFDFE3EA),
                outline = Color(0xFF8A919D), outlineVariant = Color(0xFFD3D8E0), error = Color(0xFFC9302C), onError = Color.White,
            )
        }
    }
    MaterialTheme(colorScheme = scheme, motionScheme = MotionScheme.expressive(), content = content)
}
