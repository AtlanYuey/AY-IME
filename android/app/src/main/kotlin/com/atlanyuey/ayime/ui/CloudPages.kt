package com.atlanyuey.ayime.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.os.PersistableBundle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.ai.AiUrl
import com.atlanyuey.ayime.cloud.Cloud
import com.atlanyuey.ayime.sync.CloudAccount
import com.atlanyuey.ayime.sync.CloudMemory
import com.atlanyuey.ayime.sync.CloudPassword
import com.atlanyuey.ayime.sync.Sync
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private const val ELSEWHERE = "可以在 iPhone 或电脑上连接 Google Drive，再让这台设备进同一个组，就会自动接上"

object CloudText {
    fun name(kind: String) = when (kind) { "icloud" -> "iCloud 云盘"; "gdrive" -> "Google Drive"; "webdav" -> "WebDAV"; else -> "网盘" }
    fun sign(kind: String) = when (kind) { "icloud" -> R.drawable.ic_cloud; "gdrive" -> R.drawable.ic_drive; else -> R.drawable.ic_cloud }

    /** What tells two storages of the same kind apart. */
    fun detail(account: CloudAccount): String? = when (account.kind) {
        "webdav" -> "${AiUrl.host(account.url) ?: account.url} · ${account.user}"
        "gdrive" -> account.email.ifEmpty { null }
        else -> null
    }

    fun problem(code: String) = when (code) {
        "auth" -> "账号或密码不对，或者登录已失效"
        "denied" -> "没有完成授权"
        "scope" -> "登录时没有勾选「查看、修改、创建和删除您用于此应用的 Google 云端硬盘文件」，请重新登录并勾选"
        "client" -> "Google 还不认识这个安装包：它的包名和签名没有在 Google 后台登记。$ELSEWHERE"
        "play" -> "这台设备没有 Google 服务，不能在这里登录。$ELSEWHERE"
        "google" -> "Google 服务没有完成登录，请稍后再试"
        "forbidden" -> "网盘拒绝了访问"
        "offline" -> "连不上网盘，请检查网络或代理"
        "timeout" -> "网盘没有回应"
        "tls" -> "网盘的安全证书有问题，没有连接"
        "insecure" -> "请使用 https 地址（只有家里的设备可以用 http）"
        "url" -> "这不是一个有效的地址"
        "path" -> "找不到这个位置，请检查地址"
        "quota" -> "网盘空间满了"
        "busy" -> "网盘暂时忙，稍后会再试"
        "api" -> "Google 那边还没有启用 Drive 接口"
        "damaged" -> "有一个文件还没传完，稍后会再试"
        "engine" -> "输入法引擎正忙，稍后会再试"
        "disk" -> "这台设备的存储写不进去"
        "listen" -> "打不开浏览器来登录"
        "password" -> "同步密码不对，网盘里的内容是用另一个密码加密的"
        "password-typo" -> "同步密码抄错了，请再核对一遍"
        else -> "网盘给出了看不懂的回答"
    }
}

/** What is known of a storage, as it changes. */
@Composable
private fun memory(account: CloudAccount): CloudMemory {
    val looked by Sync.clouds.looked.collectAsStateWithLifecycle()
    val now by produceState(CloudMemory(), account, looked) {
        while (true) {
            value = withContext(Dispatchers.IO) { Sync.clouds.memory(account) }
            delay(3000)
        }
    }
    return now
}

@Composable
private fun StorageRow(account: CloudAccount, isOn: Boolean, large: Boolean = false, onClick: (() -> Unit)? = null) {
    val memory = memory(account)
    val problem = memory.problem?.takeIf { isOn && !large && account.kind != "icloud" }
    val state = when {
        account.kind == "icloud" -> "苹果没有给 Android 提供接口，由组里的 iPhone 和 iPad 使用"
        problem != null -> CloudText.problem(problem)
        !isOn -> "已在这台设备上关闭"
        memory.lastSync <= 0 -> "打开一次键盘就会开始同步词库"
        else -> "${ago(memory.lastSync)}同步过 · ${memory.count} 个词"
    }
    Item(
        CloudText.name(account.kind), listOfNotNull(CloudText.detail(account), state).joinToString("\n"), warns = problem != null,
        lead = { Badge(CloudText.sign(account.kind), Hue.blue, if (large) 48.dp else 40.dp) }, lines = 5, onClick = onClick,
    )
}

