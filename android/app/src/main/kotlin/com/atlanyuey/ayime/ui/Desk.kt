package com.atlanyuey.ayime.ui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Base64
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.cloud.Cloud
import com.atlanyuey.ayime.sync.ClipLog
import com.atlanyuey.ayime.sync.Clips
import com.atlanyuey.ayime.sync.CloudAccount
import com.atlanyuey.ayime.sync.CloudProblem
import com.atlanyuey.ayime.sync.CloudSetup
import com.atlanyuey.ayime.sync.GoogleDrive
import com.atlanyuey.ayime.sync.LocalNetwork
import com.atlanyuey.ayime.sync.PairingLink
import com.atlanyuey.ayime.sync.Sync
import com.atlanyuey.ayime.sync.SyncCrypto
import com.atlanyuey.ayime.sync.SyncError
import com.atlanyuey.ayime.sync.SyncNode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val places = mapOf(
    "look" to Place.Look, "fonts" to Place.FontList, "typing" to Place.Typing, "feel" to Place.Feel, "ai" to Place.Ai, "devices" to Place.Devices,
    "clouds" to Place.Clouds, "words" to Place.Words, "about" to Place.About, "guide" to Place.Guide,
)

/** What goes on while the app is open, whichever page is shown. Main thread only. */
object Desk {
    val scope: CoroutineScope = MainScope()

    // ---- pairing

    sealed interface Phase {
        data object Ready : Phase
        data object Working : Phase
        data object Done : Phase
        data object NeedsPermission : Phase
        data class Failed(val why: String) : Phase
    }

    /** From a QR code; drives the sheet. */
    val link = MutableStateFlow<PairingLink?>(null)
    private val pairing = MutableStateFlow<Phase>(Phase.Ready)
    val phase: StateFlow<Phase> get() = pairing

    fun offer(new: PairingLink) {
        if (pairing.value == Phase.Working) return
        pairing.value = Phase.Ready
        link.value = new
    }

    fun refused() { pairing.value = Phase.NeedsPermission }

    fun pair(link: PairingLink) {
        if (pairing.value == Phase.Working) return
        pairing.value = Phase.Working
        scope.launch {
            pairing.value = try {
                Sync.node.pair(link)
                if (!Settings.now.sync.enabled) Settings.change { it.copy(sync = it.sync.copy(enabled = true)) }
                Sync.node.connect()
                Sync.node.push(members = true)
                Phase.Done
            } catch (_: SyncError.Permission) {
                Phase.NeedsPermission
            } catch (_: SyncError.Unreachable) {
                if (!Sync.isAllowed) Phase.NeedsPermission else Phase.Failed(LocalNetwork.advice(link.addresses))
            } catch (e: SyncError) {
                Phase.Failed(e.message.orEmpty())
            }
        }
    }

    // ---- clipboard

    val clipboardNote = MutableStateFlow<String?>(null)

    /** The text on the clipboard goes to all devices. */
    fun sendClipboard() = Clips.text { text ->
        clipboardNote.value = when {
            text.isNullOrEmpty() -> "剪贴板里没有文字"
            text.encodeToByteArray().size > ClipLog.MAX_BYTES -> "文字太长（超过 256 KB）"
            else -> {
                Clips.update { it.copied(SyncCrypto.clipId(text), text, Sync.store.me, true, Clips.now) }
                Sync.node.push(clips = true)
                val group = Sync.store.group
                val status = Sync.node.status.value
                val names = group.peers.filter { status[it.id] == SyncNode.Status.Online }.mapNotNull { group.label(it.id) }
                if (names.isEmpty()) "现在没有设备在线，连上后会自动送到" else "已发送到${names.joinToString("、")}"
            }
        }
    }

    // ---- cloud storages

