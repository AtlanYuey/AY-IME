package com.atlanyuey.ayime.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Candidate
import com.atlanyuey.ayime.engine.Snapshot
import com.atlanyuey.ayime.keyboard.Feedback
import com.atlanyuey.ayime.keyboard.KeyboardView
import com.atlanyuey.ayime.keyboard.LayoutContext
import com.atlanyuey.ayime.keyboard.Layouts
import com.atlanyuey.ayime.keyboard.Style
import com.atlanyuey.ayime.keyboard.TranslateContent
import com.atlanyuey.ayime.predict.T9Pinyin

private val demo = Snapshot(
    preedit = "yue ying", input = "yueying",
    candidates = listOf("月影", "月影输入法", "越影", "月", "越", "约", "悦", "阅", "乐").mapIndexed { i, text -> Candidate(i, text, "") },
)

/** The keyboard as it is with the current settings; with [tries] its keys can be touched. */
@Composable
fun KeyboardPreview(settings: AYSettings, toolbar: Boolean = false, tries: Boolean = false, translation: TranslateContent? = null) {
    val context = LocalContext.current
    LocalConfiguration.current   // light and dark
    val feedback = remember { Feedback(context) }
    val style = Style.make(context, settings)
    val nineKeys = settings.input.defaultLayout == AYSettings.Layout.T9
    AndroidView(
        factory = { KeyboardView(it, style).apply { keys.onKeyDown = feedback::keyDown } },
        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).clearAndSetSemantics { contentDescription = "键盘预览" },
        update = { view ->
            view.isEnabled = tries
            feedback.configure(settings.keyboard)
            view.update(
                style, Layouts.make(LayoutContext(nineKeys = nineKeys, bottomRow = settings.keyboard.bottomRow, returnTitle = if (toolbar) "换行" else "确认")),
                settings.appearance.showPinyin,
            )
            view.keys.balloons = settings.keyboard.keyPopup
            view.bar.alignment = settings.keyboard.toolbarAlignment
            view.bar.setToolbar(nineKeys, settings.input.traditional, translation != null, editing = false, clipboardOpen = false, message = null)
            view.translate(translation != null)
            translation?.let { view.strip.content = it }
            view.keys.setList(if (toolbar) T9Pinyin.idlePunctuation else T9Pinyin.choices("98"))
            view.update(if (toolbar) Snapshot() else demo)
        },
    )
}
