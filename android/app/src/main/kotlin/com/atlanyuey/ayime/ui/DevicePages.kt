package com.atlanyuey.ayime.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.atlanyuey.ayime.R
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.sync.Member
import com.atlanyuey.ayime.sync.PairingLink
import com.atlanyuey.ayime.sync.Peer
import com.atlanyuey.ayime.sync.Sync
import com.atlanyuey.ayime.sync.SyncNode.Status
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private fun share(body: (AYSettings.Sync) -> AYSettings.Sync) = Settings.change { it.copy(sync = body(it.sync)) }
private val Member.sign get() = when (kind) { "pc" -> R.drawable.ic_computer; "pad" -> R.drawable.ic_tablet; else -> R.drawable.ic_phone }

fun openAppSettings(context: Context) {
    runCatching { context.startActivity(Intent(ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))) }
}

/** Android 17 asks before an app may reach devices in the same network; before, [then] comes at once. */
@Composable
fun localNetwork(then: (Boolean) -> Unit): () -> Unit {
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission(), then)
    return { if (Sync.isAllowed) then(true) else ask.launch(Manifest.permission.ACCESS_LOCAL_NETWORK) }
}

@Composable
fun DevicesPage(back: () -> Unit, go: (Place) -> Unit) {
    val context = LocalContext.current
    val settings by Settings.flow.collectAsStateWithLifecycle()
    val state by Sync.store.flow.collectAsStateWithLifecycle()
    val status by Sync.node.status.collectAsStateWithLifecycle()
    val sent by Desk.clipboardNote.collectAsStateWithLifecycle()
    val sync = settings.sync
    val peers = state.group.peers
    var leaves by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    var allowed by remember { mutableStateOf(Sync.isAllowed) }
    val ask = localNetwork { allowed = it; if (it) Sync.node.connect(again = true) else openAppSettings(context) }
    LaunchedEffect(Unit) { Sync.node.connect(again = true) }

    Page("设备互联", back) {
        if (!allowed && peers.isNotEmpty()) Group {
            row { Item("需要「附近的设备」权限", "没有它，Android 不让月影连接同一个网络里的设备。", lead = { Badge(R.drawable.ic_wifi, Hue.orange) }, warns = true) { ask() } }
        }
        if (peers.isEmpty()) Group {
            row {
                Intro("让你的设备连在一起", "在任何一台上复制，到其他设备上直接粘贴；自造词互相备份，AI 翻译共用一套设置。手机、平板和电脑进同一个组，每台只要加入一次，就和组里所有设备互联。内容只在局域网里加密传输。") { PairingPicture(Desk.Phase.Ready, "pc") }
            }
        }
        Group(
            if (peers.isEmpty()) null else "设备组 · ${peers.size + 1} 台",
            if (peers.isEmpty()) "设备要在同一个局域网里。连着同一个网盘的设备会自动进组，不用扫码。"
            else "组里每台设备都直接相连，哪台不在都不影响。新设备只要扫一次组里任意一台的码，就和所有设备互联，不用一台一台配对。",
            if (peers.isNotEmpty() && !state.group.me.isActive) "这台设备已被移出设备组。要重新加入，请扫描组里任意一台的二维码。" else null,
        ) {
            for (peer in peers) row { DeviceRow(peer, state.group.label(peer.id) ?: peer.member.shown, status[peer.id]) { go(Place.Device(peer.id)) } }
            row { Act("添加设备", icon = R.drawable.ic_plus) { go(Place.AddDevice) } }
        }
        if (peers.isNotEmpty()) {
            Group("同步内容", "月影是当前键盘时，只要屏幕亮着就和其他设备保持连接，不用先弹出键盘。") {
                row { Toggle("局域网同步", sync.enabled) { on -> share { it.copy(enabled = on) } } }
                row { Toggle("剪贴板", sync.clipboard, enabled = sync.enabled) { on -> share { it.copy(clipboard = on) } } }
                if (sync.clipboard) row { Toggle("自动发送这台设备复制的文字", sync.sendCopies, enabled = sync.enabled) { on -> share { it.copy(sendCopies = on) } } }
                row { Toggle("个人词库", sync.dictionary, enabled = sync.enabled) { on -> share { it.copy(dictionary = on) } } }
                row { Toggle("AI 翻译设置", sync.ai, enabled = sync.enabled) { on -> share { it.copy(ai = on) } } }
                row { Toggle("输入法设置", sync.settings, enabled = sync.enabled) { on -> share { it.copy(settings = on) } } }
            }
            if (sync.enabled && sync.clipboard) Group("剪贴板", "在其他设备上复制的文字会出现在键盘候选栏，点一下就输入；长按输入框选「粘贴」也是它。") {
                row { Item("把剪贴板发到所有设备", sent, trail = { FilledTonalButton(Desk::sendClipboard) { Text("发送") } }) }
            }
            if (sync.enabled && sync.dictionary) Group("个人词库", "自造词和常用词在每台设备上都存一份，互相合并、不会覆盖。每 30 分钟自动进行一次。换设备或重装后，进组一次就能找回。", state.wordsError) {
                row { Item("上次互相备份", value = ago(peers.maxOf { it.lastDict }) ?: "尚未进行") }
                state.ownWords?.let { n -> row { Item("这台设备", value = "$n 个词") } }
                row { Act("立即备份一次", enabled = status.values.any { it == Status.Online }, icon = R.drawable.ic_sync) { Sync.node.requestWords() } }
            }
        }
        Group("这台设备", if (peers.isEmpty()) "其他设备会看到这个名称。" else "所有设备都会看到这个名称。离开后，已经同步过来的词语仍留在这台设备上。") {
            row { NameEntry(state.group.me) }
            if (peers.isNotEmpty()) row { Act("离开设备组", dangerous = true, enabled = !leaving, busy = leaving, icon = R.drawable.ic_logout) { leaves = true } }
        }
    }
    if (leaves) Confirm("离开设备组？", "这台设备不再与其他设备同步，其他设备之间仍然互联。已经合并进来的词不会被删除。", "离开", { leaves = false }) {
        leaving = true
        Desk.scope.launch {
            val me = Sync.store.me
            Sync.node.leave()
            com.atlanyuey.ayime.sync.Clips.update { it.leaveGroup(me) }
            Desk.clipboardNote.value = null
            leaving = false
        }
    }
}