    data class Connecting(
        /** The kind of storage that is being connected. */
        val working: String? = null,
        val problem: String? = null,
        /** There are words in it already; the user has to enter their password. */
        val pending: CloudAccount? = null,
        /** Counts what was connected. */
        val connected: Int = 0,
    )
    private val clouds = MutableStateFlow(Connecting())
    val cloud: StateFlow<Connecting> get() = clouds

    fun forgetProblem() { clouds.value = clouds.value.copy(problem = null) }
    fun forgetPending() { clouds.value = clouds.value.copy(pending = null, problem = null) }

    private fun run(kind: String, work: suspend () -> CloudSetup.Answer, pending: CloudAccount?) {
        if (clouds.value.working != null) return
        clouds.value = clouds.value.copy(working = kind, problem = null)
        scope.launch {
            clouds.value = try {
                when (withContext(Dispatchers.IO) { work() }) {
                    CloudSetup.Answer.CONNECTED -> Connecting(connected = clouds.value.connected + 1).also { Cloud.changed(); Cloud.tellSetup() }
                    CloudSetup.Answer.NEEDS_PASSWORD -> clouds.value.copy(working = null, pending = pending)
                }
            } catch (e: CloudProblem) {
                clouds.value.copy(working = null, problem = e.code)
            }
        }
    }

    fun connect(account: CloudAccount, password: String = "") = run(account.kind, { Cloud.setup.connect(account, password) }, account)

    fun startAgain(account: CloudAccount) = run(account.kind, { Cloud.setup.startAgain(account); CloudSetup.Answer.CONNECTED }, account)

    fun disconnect(slot: String) {
        val rest = Cloud.setup.disconnect(slot) ?: return
        scope.launch(Dispatchers.IO) { rest() }
    }

    // ---- Google

    private class SignIn(val verifier: String, val state: String)
    private var signIn: SignIn? = null
    private fun random() = Base64.encodeToString(SyncCrypto.random(32), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)

    private val scheme get() = Cloud.googleClient.split('.').reversed().joinToString(".")
    private val redirect get() = "$scheme:/oauth"

    /** Google's own page in the browser; the answer comes back as a link that opens the app. */
    fun signInToGoogle(context: Context) {
        if (Cloud.googleClient.isEmpty()) {
            clouds.value = clouds.value.copy(problem = "client")
            return
        }
        val new = SignIn(random(), random())
        signIn = new
        val challenge = Base64.encodeToString(SyncCrypto.sha256(new.verifier.encodeToByteArray()), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        forgetProblem()
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(GoogleDrive.signIn(Cloud.googleClient, redirect, challenge, new.state)))) }
            .onFailure { clouds.value = clouds.value.copy(problem = "listen") }
    }

    private fun signedIn(answer: Uri) {
        val asked = signIn ?: return
        signIn = null
        val code = answer.getQueryParameter("code")
        if (answer.getQueryParameter("state") != asked.state || code == null) {
            clouds.value = clouds.value.copy(problem = if (answer.getQueryParameter("error") == "access_denied") "denied" else "auth")
            return
        }
        if (clouds.value.working != null) return
        clouds.value = clouds.value.copy(working = "gdrive", problem = null)
        scope.launch {
            try {
                val account = withContext(Dispatchers.IO) { GoogleDrive.signedIn(Cloud.http, Cloud.googleClient, redirect, code, asked.verifier) }
                clouds.value = clouds.value.copy(working = null)
                connect(account)
            } catch (e: CloudProblem) {
                clouds.value = clouds.value.copy(working = null, problem = e.code)
            }
        }
    }

    /** A page that a link asks for. */
    val place = MutableStateFlow<Place?>(null)

    /** A link opened the app: a pairing, a page, or the answer of Google. */
    fun open(uri: Uri) {
        if (uri.scheme == "ayime" && uri.host in places) place.value = places[uri.host]
        else if (Cloud.googleClient.isNotEmpty() && uri.scheme.equals(scheme, true)) signedIn(uri)
        else PairingLink.parse(uri.toString())?.let(::offer)
    }
}