@Composable
fun CloudsPage(back: () -> Unit, go: (Place) -> Unit) {
    val google = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { Desk.signedIn(it.data) }
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val data by Sync.clouds.flow.collectAsStateWithLifecycle()
    val now by Desk.cloud.collectAsStateWithLifecycle()
    LaunchedEffect(Unit) { Desk.forgetProblem(); Cloud.tellSetup() }
    Page("网盘同步", back) {
        if (data.live.isEmpty()) Group {
            row { Intro("用网盘同步所有设备", "设备不在同一个网络里、不同时开机也能同步。先加密再上传，网盘那边看不到内容。") { Badge(R.drawable.ic_cloud, Hue.blue, 72.dp) } }
        } else Group("已连接", "每个网盘里都有完整的一份，其中一个用不了时，其他的照常同步。") {
            for (a in data.live) row { StorageRow(a, a.slot !in data.off) { go(Place.Storage(a.slot)) } }
        }
        Group(if (data.live.isEmpty()) "选择网盘" else "再连一个", "可以同时连几个。只需在一台设备上设置，组里的其他设备会自动接上。", now.problem?.let(CloudText::problem)) {
            row {
                Item("Google Drive", "登录一次，只能看到输入法自己的文件", lead = { Badge(R.drawable.ic_drive, Hue.blue) }, enabled = now.working == null, busy = now.working == "gdrive") {
                    Desk.signInToGoogle { runCatching { google.launch(IntentSenderRequest.Builder(it).build()) }.onFailure { Desk.signedIn(null) } }
                }
            }
            row { Item("WebDAV", "坚果云、Nextcloud、群晖等", lead = { Badge(R.drawable.ic_cloud, Hue.blue) }, enabled = now.working == null) { go(Place.WebDav) } }
        }
        Group("同步内容", "外观、输入习惯、模糊音、按键手感，还有 AI 的服务、密钥和语言，在所有设备上保持一致，以最后一次修改为准。连着同一个网盘的设备会自动进入同一个设备组。") {
            row { Item("个人词库", value = "始终同步") }
            row { Toggle("输入法设置", settings.sync.settings) { on -> Settings.change { it.copy(sync = it.sync.copy(settings = on)) } } }
            row { Toggle("AI 翻译设置", settings.sync.ai) { on -> Settings.change { it.copy(sync = it.sync.copy(ai = on)) } } }
        }
    }
}

@Composable
fun WebDavPage(back: () -> Unit) {
    val now by Desk.cloud.collectAsStateWithLifecycle()
    var url by rememberSaveable { mutableStateOf("") }
    var user by rememberSaveable { mutableStateOf("") }
    var pass by remember { mutableStateOf("") }
    val before = rememberSaveable { Desk.cloud.value.connected }
    LaunchedEffect(Unit) { Desk.forgetProblem() }
    LaunchedEffect(now.connected, now.pending) { if (now.connected != before || now.pending != null) back() }
    fun connect() { if (url.isNotBlank() && user.isNotBlank() && pass.isNotEmpty()) Desk.connect(CloudAccount("webdav", url = url.trim(), user = user.trim(), pass = pass)) }
    val plain = KeyboardOptions(KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Next)
    Page("WebDAV", back) {
        Group(note = "会在里面建一个名为 AY-IME 的文件夹。", warning = now.problem?.let(CloudText::problem)) {
            row { Entry(url, "地址", { url = it }, hint = "https://…", options = plain.copy(keyboardType = KeyboardType.Uri)) }
            row { Entry(user, "用户名", { user = it }, options = plain.copy(keyboardType = KeyboardType.Email)) }
            row {
                Entry(pass, "密码", { pass = it }, options = plain.copy(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done), actions = KeyboardActions { connect() }, hides = PasswordVisualTransformation())
            }
        }
        Button(::connect, Modifier.fillMaxWidth(), enabled = now.working == null && url.isNotBlank() && user.isNotBlank() && pass.isNotEmpty()) {
            if (now.working != null) Busy() else Text("连接", Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.titleMedium)
        }
        Group(note = "坚果云要用单独的应用密码：登录坚果云网页版，在「账户信息 → 安全选项 → 第三方应用管理」里添加一个应用，把生成的密码填到上面。") {
            row { Act("填入坚果云的地址", icon = R.drawable.ic_edit) { url = "https://dav.jianguoyun.com/dav/" } }
        }
    }
}

