package com.atlanyuey.ayime.keyboard

import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.sync.Clip
import com.atlanyuey.ayime.sync.Clips
import com.atlanyuey.ayime.sync.Sync
import com.atlanyuey.ayime.sync.SyncNode
import kotlinx.coroutines.Job
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The group of devices as seen from the keyboard: what was copied anywhere, and an offer for a text copied
 *  elsewhere a moment ago. The counterpart of ios/Keyboard/KeyboardSync.swift. */
object KeyboardSync {
    private lateinit var scope: CoroutineScope
    private val settings: AYSettings.Sync get() = Settings.now.sync
    private var isVisible = false
    private var hidden: String? = null
    private var watch: Job? = null

    /** Text copied on another device within the last few minutes. */
    var suggestion: Clip? = null
        private set
    var onChange: () -> Unit = {}

    fun init(scope: CoroutineScope) {
        this.scope = scope
        scope.launch { Sync.changes.collect { changed() } }
        // Android tells the keyboard in use of every copy, also while it is hidden.
        Clips.onCopied = { look() }
    }

    /** There are other devices, and copied texts go to them. */
    val isSharing: Boolean get() = settings.enabled && settings.clipboard && !Sync.store.group.isEmpty

    /** Texts copied here go there by themselves. */
    private val sendsCopies: Boolean get() = isSharing && settings.sendCopies

    // ---- lifetime

    fun appeared() {
        isVisible = true
        hidden = null
        look()
        Sync.need(Sync.Need.KEYBOARD, true)
        changed()
        watch?.cancel()
        watch = scope.launch {
            while (true) {
                delay(5000)
                if (suggestion != null) changed()   // it is not offered for ever
            }
        }
    }

    fun disappeared() {
        isVisible = false
        watch?.cancel()
        suggestion = null
        Sync.need(Sync.Need.KEYBOARD, false)
    }

    private fun look() {
        if (!sendsCopies) return
        Clips.look(Sync.store.me, share = true) { look ->
            if (look != Clips.Look.COPIED) return@look
            Sync.node.push(clips = true)
            changed()
        }
    }

    // ---- clipboard

    val clips: List<Clip> get() = Clips.flow.value

    /** Where a text was copied, for the list; null: here. */
    fun origin(clip: Clip): String? =
        if (clip.from.isEmpty() || clip.from == Sync.store.me) null else Sync.store.group.label(clip.from) ?: "其他设备"

    /** The user wants the clipboard in the list, and with the others if there are any. */
    fun readClipboard(then: (Clips.Look) -> Unit) = Clips.look(Sync.store.me, share = isSharing, again = true) { look ->
        if (look == Clips.Look.COPIED) Sync.node.push(clips = true)
        then(look)
    }

    /** Copies with the keyboard. From a password field the text stays out of the list. */
    fun copy(text: String, secret: Boolean) {
        if (secret) return Clips.copySecretly(text)
        Clips.copy(text, Sync.store.me, share = sendsCopies)
        if (sendsCopies) Sync.node.push(clips = true)
    }

    fun remove(clip: Clip) = Clips.update { it.remove(clip.id) }
    fun clear() = Clips.update { it.clear() }

    /** One line on the connections, for the list; null: there are no other devices. */
    val summary: String?
        get() {
            if (!isSharing) return null
            val group = Sync.store.group
            val status = Sync.node.status.value
            val online = group.peers.filter { status[it.id] == SyncNode.Status.Online }.mapNotNull { group.labels[it.id] }
            val alone = group.peers.singleOrNull()
            val why = (alone?.let { status[it.id] } as? SyncNode.Status.Offline)?.why
            return when {
                online.isNotEmpty() -> "已连接 " + if (online.size <= 2) online.joinToString("、") else "${online.size} 台设备"
                group.peers.any { status[it.id] == SyncNode.Status.Connecting } -> "正在连接其他设备…"
                why != null -> "${alone.member.shown}：$why"
                else -> "其他设备都不在线"
            }
        }

    fun reconnect() = Sync.node.connect(again = true)

    // ---- offer

    /** The text of the offer. It is on the clipboard, too: the user may want it again. */
    fun useSuggestion(): String? {
        val clip = suggestion ?: return null
        dismissSuggestion()
        return clip.text
    }

    fun dismissSuggestion() {
        if (suggestion == null) return
        Clips.update { it.endOffer() }
        suggestion = null
        onChange()
    }

    /** Typing goes on; the offer comes back with the next text or the next time. */
    fun hideSuggestion() {
        hidden = (suggestion ?: return).id
        suggestion = null
        onChange()
    }

    private fun changed() {
        if (!isVisible) return
        val next = if (isSharing) Clips.update { it.offer(Sync.store.me, Clips.now) } else null
        if (next?.id != hidden) hidden = null
        suggestion = if (hidden == null) next else null
        onChange()
    }
}
