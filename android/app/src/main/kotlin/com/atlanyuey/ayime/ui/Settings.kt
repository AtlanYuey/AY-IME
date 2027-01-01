package com.atlanyuey.ayime.ui

import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Sense
import com.atlanyuey.ayime.keyboard.BuiltInFont
import com.atlanyuey.ayime.keyboard.Fonts
import com.atlanyuey.ayime.keyboard.Histories
import com.atlanyuey.ayime.keyboard.KeyboardService
import com.atlanyuey.ayime.keyboard.Style
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private fun look(body: (AYSettings.Appearance) -> AYSettings.Appearance) = Settings.change { it.copy(appearance = body(it.appearance)) }
private fun input(body: (AYSettings.Input) -> AYSettings.Input) = Settings.change { it.copy(input = body(it.input)) }
private fun keyboard(body: (AYSettings.Keyboard) -> AYSettings.Keyboard) = Settings.change { it.copy(keyboard = body(it.keyboard)) }

// ---- 外观与字体

private val accents = listOf(
    "system" to "默认蓝色", "#5AC8FA" to "天蓝色", "#30B0C7" to "青绿色", "#34C759" to "绿色", "#FF9500" to "橙色", "#FF3B30" to "红色", "#8E8E93" to "灰色",
)

@Composable
fun LookPage(back: () -> Unit, go: (Place) -> Unit) {
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val look = settings.appearance
    Page("外观与字体", back) {
        KeyboardPreview(settings)
        Group("主题") {
            row {
                Segments("键盘外观", listOf(AYSettings.Theme.SYSTEM to "跟随系统", AYSettings.Theme.LIGHT to "浅色", AYSettings.Theme.DARK to "深色"), look.theme) { v -> look { it.copy(theme = v) } }
            }
            row {
                Column(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(12.dp)) {
                    Text("强调色", style = MaterialTheme.typography.bodyLarge)
                    val all = (if (Build.VERSION.SDK_INT >= 31) listOf(Style.WALLPAPER to "壁纸色") else emptyList()) + accents
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        for ((value, name) in all) Dot(value, name, look.accent == value) { look { it.copy(accent = value) } }
                    }
                }
            }
        }
        Group("候选", "选「输入框」时，拼音像电脑上那样直接出现在正在输入的位置，候选栏只放候选词。长按候选栏中的自造词可删除该词条。") {
            row { Item("字体", value = Fonts.title(look.fontFamily), trail = { Sign(R.drawable.ic_right, null, Modifier.size(18.dp)) }) { go(Place.FontList) } }
            row { Dial("字号", "${look.fontSize.roundToInt()}", look.fontSize.toFloat(), 14f..30f, 15) { v -> look { it.copy(fontSize = v.roundToInt().toDouble()) } } }
            row { Dial("粗细", "${look.fontWeight}", look.fontWeight.toFloat(), 100f..900f, 79) { v -> look { it.copy(fontWeight = (v / 10).roundToInt() * 10) } } }
            row { Segments("拼音显示在", listOf(true to "候选栏", false to "输入框"), look.showPinyin) { v -> look { it.copy(showPinyin = v) } } }
        }
    }
}

@Composable
private fun Dot(value: String, name: String, selected: Boolean, choose: () -> Unit) {
    val context = LocalContext.current
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    val color = Color(Style.accent(context, value, dark))
    Box(
        Modifier.size(44.dp).selectable(selected, role = Role.RadioButton, onClick = choose).semantics { contentDescription = name }
            .then(if (selected) Modifier.border(2.dp, color, CircleShape) else Modifier).padding(5.dp).clip(CircleShape)
            .background(if (value == Style.WALLPAPER) Brush.sweepGradient(wallpaper(dark) + wallpaper(dark).first()) else Brush.linearGradient(listOf(color, color))),
        Alignment.Center,
    ) { if (selected) Sign(R.drawable.ic_check, null, Modifier.size(18.dp), Color.White) }
}

@Composable
private fun wallpaper(dark: Boolean): List<Color> {
    if (Build.VERSION.SDK_INT < 31) return listOf(Color.Gray)
    return (if (dark) listOf(android.R.color.system_accent1_300, android.R.color.system_accent2_300, android.R.color.system_accent3_300)
    else listOf(android.R.color.system_accent1_600, android.R.color.system_accent2_600, android.R.color.system_accent3_600)).map { colorResource(it) }
}

