package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.AYSettings.HapticStrength

/** Ticks and clicks. Both are calls to another process, so they do not hold up the typing. */
class Feedback(context: Context) {
    private val vibrator: Vibrator? =
        if (Build.VERSION.SDK_INT >= 31) context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        else @Suppress("DEPRECATION") context.getSystemService(Vibrator::class.java)
    private val audio = context.getSystemService(AudioManager::class.java)
    private var tick: VibrationEffect? = null
    private var soft: VibrationEffect? = null
    private var sound = true

    fun configure(settings: AYSettings.Keyboard) {
        sound = settings.sound
        val on = settings.haptics && vibrator?.hasVibrator() == true
        tick = if (on) effect(settings.hapticStrength) else null
        soft = if (on) effect(HapticStrength.LIGHT) else null
    }

    private fun effect(strength: HapticStrength): VibrationEffect = if (Build.VERSION.SDK_INT >= 29) {
        VibrationEffect.createPredefined(
            when (strength) {
                HapticStrength.LIGHT -> VibrationEffect.EFFECT_TICK
                HapticStrength.MEDIUM -> VibrationEffect.EFFECT_CLICK
                HapticStrength.RIGID -> VibrationEffect.EFFECT_HEAVY_CLICK
            },
        )
    } else {
        val (ms, force) = when (strength) {
            HapticStrength.LIGHT -> 10L to 70
            HapticStrength.MEDIUM -> 14L to 130
            HapticStrength.RIGID -> 18L to 220
        }
        VibrationEffect.createOneShot(ms, if (vibrator?.hasAmplitudeControl() == true) force else VibrationEffect.DEFAULT_AMPLITUDE)
    }

    fun keyDown(key: KeyModel) {
        val effect = tick
        val click = if (!sound) -1 else when (key.action) {
            KeyAction.Backspace -> AudioManager.FX_KEYPRESS_DELETE
            KeyAction.Space -> AudioManager.FX_KEYPRESS_SPACEBAR
            KeyAction.Return -> AudioManager.FX_KEYPRESS_RETURN
            else -> AudioManager.FX_KEYPRESS_STANDARD
        }
        if (effect == null && click < 0) return
        handler.post {
            effect?.let(::vibrate)
            if (click >= 0) audio.playSoundEffect(click, 0.4f)
        }
    }

    /** Another thing is chosen: only a tick. */
    fun pulse() {
        val effect = soft ?: return
        handler.post { vibrate(effect) }
    }

    private fun vibrate(effect: VibrationEffect) {
        val v = vibrator ?: return
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) v.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH)) else v.vibrate(effect)
        }
    }

    private companion object {
        val handler by lazy { Handler(HandlerThread("feedback", Process.THREAD_PRIORITY_URGENT_DISPLAY).apply { start() }.looper) }
    }
}