@Composable
fun StoragePage(slot: String, back: () -> Unit) {
    val context = LocalContext.current
    val data by Sync.clouds.flow.collectAsStateWithLifecycle()
    val account = data[slot]?.takeIf { !it.deleted }
    var disconnects by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(account == null) { if (account == null) back() }
    LaunchedEffect(copied) { if (copied) { delay(2000); copied = false } }
    Page(CloudText.name(account?.kind.orEmpty()), back) {
        if (account == null) return@Page
        val memory = memory(account)
        val isOn = slot !in data.off
        val usable = account.kind != "icloud"
        Group(note = if (usable) "弹出键盘时取来其他设备的新词，打字停下来时把自己的发出去。" else null, warning = memory.problem?.takeIf { isOn && usable }?.let(CloudText::problem)) {
            row { StorageRow(account, isOn, large = true) }
            if (usable) row { Toggle("在这台设备上同步", isOn) { on -> Sync.clouds.update { it.copy(off = if (on) it.off - slot else it.off + slot) } } }
        }
        if (usable) Group("其他设备", warning = if (memory.strangers.isEmpty()) null else "有设备用的是另一个同步密码，读不到它的内容。请在那台设备上输入下面这个。") {
            val devices = memory.devices.values.sortedByDescending { it.time }
            for (d in devices) row { Item(d.name.ifEmpty { "未命名" }, value = ago(d.time)) }
            if (devices.isEmpty()) row { Item("还没有其他设备连上这个网盘") }
        }
        Group("同步密码", "组里的设备会自动拿到。组外的设备连接同一个网盘时，要输入它。没有它，谁都打不开网盘里的内容。") {
            row {
                val shown = CloudPassword.shown(account.password)
                Item(shown, if (copied) "已复制" else "点一下复制", trail = { Sign(if (copied) R.drawable.ic_check else R.drawable.ic_copy, null, Modifier.size(20.dp), MaterialTheme.colorScheme.primary) }) {
                    // Neither the keyboard's list nor the other devices take it over.
                    val clip = ClipData.newPlainText(null, shown)
                    clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
                    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
                    copied = true
                }
            }
        }
        Group { row { Act("断开网盘", dangerous = true, icon = R.drawable.ic_cloud_off) { disconnects = true } } }
    }
    if (disconnects) Confirm(
        "断开这个网盘？", "组里的其他设备也会断开它。网盘里的文件和各台设备上的词都会留着。只想在这台设备上停用，请关闭上面的开关。", "断开", { disconnects = false },
    ) { Desk.disconnect(slot) }
}

/** Other devices use the storage already, and this one does not know their password. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PasswordSheet(account: CloudAccount) {
    val now by Desk.cloud.collectAsStateWithLifecycle()
    var password by remember { mutableStateOf("") }
    var again by remember { mutableStateOf(false) }
    fun enter() { if (password.isNotBlank()) Desk.connect(account, password) }
    ModalBottomSheet(Desk::forgetPending, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding().imePadding().padding(20.dp, 0.dp, 20.dp, 20.dp), Arrangement.spacedBy(16.dp)) {
            Text("输入同步密码", Modifier.padding(horizontal = 12.dp), style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
            Group(
                note = "你的其他设备已经在用这个网盘了。同步密码在那台设备的「网盘同步」里，点进这个网盘就能看到。先让两台设备进同一个组，就不用输入。",
                warning = now.problem?.let(CloudText::problem),
            ) {
                row {
                    Entry(
                        password, "同步密码", { password = it }, hint = "XXXXX-XXXXX-XXXXX-XXXXX", style = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                        options = KeyboardOptions(KeyboardCapitalization.Characters, autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                        actions = KeyboardActions { enter() },
                    )
                }
            }
            Button(::enter, Modifier.fillMaxWidth(), enabled = now.working == null && password.isNotBlank()) {
                if (now.working != null) Busy() else Text("继续", Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.titleMedium)
            }
            TextButton({ again = true }, Modifier.fillMaxWidth(), enabled = now.working == null) { Text("忘记密码，重新开始", color = MaterialTheme.colorScheme.error) }
        }
    }
    if (again) Confirm("清空网盘里的内容？", "各台设备上的词和设置不受影响。其他设备之后要输入新的同步密码。", "清空并重新开始", { again = false }) { Desk.startAgain(account) }
}