@Composable
private fun DeviceRow(peer: Peer, name: String, status: Status?, large: Boolean = false, onClick: (() -> Unit)? = null) {
    val text = when (status) {
        Status.Online -> "已连接"
        Status.Connecting -> "正在连接…"
        is Status.Offline if large || peer.refused -> status.why
        else -> ago(peer.lastSeen)?.let { "不在线 · 上次连接 $it" } ?: if (peer.member.isComputer) "不在线" else "不在线，在它上面打开键盘就会连上"
    }
    Item(name, text, lead = {
        Box {
            Badge(peer.member.sign, Hue.teal, if (large) 48.dp else 40.dp)
            val color = if (status == Status.Online) Hue.green else if (peer.refused) Hue.orange else Color(0xFFA6ADB8)
            Box(Modifier.align(Alignment.BottomEnd).size(13.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceBright).padding(2.dp).clip(CircleShape).background(color))
        }
    }, lines = if (large) 5 else 2, busy = status == Status.Connecting, onClick = onClick)
}

/** The name that a person gives a device; without one it goes by what it calls itself. */
@Composable
private fun NameEntry(member: Member) {
    val shown = member.given.ifEmpty { member.name.ifEmpty { member.shown } }
    var text by remember(shown) { mutableStateOf(shown) }
    var focused by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    fun commit() {
        val name = text.trim()
        if (name == shown) return
        // An empty field brings back the name that the device has by itself.
        Sync.node.rename(member.id, if (name == member.name) "" else name)
        if (name.isEmpty()) text = shown
    }
    DisposableEffect(Unit) { onDispose(::commit) }
    Entry(
        text, "名称", { text = it }, Modifier.onFocusChanged { if (focused && !it.isFocused) commit(); focused = it.isFocused },
        options = KeyboardOptions(imeAction = ImeAction.Done), actions = KeyboardActions { focus.clearFocus() },
    )
}

@Composable
fun DevicePage(id: String, back: () -> Unit) {
    val state by Sync.store.flow.collectAsStateWithLifecycle()
    val status by Sync.node.status.collectAsStateWithLifecycle()
    val clouds by Sync.clouds.flow.collectAsStateWithLifecycle()
    var removes by remember { mutableStateOf(false) }
    val peer = state.group[id]?.takeIf { it.member.isActive }
    LaunchedEffect(peer == null) { if (peer == null) back() }
    Page("设备", back) {
        if (peer == null) return@Page
        val name = state.group.label(id) ?: peer.member.shown
        Group(note = "改名后，你的所有设备上都会显示新名称。") {
            row { DeviceRow(peer, name, status[id], large = true) }
            row { NameEntry(peer.member) }
            row { Act("重新连接", enabled = status[id] is Status.Offline || status[id] == null, icon = R.drawable.ic_sync) { Sync.node.connect(again = true) } }
        }
        if (peer.words != null || peer.lastDict > 0 || peer.account) Group {
            peer.words?.let { n -> row { Item("个人词库", value = "$n 个词") } }
            ago(peer.lastDict)?.let { t -> row { Item("上次互相备份", value = t) } }
            if (peer.account) row { Item("ChatGPT", value = "已登录，可供翻译使用") }
        }
        Group { row { Act("移除这台设备", dangerous = true, icon = R.drawable.ic_trash) { removes = true } } }
        if (removes) Confirm(
            "移除「$name」？", "组里所有设备都会与它断开，要重新扫码才能再加入。" + if (clouds.live.isEmpty()) "" else "它如果连着你的网盘，网盘同步不受影响，要在它上面断开。",
            "移除", { removes = false },
        ) { Sync.node.remove(id) }
    }
}