@Composable
fun FontPage(back: () -> Unit) {
    val context = LocalContext.current
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val now = settings.appearance.fontFamily
    var version by remember { mutableIntStateOf(0) }
    var problem by remember { mutableStateOf<String?>(null) }
    var removing by remember { mutableStateOf<Fonts.Imported?>(null) }
    var busy by remember { mutableStateOf(false) }
    val imported by produceState(emptyList<Fonts.Imported>(), version) { value = withContext(Dispatchers.IO) { Fonts.imported() } }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { files: List<Uri> ->
        busy = files.isNotEmpty()
        Desk.scope.launch {
            try {
                val last = withContext(Dispatchers.IO) { files.map { Fonts.import(context, it).first() } }.lastOrNull()
                if (last != null) look { it.copy(fontFamily = last) }
            } catch (e: Exception) {
                problem = e.message ?: "无法读取这个文件"
            }
            busy = false
            version++
        }
    }

    @Composable
    fun font(title: String, family: String, subtitle: String?, trail: (@Composable androidx.compose.foundation.layout.RowScope.() -> Unit)? = null) =
        Choice(title, now == family, subtitle, body = {
            val face = remember(family, version) { FontFamily(Fonts.get(family, 400)) }
            Text("月影输入法 永和九年", color = MaterialTheme.colorScheme.onSurfaceVariant, fontFamily = face, fontSize = 17.sp)
        }, trail = trail) { look { it.copy(fontFamily = family) } }

    Page("字体", back) {
        Group("内置") {
            for (f in BuiltInFont.entries) row { font(f.title, f.family, f.subtitle) }
            row { font(Fonts.title(Fonts.OS), Fonts.OS, null) }
        }
        Group("已导入", "支持 TTF、OTF、TTC、OTC。导入后键盘候选会使用该字体。") {
            for (file in imported) for (family in file.families) row {
                font(family, family, file.file.name.takeIf { file.families.size > 1 }) {
                    IconButton({ removing = file }) { Sign(R.drawable.ic_trash, "删除「$family」", Modifier.size(20.dp), MaterialTheme.colorScheme.onSurfaceVariant) }
                }
            }
            row { Act("导入字体…", icon = R.drawable.ic_plus, busy = busy, enabled = !busy) { picker.launch(arrayOf("*/*")) } }
        }
    }
    removing?.let { file ->
        Confirm("删除这个字体？", file.file.name, "删除", { removing = null }) {
            if (now in file.families) look { it.copy(fontFamily = "system") }
            Fonts.remove(file)
            version++
        }
    }
    problem?.let { AlertDialog({ problem = null }, { TextButton({ problem = null }) { Text("好") } }, title = { Text("无法导入字体") }, text = { Text(it) }) }
}

// ---- 输入

@Composable
fun TypingPage(back: () -> Unit) {
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val now = settings.input
    val time = remember { Sense.time() }
    Page("输入", back) {
        Group("键盘布局", "键盘里也可以随时点击候选栏左侧的按钮切换。") {
            row { Choice("全键盘（26 键）", now.defaultLayout == AYSettings.Layout.QWERTY) { input { it.copy(defaultLayout = AYSettings.Layout.QWERTY) } } }
            row { Choice("九宫格（9 键）", now.defaultLayout == AYSettings.Layout.T9) { input { it.copy(defaultLayout = AYSettings.Layout.T9) } } }
        }
        Group("打字") {
            row { Toggle("空格键选择第一个候选", now.spaceSelectsFirst, "关闭后，空格直接上屏输入的拼音字母") { on -> input { it.copy(spaceSelectsFirst = on) } } }
            row { Toggle("繁体输出", now.traditional, "键盘工具栏里也能随时切换") { on -> input { it.copy(traditional = on) } } }
            row {
                Toggle("联想下一个词", now.nextWords, "记住你常连着输入的词。只保存在这台设备上，关闭时一并删除") { on ->
                    input { it.copy(nextWords = on) }
                    if (!on) {
                        Histories.clear()
                        KeyboardService.current?.historyCleared()
                    }
                }
            }
            row { Toggle("成对输入符号", now.pairSymbols, "输入《时同时补上》，光标停在中间") { on -> input { it.copy(pairSymbols = on) } } }
            row { Toggle("理解前文", now.sense, "一个小模型读懂光标前面的话，帮你排候选词。只在这台设备上运行" + if (time > 0) "，每次约需 ${time.roundToInt().coerceAtLeast(1)} 毫秒" else "") { on -> input { it.copy(sense = on) } } }
            row { Toggle("拼音纠错", now.fixTypos, "按到旁边的键、字母打反或漏打时，也能找到想打的词，例如 nijao → 你好") { on -> input { it.copy(fixTypos = on) } } }
            row { Toggle("推荐表情和颜表情", now.faces, "例如「哈哈」后面有 😂 和 (≧▽≦)") { on -> input { it.copy(faces = on) } } }
        }
        Group("排版", "中文与英文、数字之间自动加空格，例如「我有 3 辆汽车」「买了 iPhone 手机」。数字与单位之间也加，例如「30 kg」；°、℃ 和 % 前面不加。连打三个句号会变成「……」。不想要的空格删掉后不会再补上。") {
            row { Toggle("自动排版", now.typeset) { on -> input { it.copy(typeset = on) } } }
        }
        Group("模糊音", "适用于全键盘拼音。修改后几秒内自动生效，不影响打字。") {
            val f = now.fuzzy
            fun fuzzy(name: String, on: Boolean, change: (AYSettings.Fuzzy, Boolean) -> AYSettings.Fuzzy) =
                row { Toggle(name, on, mono = true) { new -> input { it.copy(fuzzy = change(it.fuzzy, new)) } } }
            fuzzy("z = zh", f.zhZ) { v, on -> v.copy(zhZ = on) }
            fuzzy("c = ch", f.chC) { v, on -> v.copy(chC = on) }
            fuzzy("s = sh", f.shS) { v, on -> v.copy(shS = on) }
            fuzzy("n = l", f.nL) { v, on -> v.copy(nL = on) }
            fuzzy("f = h", f.fH) { v, on -> v.copy(fH = on) }
            fuzzy("r = l", f.rL) { v, on -> v.copy(rL = on) }
            fuzzy("an = ang", f.anAng) { v, on -> v.copy(anAng = on) }
            fuzzy("en = eng", f.enEng) { v, on -> v.copy(enEng = on) }
            fuzzy("in = ing", f.inIng) { v, on -> v.copy(inIng = on) }
        }
    }
}

