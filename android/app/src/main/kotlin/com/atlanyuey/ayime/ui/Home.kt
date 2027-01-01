package com.atlanyuey.ayime.ui

import android.content.Context
import android.content.Intent
import android.provider.Settings.ACTION_INPUT_METHOD_SETTINGS
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.EngineState
import com.atlanyuey.ayime.sync.Sync
import kotlinx.coroutines.delay

/** Whether Android knows the keyboard, and whether it is the one in use. */
data class Standing(val isOn: Boolean, val isUsed: Boolean) {
    companion object {
        fun of(context: Context): Standing {
            val manager = context.getSystemService(InputMethodManager::class.java)
            val mine = manager.enabledInputMethodList.firstOrNull { it.packageName == context.packageName } ?: return Standing(false, false)
            val used = android.provider.Settings.Secure.getString(context.contentResolver, android.provider.Settings.Secure.DEFAULT_INPUT_METHOD)
            return Standing(true, used == mine.id)
        }
    }
}

/** Follows it: Android does not tell, and its own dialogs lie over the app. */
@Composable
fun standing(): Standing {
    val context = LocalContext.current
    val focus = LocalWindowInfo.current.isWindowFocused
    var now by remember { mutableStateOf(Standing.of(context)) }
    LaunchedEffect(focus) {
        while (true) {
            now = Standing.of(context)
            delay(if (now.isUsed) 5000 else 700)
        }
    }
    return now
}

private fun choose(context: Context) = context.getSystemService(InputMethodManager::class.java).showInputMethodPicker()
private fun switchOn(context: Context) { runCatching { context.startActivity(Intent(ACTION_INPUT_METHOD_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) } }

@Composable
fun HomePage(go: (Place) -> Unit) {
    val context = LocalContext.current
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val ai by AiStore.flow.collectAsStateWithLifecycle()
    val sync by Sync.store.flow.collectAsStateWithLifecycle()
    val clouds by Sync.clouds.flow.collectAsStateWithLifecycle()
    val state by Deployer.state.collectAsStateWithLifecycle()
    val version = remember(state) { EngineState.load().wordsVersion }
    val standing = standing()
    var trial by rememberSaveable { mutableStateOf("") }

    Page("月影输入法", null) {
        KeyboardPreview(settings)
        Group {
            row {
                when {
                    standing.isUsed -> Item("键盘已启用", "正在使用月影输入法", lead = { Badge(R.drawable.ic_check, Hue.green) })
                    standing.isOn -> Item("切换到月影输入法", "已经打开，还没有设为当前键盘", lead = { Badge(R.drawable.ic_keyboard, Hue.orange) }) { choose(context) }
                    else -> Item("启用月影输入法", "两步就好", lead = { Badge(R.drawable.ic_keyboard, Hue.blue) }, trail = { Sign(R.drawable.ic_right, null, Modifier.size(18.dp)) }) { go(Place.Guide) }
                }
            }
            building(state)
        }
        Group("设置") {
            row { Link("外观与字体", R.drawable.ic_palette, Hue.sky) { go(Place.Look) } }
            row { Link("输入", R.drawable.ic_typing, Hue.green, if (settings.input.defaultLayout == AYSettings.Layout.T9) "九键" else "全键盘") { go(Place.Typing) } }
            row { Link("按键手感", R.drawable.ic_vibrate, Hue.orange) { go(Place.Feel) } }
            row { Link("AI 翻译", R.drawable.ic_translate, Hue.indigo, ai.activeName) { go(Place.Ai) } }
            row {
                val peers = sync.group.peers
                Link("设备互联", R.drawable.ic_devices, Hue.teal, if (peers.size > 1) "一组 ${peers.size + 1} 台" else peers.firstOrNull()?.let { sync.group.label(it.id) } ?: "未添加") { go(Place.Devices) }
            }
            row {
                val all = clouds.live
                Link("网盘同步", R.drawable.ic_cloud, Hue.blue, if (all.size > 1) "${all.size} 个网盘" else all.firstOrNull()?.let { CloudText.name(it.kind) } ?: "未设置") { go(Place.Clouds) }
            }
            row { Link("词库与热词", R.drawable.ic_words, Hue.pink, version.ifEmpty { null }) { go(Place.Words) } }
        }
        Group("试一试", if (standing.isUsed) null else "点一下输入框，再把键盘切换到「月影输入法」。") {
            row {
                Entry(trial, "在这里试试输入…", { trial = it }, lines = 4, options = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences))
            }
        }
        Group { row { Link("关于", R.drawable.ic_info, Hue.gray) { go(Place.About) } } }
    }
}

/** How the compiling goes, if there is something to tell. */
fun Rows.building(state: Deployer.State) {
    when (state) {
        Deployer.State.Idle -> {}
        is Deployer.State.Working -> row {
            Item(
                if (state.isFirst) "正在准备词库…" else "正在后台更新词库…",
                if (state.isFirst) "第一次大约需要一分钟，之后随时可以打字" else "可以照常打字，完成后自动生效", lead = { Busy(38.dp) },
            )
        }
        is Deployer.State.Failed -> row {
            Item("词库没有编译成功", state.why, lead = { Badge(R.drawable.ic_warning, Hue.orange) }, trail = {
                FilledTonalButton({ Deployer.run(fromScratch = true) }) { Text("重试") }
            })
        }
    }
}

@Composable
fun GuidePage(back: () -> Unit) {
    val context = LocalContext.current
    val standing = standing()
    Page("启用键盘", back) {
        Group {
            row { Step(1, "打开「月影输入法」", "在系统的键盘列表里打开它。Android 会提醒一句「可能会收集你输入的文字」，每个第三方键盘都有这句。", standing.isOn) }
            row { Step(2, "切换到「月影输入法」", "在弹出的列表里选它，就成为当前键盘。", standing.isUsed) }
        }
        if (standing.isUsed) {
            Row(Modifier.fillMaxWidth().padding(12.dp), Arrangement.Center, Alignment.CenterVertically) { Text("已经可以用了", color = Hue.good, fontWeight = FontWeight.SemiBold) }
            Button(back, Modifier.fillMaxWidth(), contentPadding = ButtonDefaults.ContentPadding) { Text("完成") }
        } else {
            Button({ if (standing.isOn) choose(context) else switchOn(context) }, Modifier.fillMaxWidth()) {
                Text(if (standing.isOn) "切换键盘" else "打开系统设置", Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.titleMedium)
            }
        }
        Group("你输入的内容") {
            row { Item("只在这台设备上处理", "联网只用于更新词库，还有你自己打开的功能：设备互联、网盘同步和 AI 翻译。", lead = { Badge(R.drawable.ic_key, Hue.gray) }) }
            row { Item("密码框里不记、不学、不翻译", "也不会进剪贴板列表，不会发给其他设备。", lead = { Badge(R.drawable.ic_eye_off, Hue.gray) }) }
        }
    }
}

@Composable
private fun Step(number: Int, title: String, text: String, done: Boolean) = Item(title, text, lines = 6, lead = {
    if (done) Badge(R.drawable.ic_check, Hue.green) else Surface(Modifier.size(38.dp), androidx.compose.foundation.shape.CircleShape, MaterialTheme.colorScheme.primary) {
        Box(contentAlignment = Alignment.Center) { Text("$number", color = MaterialTheme.colorScheme.onPrimary, fontWeight = FontWeight.SemiBold) }
    }
})
