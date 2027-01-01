package com.atlanyuey.ayime.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Button
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.Ai
import com.atlanyuey.ayime.ai.AiCatalog
import com.atlanyuey.ayime.ai.AiClient
import com.atlanyuey.ayime.ai.AiData
import com.atlanyuey.ayime.ai.AiFailure
import com.atlanyuey.ayime.ai.AiService
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.ai.AiUrl
import com.atlanyuey.ayime.keyboard.TranslateContent
import com.atlanyuey.ayime.sync.Sync
import java.util.UUID
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch

private val demo = TranslateContent("英语", "周末一起去看展吗？", "Want to go to the exhibition together this weekend?", TranslateContent.Phase.READY)
private fun AiFailure.shown() = if (detail.isEmpty()) message else "$message\n$detail"

@Composable
fun AiIcon(provider: AiCatalog.Provider) {
    val context = LocalContext.current
    val image = remember(provider.icon) {
        provider.icon?.let { runCatching { context.assets.open("ai/$it.png").use(BitmapFactory::decodeStream).asImageBitmap() }.getOrNull() }
    }
    if (image != null) Box(Modifier.size(38.dp).clip(CircleShape).background(Color.White), Alignment.Center) { Image(image, null, Modifier.size(24.dp)) }
    else Box(Modifier.size(38.dp).clip(CircleShape).background(Hue.gray), Alignment.Center) { Text(provider.name.take(1), color = Color.White, fontWeight = FontWeight.SemiBold) }
}

@Composable
fun AiPage(back: () -> Unit, go: (Place) -> Unit) {
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val data by AiStore.flow.collectAsStateWithLifecycle()
    val state by Sync.store.flow.collectAsStateWithLifecycle()
    val catalog = AiStore.catalog
    val scope = rememberCoroutineScope()
    var trial by rememberSaveable { mutableStateOf("") }
    var answer by remember { mutableStateOf<Result<String>?>(null) }
    var working by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { Sync.node.connect(again = true) }

    Page("AI 翻译", back) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            KeyboardPreview(settings, toolbar = true, translation = demo)
            Note("点键盘上方的「译」开始翻译：正常打字，停一下译文就会出现，按回车上屏译文，点上面的原文则上屏原文。密码框里不会翻译。", Modifier.padding(horizontal = 12.dp))
        }
        Group { row { Item("翻译成", value = catalog.languageName(data.prefs.target), trail = { Sign(R.drawable.ic_right, null, Modifier.size(18.dp)) }) { go(Place.Language) } } }
        val sync = settings.sync
        Group(
            "服务",
            "密钥加密保存在这台设备上，翻译时只发给对应的服务。" + when {
                state.group.isEmpty -> "在「设备互联」里添加其他设备后，服务、密钥和语言会自动保持一致，还能使用电脑上登录的 ChatGPT 账号。"
                !sync.enabled || !sync.ai -> "「设备互联」里关闭了 AI 翻译，设置只在这台设备上生效。"
                !data.account -> "设置会和其他设备自动保持一致。在电脑版的「AI 翻译」里登录 ChatGPT 后，这里也能直接使用。"
                else -> "设置会和其他设备自动保持一致。"
            },
        ) {
            for (s in data.visible) row {
                Choice(s.name, data.activeId == s.id, s.model.ifEmpty { "还没有选择模型" }, { AiIcon(catalog.provider(s.provider)) }, trail = {
                    IconButton({ go(Place.Service(s.provider, s.id)) }) { Sign(R.drawable.ic_edit, "编辑「${s.name}」", Modifier.size(20.dp), MaterialTheme.colorScheme.onSurfaceVariant) }
                }) { AiStore.change { d, now -> d.use(s.id, now) } }
            }
            if (data.account) row {
                val computer = state.group.peers.firstOrNull { it.account }?.member?.shown ?: "电脑"
                Choice("ChatGPT", data.activeId == AiData.CHATGPT, "通过「$computer」使用你的 ChatGPT 套餐", { AiIcon(catalog.provider("openAI")) }) {
                    AiStore.change { d, now -> d.use(AiData.CHATGPT, now) }
                }
            }
            row { Act("添加服务", icon = R.drawable.ic_plus) { go(Place.Providers) } }
        }
        if (data.activeId != null) Group("试一试") {
            row { Entry(trial, "输入要翻译的文字…", { trial = it }, lines = 4) }
            answer?.let { a ->
                row {
                    SelectionContainer(Modifier.padding(16.dp, 12.dp)) {
                        a.fold({ Text(it) }, { Text((it as? AiFailure)?.shown() ?: it.message.orEmpty(), color = Hue.warning, style = MaterialTheme.typography.bodySmall) })
                    }
                }
            }
            row {
                Act("用「${data.activeName}」翻译", enabled = !working && trial.isNotBlank(), busy = working, icon = R.drawable.ic_translate) {
                    working = true
                    scope.launch {
                        answer = try { Result.success(Ai.translate(trial.trim())) } catch (e: AiFailure) { Result.failure(e) }
                        working = false
                    }
                }
            }
        }
    }
}

