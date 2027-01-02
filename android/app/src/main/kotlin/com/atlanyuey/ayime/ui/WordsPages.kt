package com.atlanyuey.ayime.ui

import android.content.Intent
import android.net.Uri
import android.text.format.DateUtils
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atlanyuey.ayime.BuildConfig
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.engine.DataInstaller
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.EngineState
import com.atlanyuey.ayime.engine.WordsUpdater
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** "5 分钟前"; null: never. */
fun ago(time: Long): String? = when {
    time <= 0 -> null
    System.currentTimeMillis() - time < 60_000 -> "刚刚"
    else -> DateUtils.getRelativeTimeSpanString(time, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS).toString()
}

@Composable
fun WordsPage(back: () -> Unit) {
    val context = LocalContext.current
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val update by WordsUpdater.state.collectAsStateWithLifecycle()
    val deploy by Deployer.state.collectAsStateWithLifecycle()
    val state = remember(update, deploy) { EngineState.load() }
    val base by produceState("—", update, deploy) { value = withContext(Dispatchers.IO) { DataInstaller.wanxiangVersion(context) }.ifEmpty { "—" } }
    Page("词库与热词", back) {
        Group("热词与主题词库", "热词每天更新，二次元游戏、剑网三等主题词库随上游更新。都在后台自动下载并生效，不需要重新安装。来源：搜狗细胞词库和人工整理。") {
            row { Toggle("自动更新词库", settings.hotwords.autoUpdate) { on -> Settings.change { it.copy(hotwords = it.hotwords.copy(autoUpdate = on)) } } }
            row { Item("词库版本", value = state.wordsVersion.ifEmpty { "—" }) }
            row { Item("上次检查", value = ago(state.wordsCheckedAt) ?: "—") }
            row {
                Act("立即检查更新", enabled = !update.isWorking, busy = update.isWorking, icon = R.drawable.ic_sync) { Desk.scope.launch { WordsUpdater.update(context.applicationContext, asked = true) } }
            }
            update.message?.let { m -> row { Item(m) } }
        }
        Group("词库", "基础词库由万象拼音提供（CC BY 4.0），它新增、修改和删除的词会自动跟上。词库出现异常时才需要重建。") {
            row { Item("万象拼音", value = base) }
            row { Item("上次更新", value = ago(state.deployed) ?: "—") }
            building(deploy)
            row { Act("重建词库", enabled = deploy !is Deployer.State.Working, icon = R.drawable.ic_retry) { Deployer.run(fromScratch = true) } }
        }
    }
}

@Composable
fun AboutPage(back: () -> Unit, go: (Place) -> Unit) {
    val context = LocalContext.current
    Page("关于", back) {
        Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterHorizontally) {
            Box(Modifier.size(84.dp).clip(RoundedCornerShape(24.dp)).background(colorResource(R.color.icon_background)), Alignment.Center) {
                Image(painterResource(R.drawable.icon_mark), null, Modifier.size(126.dp))
            }
            Text("月影输入法", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            Note("AY-IME ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
        }
        Group(note = "由 librime 与万象拼音驱动。") {
            fun legal(title: String, file: String) = row { Item(title, trail = { Sign(R.drawable.ic_right, null, Modifier.size(18.dp)) }) { go(Place.Legal(title, file)) } }
            legal("开源许可", "THIRD_PARTY_NOTICES.md")
            legal("字体许可证", "AtlanYueySans-OFL.txt")
            legal("AI 服务目录许可证", "AI-Catalog-LICENSE.txt")
            legal("小模型许可证", "Sense-LICENSE.txt")
            legal("MIT 许可证", "LICENSE.txt")
            row {
                Item("源代码", value = "GitHub", trail = { Sign(R.drawable.ic_external, null, Modifier.size(18.dp)) }) {
                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/AtlanYuey/AY-IME"))) }
                }
            }
        }
    }
}

/** The paragraphs of a licence: lines that were only broken for a width are joined, the little Markdown there is gets shown. */
private fun legal(text: String): List<AnnotatedString> {
    val link = Regex("""\[([^\]]+)]\(([^)]+)\)""")
    fun plain(s: String) = s.replace(link) { if (it.groupValues[2].startsWith("http")) "${it.groupValues[1]}（${it.groupValues[2].removePrefix("https://")}）" else it.groupValues[1] }.replace("`", "").replace("**", "").trim()
    fun bold(s: String, rest: String = "") = buildAnnotatedString { withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(s) }; append(rest) }
    val found = ArrayList<AnnotatedString>()
    for (block in text.replace("\r", "").split(Regex("\n\\s*\n"))) {
        val lines = block.lines().filter(String::isNotBlank)
        when {
            lines.isEmpty() -> {}
            lines[0].startsWith("#") -> { found += bold(plain(lines[0].trimStart('#'))); if (lines.size > 1) found += AnnotatedString(plain(lines.drop(1).joinToString(" "))) }
            lines[0].startsWith("|") -> lines.drop(2).forEach { row ->
                val cells = row.trim().trim('|').split(" | ").map(::plain)
                found += bold(cells[0], cells.drop(1).joinToString("") { "\n$it" })
            }
            lines.any { it.startsWith("  ") || it.trimStart().startsWith("- ") || it.trimStart().startsWith("* ") } -> found += AnnotatedString(lines.joinToString("\n") { plain(it) })
            else -> found += AnnotatedString(plain(lines.joinToString(" ")))
        }
    }
    return found
}

@Composable
fun LegalPage(title: String, file: String, back: () -> Unit) {
    val context = LocalContext.current
    val text by produceState(emptyList<AnnotatedString>()) {
        value = withContext(Dispatchers.IO) { runCatching { context.assets.open("legal/$file").use { legal(it.readBytes().decodeToString()) } }.getOrDefault(listOf(AnnotatedString("未找到 $file"))) }
    }
    Frame(title, back) { inner ->
        SelectionContainer(Modifier.padding(inner)) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp, 12.dp, 20.dp, 24.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding())) {
                items(text.size) { Text(text[it], Modifier.padding(bottom = 10.dp), style = MaterialTheme.typography.bodySmall) }
            }
        }
    }
}