// ---- adding

@Composable
fun AddDevicePage(back: () -> Unit, go: (Place) -> Unit) {
    val context = LocalContext.current
    var shows by rememberSaveable { mutableStateOf(false) }
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { if (it) go(Place.Scan) else openAppSettings(context) }
    Page("添加设备", back) {
        Group { row { Segments(null, listOf(false to "扫描二维码", true to "显示二维码"), shows) { shows = it } } }
        if (shows) Group(note = "在另一台手机或平板上安装月影输入法，扫描这个码：安卓在「设备互联」→「添加设备」里扫，iPhone 和 iPad 用「相机」扫。有几台就依次扫，每台只扫一次，就和组里所有设备互联。") { row { OwnCode() } }
        else {
            Group("添加电脑", "每台电脑只扫一次，用哪台手机扫都行，扫完就和组里所有设备互联。电脑同时连着几个网络也没关系，会自己找到能用的那个。") {
                row { Item("在电脑上打开「月影输入法 设置」→「同步」，打开局域网同步", lead = { Number(1) }) }
                row { Item("点击「添加设备」，屏幕上会出现二维码", lead = { Number(2) }) }
                row { Item("用下面的按钮扫描，两边的设备就并成一个组", lead = { Number(3) }) }
            }
            Group("添加手机或平板") {
                row { Item("在那台设备的「设备互联」→「添加设备」里选择显示二维码，用下面的按钮扫描", lead = { Badge(R.drawable.ic_phone, Hue.teal) }) }
            }
            Button({ camera.launch(Manifest.permission.CAMERA) }, Modifier.fillMaxWidth()) {
                Sign(R.drawable.ic_scan, null, Modifier.padding(end = 10.dp).size(22.dp))
                Text("扫描二维码", Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.titleMedium)
            }
        }
    }
}

@Composable
private fun Number(n: Int) = Box(Modifier.size(28.dp).clip(CircleShape).background(Hue.teal), Alignment.Center) { Text("$n", color = Color.White, style = MaterialTheme.typography.labelLarge) }

/** A code for another device, as long as it is shown: a new one for each, and when its time is over. */
@Composable
private fun OwnCode() {
    val state by Sync.store.flow.collectAsStateWithLifecycle()
    val joined by Sync.node.joined.collectAsStateWithLifecycle()
    var code by remember { mutableStateOf<String?>(null) }
    var allowed by remember { mutableStateOf(Sync.isAllowed) }
    val ask = localNetwork { allowed = it }
    LaunchedEffect(Unit) { if (!allowed) ask() }
    LaunchedEffect(allowed) {
        if (!Settings.now.sync.enabled) share { it.copy(enabled = true) }
        Sync.node.endPairing()
        while (true) {
            code = Sync.node.offerPairing()   // the same one until it is used or over
            delay(700)
        }
    }
    DisposableEffect(Unit) { onDispose { Sync.node.endPairing() } }
    Column(Modifier.fillMaxWidth().padding(20.dp), Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally) {
        Box(Modifier.size(244.dp), Alignment.Center) {
            val image = remember(code) { code?.let(::picture) }
            if (!allowed) TextButton(ask) { Text("允许连接附近的设备") }
            else if (image == null) Busy(44.dp)
            else Image(image.asImageBitmap(), "配对二维码", Modifier.fillMaxSize().clip(RoundedCornerShape(20.dp)).background(Color.White).padding(14.dp), filterQuality = FilterQuality.None)
        }
        if (joined.isEmpty()) Text(state.deviceName, style = MaterialTheme.typography.titleMedium)
        else {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Sign(R.drawable.ic_check, null, Modifier.size(20.dp), Hue.good)
                Text("${joined.joinToString("、") { state.group.label(it) ?: "另一台设备" }} 已进组", color = Hue.good, style = MaterialTheme.typography.titleMedium)
            }
            Note("还有设备就接着扫。")
        }
    }
}