/** A long list with a search field. */
@Composable
private fun <T> Finder(
    title: String, back: () -> Unit, hint: String, groups: (String) -> List<Pair<String?, List<T>>>, empty: String, key: (T) -> Any, row: @Composable (T) -> Unit,
) {
    var words by rememberSaveable { mutableStateOf("") }
    val found = remember(words) { groups(words.trim().lowercase()).filter { it.second.isNotEmpty() } }
    Frame(title, back) { inner ->
        LazyColumn(
            Modifier.fillMaxSize().padding(inner).imePadding(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp),
            contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp, 12.dp, 16.dp, 24.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()),
        ) {
            item {
                TextField(
                    words, { words = it }, Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(bottom = 12.dp), placeholder = { Text(hint) }, singleLine = true,
                    leadingIcon = { Sign(R.drawable.ic_search, null, Modifier.size(20.dp)) }, shape = CircleShape,
                    colors = TextFieldDefaults.colors(
                        focusedContainerColor = MaterialTheme.colorScheme.surfaceBright, unfocusedContainerColor = MaterialTheme.colorScheme.surfaceBright,
                        focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                    ),
                )
            }
            for ((name, all) in found) {
                if (name != null) item(name) {
                    Text(name, Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(12.dp, 14.dp, 12.dp, 6.dp), MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleSmall)
                }
                items(all.size, { key(all[it]) }) { i ->
                    val top = if (i == 0) 22.dp else 5.dp
                    val bottom = if (i == all.size - 1) 22.dp else 5.dp
                    Surface(Modifier.widthIn(max = 640.dp).fillMaxWidth().animateItem(), RoundedCornerShape(top, top, bottom, bottom), MaterialTheme.colorScheme.surfaceBright) { row(all[i]) }
                }
            }
            if (found.isEmpty()) item { Text(empty, Modifier.padding(32.dp), MaterialTheme.colorScheme.onSurfaceVariant) }
        }
    }
}

@Composable
fun LanguagePage(back: () -> Unit) {
    val data by AiStore.flow.collectAsStateWithLifecycle()
    Finder("翻译成", back, "搜索语言", { words -> listOf(null to AiStore.catalog.languages.filter { words.isEmpty() || words in "${it.name} ${it.prompt} ${it.id}".lowercase() }) }, "没有找到", { it.id }) { language ->
        Choice(language.name, data.prefs.target == language.id) { AiStore.change { d, now -> d.target(language.id, now) }; back() }
    }
}

@Composable
fun ProvidersPage(back: () -> Unit, go: (Place) -> Unit) {
    val catalog = AiStore.catalog
    Finder("添加服务", back, "搜索服务商", { words ->
        catalog.groups.map { g -> (if (g.id == "local") "电脑上的模型" else g.name) to catalog.providers.filter { it.group == g.id && (words.isEmpty() || words in "${it.name} ${it.id} ${it.search.orEmpty()}".lowercase()) } }
    }, "没有找到。可以选「自定义」，填写任何兼容 OpenAI 的接口地址。", { it.id }) { p ->
        Item(p.name, lead = { AiIcon(p) }) { go(Place.Service(p.id, null)) }
    }
}

private class Said(val text: String, val good: Boolean = false, val bad: Boolean = false)