// ---- 按键手感

@Composable
fun FeelPage(back: () -> Unit) {
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val now = settings.keyboard
    Page("按键手感", back) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            KeyboardPreview(settings, toolbar = true, tries = true)
            Note("可以直接点击预览里的按键，感受震动和按键音。", Modifier.padding(horizontal = 12.dp))
        }
        Group("反馈") {
            row { Toggle("震动反馈", now.haptics) { on -> keyboard { it.copy(haptics = on) } } }
            if (now.haptics) row {
                Segments("震动强度", listOf(AYSettings.HapticStrength.LIGHT to "轻", AYSettings.HapticStrength.MEDIUM to "中", AYSettings.HapticStrength.RIGID to "清脆"), now.hapticStrength) { v ->
                    keyboard { it.copy(hapticStrength = v) }
                }
            }
            row { Toggle("按键音", now.sound, "跟随手机的静音和勿扰") { on -> keyboard { it.copy(sound = on) } } }
            row { Toggle("按键放大预览", now.keyPopup) { on -> keyboard { it.copy(keyPopup = on) } } }
        }
        Group(note = "根据已经输入的字母，可能性大的按键触控范围变大，可能性小的变小，按在两个键之间时更少出错。按键的外观不变，按在按键中间永远是这个键。") {
            row { Toggle("智能触控范围", now.smartKeys) { on -> keyboard { it.copy(smartKeys = on) } } }
        }
        Group("工具栏按钮", "键盘顶部的圆形按钮（九键切换、繁、译、剪贴板、编辑）的摆放位置。最左边的月影图标点一下就能打开这个 App。") {
            row {
                Segments(null, listOf(AYSettings.ToolbarAlignment.LEADING to "靠左", AYSettings.ToolbarAlignment.CENTER to "居中", AYSettings.ToolbarAlignment.TRAILING to "靠右"), now.toolbarAlignment) { v ->
                    keyboard { it.copy(toolbarAlignment = v) }
                }
            }
        }
        Group("底排按键", if (now.bottomRow == AYSettings.BottomRow.NUMBERS) "123｜，｜空格｜中英｜换行。上下滑动逗号键输入句号。" else "符号｜中英｜，｜空格｜。｜123｜换行。") {
            row { Segments(null, listOf(AYSettings.BottomRow.NUMBERS to "123 在左", AYSettings.BottomRow.SYMBOLS to "符号在左"), now.bottomRow) { v -> keyboard { it.copy(bottomRow = v) } } }
        }
        Group("键盘高度") {
            row { Dial("高度", "${(now.heightScale * 100).roundToInt()}%", now.heightScale.toFloat(), 0.85f..1.25f, 7) { v -> keyboard { it.copy(heightScale = (v * 20).roundToInt() / 20.0) } } }
        }
    }
}