/** One pixel for each square. */
private fun picture(text: String): Bitmap {
    val bits = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 0))
    val pixels = IntArray(bits.width * bits.height) { if (bits.get(it % bits.width, it / bits.width)) 0xff000000.toInt() else -1 }
    return Bitmap.createBitmap(pixels, bits.width, bits.height, Bitmap.Config.ARGB_8888)
}

/** Two devices and how they get on. */
@Composable
fun PairingPicture(phase: Desk.Phase, other: String) = Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
    @Composable
    fun one(sign: Int, size: Dp = 68.dp) = Box(Modifier.size(size).clip(RoundedCornerShape(22.dp)).background(Hue.teal), Alignment.Center) { Sign(sign, null, Modifier.size(34.dp), Color.White) }
    one(Sync.store.group.me.sign)
    AnimatedContent(phase, Modifier.size(36.dp), label = "phase") { p ->
        Box(Modifier.size(36.dp), Alignment.Center) {
            when (p) {
                Desk.Phase.Working -> Busy(36.dp)
                Desk.Phase.Done -> Sign(R.drawable.ic_done, null, Modifier.size(30.dp), Hue.good)
                Desk.Phase.Ready -> Sign(R.drawable.ic_link, null, Modifier.size(26.dp), MaterialTheme.colorScheme.onSurfaceVariant)
                else -> Sign(R.drawable.ic_warning, null, Modifier.size(28.dp), Hue.warning)
            }
        }
    }
    one(Member(Sync.store.me, kind = other).sign)
}

/** Confirms a pairing that a QR code asks for. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairingSheet(link: PairingLink) {
    val context = LocalContext.current
    val phase by Desk.phase.collectAsStateWithLifecycle()
    val state by Sync.store.flow.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = { Desk.phase.value != Desk.Phase.Working })
    val pair = localNetwork { if (it) Desk.pair(link) else Desk.refused() }
    fun close() { scope.launch { sheet.hide(); Desk.link.value = null } }

    ModalBottomSheet({ Desk.link.value = null }, sheetState = sheet, containerColor = MaterialTheme.colorScheme.surfaceBright) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(28.dp, 8.dp, 28.dp, 20.dp),
            Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally,
        ) {
            PairingPicture(phase, link.kind)
            Text(
                when (phase) {
                    Desk.Phase.Ready -> "与「${link.name}」进同一个组"
                    Desk.Phase.Working -> "正在加入…"
                    Desk.Phase.Done -> "已进组"
                    Desk.Phase.NeedsPermission -> "需要「附近的设备」权限"
                    is Desk.Phase.Failed -> "没有连上"
                },
                Modifier.padding(top = 10.dp), style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center,
            )
            Text(
                when (val p = phase) {
                    Desk.Phase.Ready -> "组里的设备共用剪贴板、自造词、输入法设置和 AI 翻译。只要这一次，就和组里所有设备互联。数据只在局域网内加密传输。"
                    Desk.Phase.Working -> if (link.addresses.size > 1) "正在它连接的 ${link.addresses.size} 个网络里寻找。" else "正在找它，几秒就好。"
                    Desk.Phase.Done -> {
                        val names = state.group.peers.mapNotNull { state.group.labels[it.id] }
                        (if (names.size > 1) "现在和${names.joinToString("、")}互联。" else "") + "在其他设备上复制的文字，会出现在这里的键盘候选栏；这里复制的，那边也能直接粘贴。"
                    }
                    Desk.Phase.NeedsPermission -> "请在系统设置的「权限」里允许月影输入法使用「附近的设备」，然后回来重试。"
                    is Desk.Phase.Failed -> p.why
                },
                Modifier.heightIn(min = 66.dp), MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
            )
            Button(
                {
                    when (phase) {
                        Desk.Phase.Done -> close()
                        Desk.Phase.NeedsPermission -> openAppSettings(context)
                        Desk.Phase.Ready, is Desk.Phase.Failed -> pair()
                        Desk.Phase.Working -> {}
                    }
                },
                Modifier.fillMaxWidth(), enabled = phase != Desk.Phase.Working,
            ) {
                Text(
                    when (phase) {
                        Desk.Phase.Ready, Desk.Phase.Working -> "加入"
                        Desk.Phase.Done -> "完成"
                        Desk.Phase.NeedsPermission -> "打开设置"
                        is Desk.Phase.Failed -> "重试"
                    },
                    Modifier.padding(vertical = 6.dp), style = MaterialTheme.typography.titleMedium,
                )
            }
            if (phase != Desk.Phase.Done) TextButton({ if (phase == Desk.Phase.NeedsPermission) pair() else close() }, enabled = phase != Desk.Phase.Working) {
                Text(if (phase == Desk.Phase.NeedsPermission) "重试" else "取消")
            }
        }
    }
}