/** Address, key and model of one service. Saving tries it with a short sentence. */
@Composable
fun ServicePage(provider: AiCatalog.Provider, existing: AiService?, back: () -> Unit, done: () -> Unit) {
    val scope = rememberCoroutineScope()
    val id = rememberSaveable { existing?.id ?: UUID.randomUUID().toString().replace("-", "") }
    var name by rememberSaveable { mutableStateOf(existing?.name ?: provider.name) }
    var url by rememberSaveable { mutableStateOf(existing?.url ?: provider.url) }
    var key by remember { mutableStateOf("") }   // never in a saved state
    var chosen by rememberSaveable { mutableStateOf(existing?.model.orEmpty()) }
    var models by remember { mutableStateOf<List<String>?>(null) }
    var busy by remember { mutableStateOf(false) }
    var said by remember { mutableStateOf<Said?>(null) }
    var removes by remember { mutableStateOf(false) }

    /** A saved key only goes to the host it was saved for. */
    fun savedKey() = existing?.takeIf { AiUrl.host(it.url) == AiUrl.host(AiUrl.base(url)) }?.key.orEmpty()
    fun currentKey() = AiUrl.cleanKey(key).ifEmpty { savedKey() }
    val needsKey = !provider.noKey && provider.id != "other"

    fun loadModels() {
        val base = AiUrl.base(url)
        if (base.isEmpty()) { said = Said("请先填写接口地址", bad = true); return }
        busy = true
        said = Said("正在获取模型列表…")
        scope.launch {
            try {
                val all = AiClient.models(base, currentKey())
                said = if (all.isEmpty()) Said("这个服务没有给出模型列表，请直接填写模型名称。", bad = true) else null
                models = all.ifEmpty { null }
            } catch (e: AiFailure) {
                said = Said("${e.shown()}\n也可以直接填写模型名称。", bad = true)
            }
            busy = false
        }
    }

    fun save() {
        val service = AiService(id, provider.id, name.trim().ifEmpty { provider.name }, AiUrl.base(url), chosen.trim(), currentKey())
        val problem = AiUrl.problem(service.url) ?: when {
            service.key.isEmpty() && needsKey -> "请填写 API Key"
            service.model.isEmpty() -> "请选择或填写一个模型"
            !service.isValid -> "内容太长"
            else -> null
        }
        if (problem != null) { said = Said(problem, bad = true); return }
        busy = true
        AiStore.change { d, now -> d.save(service, now) }
        said = Said("已保存，正在试着翻译一句话…")
        scope.launch {
            if (AiUrl.isLoopback(service.url)) Sync.node.push(setup = true).joinAll()   // the computer has to know it first
            try {
                val text = Ai.translate("你好，很高兴认识你！", service.id)
                said = Said("可以用了：$text", good = true)
                AiStore.change { d, now -> d.use(service.id, now) }
                delay(1400)
                done()
            } catch (e: AiFailure) {
                said = Said("已保存，但还不能翻译：${e.shown()}", bad = true)
            }
            busy = false
        }
    }

    val plain = KeyboardOptions(KeyboardCapitalization.None, autoCorrectEnabled = false)
    Page(if (existing == null) provider.name else "编辑服务", back) {
        Group {
            row { Entry(name, "名称", { name = it }) }
            provider.intl?.let { intl -> row { Segments("地区", listOf(false to "国内站", true to "国际站"), AiUrl.base(url) == intl) { url = if (it) intl else provider.url } } }
        }
        Group(note = if (AiUrl.isLoopback(url)) "这里的 127.0.0.1 指你的电脑。翻译时由组里的电脑代为调用，电脑要开着并在同一个局域网里。" else null) {
            row { Entry(url, "接口地址", { url = it }, hint = "https://…/v1", options = plain.copy(keyboardType = KeyboardType.Uri)) }
            row {
                Entry(
                    key, "API Key", { key = it }, hint = if (savedKey().isNotEmpty()) "已保存，留空表示不改" else if (provider.noKey) "不需要" else "粘贴 API Key",
                    options = plain.copy(keyboardType = KeyboardType.Password), hides = PasswordVisualTransformation(),
                )
            }
            row { Entry(chosen, "模型", { chosen = it }, hint = "模型名称", options = plain) }
            row { Act("从列表里选模型…", enabled = !busy && !AiUrl.isLoopback(url), icon = R.drawable.ic_search) { loadModels() } }
        }
        said?.let { s ->
            SelectionContainer(Modifier.padding(horizontal = 12.dp)) {
                Text(s.text, color = if (s.bad) Hue.warning else if (s.good) Hue.good else MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
        Button(::save, Modifier.fillMaxWidth(), enabled = !busy) {
            if (busy) Busy() else Text("保存并测试", Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.titleMedium)
        }
        if (existing != null) Group { row { Act("删除这个服务", dangerous = true, enabled = !busy, icon = R.drawable.ic_trash) { removes = true } } }
    }
    if (removes) Confirm("删除「$name」？", "你的其他设备上也会一起删除。", "删除", { removes = false }) {
        AiStore.change { d, now -> d.remove(id, now) }
        done()
    }
    models?.let { all ->
        androidx.compose.ui.window.Dialog({ models = null }, androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)) {
            Finder("选择模型", { models = null }, "搜索模型", { words -> listOf(null to all.filter { words in it.lowercase() }) }, "没有找到", { it }) { model ->
                Choice(model, model == chosen) { chosen = model; models = null }
            }
        }
    }
}
