package com.atlanyuey.ayime.sync

import com.atlanyuey.ayime.engine.AYSettings
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.add

/** What the node needs of the rest. Called where the node lives, but for [find] and [files]. */
interface SyncHome {
    /** Changes the copied texts, or asks about them. */
    fun <T> clips(body: (ClipLog) -> T): T

    /** Takes over texts of another device, and puts the newest on the clipboard. True if one was new. */
    fun take(clips: List<Clip>): Boolean

    val setup: Setup

    /** A device of the group translates with its ChatGPT account. */
    fun setAccount(any: Boolean)

    val files: SnapshotFiles

    /** The dictionary is open. */
    val canMerge: Boolean

    /** Lets librime merge what the others sent and export the own words. */
    suspend fun mergeWords(): Boolean

    /** Where the device with this service name is now. */
    suspend fun find(service: String): InetSocketAddress?

    /** Others can find this device at [port]; 0: no more. */
    fun announce(service: String, port: Int)

    /** Different ways into the local network. */
    val routes: List<() -> Socket> get() = listOf(::Socket)
    fun addresses(): List<String> = LocalNetwork.own()
    fun accepts(socket: Socket): Boolean = (socket.inetAddress.address.takeIf { it.size == 4 })
        ?.let { a -> LocalNetwork.isPrivate(a.fold(0) { n, b -> n shl 8 or (b.toInt() and 0xff) }) } == true
}

/**
 * This device in its group: connected to every other one that can be reached, for as long as it runs.
 * docs/SYNC.md; the counterpart of ios/Shared/Sync/SyncNode.swift. Everything happens on the one thread of
 * [scope], whose jobs must not end each other (SupervisorJob).
 */
class SyncNode(private val store: SyncStore, private val home: SyncHome, private val scope: CoroutineScope) {
    sealed interface Status {
        data object Connecting : Status
        data object Online : Status
        data class Offline(val why: String) : Status
    }

    private val states = MutableStateFlow<Map<String, Status>>(emptyMap())
    val status: StateFlow<Map<String, Status>> get() = states
    var isRunning = false
        private set

    /** Something that is shown changed: a connection, a text, a device. */
    var onChange: () -> Unit = {}

    private var settings = AYSettings.Sync()
    private val links = HashMap<String, Job>()
    private val guests = HashSet<Job>()
    private var listener: ServerSocket? = null
    private var port = 0
    private class Offer(val secret: ByteArray, val until: Long)
    private var offer: Offer? = null
    private val wordsTried = HashMap<String, Long>()
    private var wordsBusy = false
    private var wordsRequested = false

    /** Grows with every change that another device may be waiting for. */
    private val revision = MutableStateFlow(0)
    private fun changed() { revision.value++ }
    private val now get() = System.currentTimeMillis()

    // ---- lifetime

    fun start(settings: AYSettings.Sync) {
        val changed = settings != this.settings
        this.settings = settings
        if (!settings.enabled) return stop()
        if (changed || !isRunning) stopLinks()
        isRunning = true
        connect()
    }

    fun stop() {
        if (!isRunning) return
        isRunning = false
        offer = null
        stopLinks()
        for (guest in guests.toList()) guest.cancel()
        updateListener()
        states.value = emptyMap()
        changed()
        onChange()
    }

    private fun stopLinks() {
        for (link in links.values) link.cancel()
        links.clear()
    }

    /** Devices came or went, or ([again]) the user wants to know now. */
    fun connect(again: Boolean = false) {
        if (!isRunning) return
        val peers = store.group.peers
        if (again) for ((id, state) in states.value) if (state is Status.Offline) links.remove(id)?.cancel()
        for (id in links.keys.toList()) if (peers.none { it.id == id }) {
            links.remove(id)?.cancel()
            states.value -= id
        }
        for (peer in peers) if (peer.id !in links) {
            if (states.value[peer.id] != Status.Online) states.value += peer.id to Status.Connecting
            links[peer.id] = scope.launch { link(peer.id) }
        }
        updateListener()
        changed()
        onChange()
    }

    /** Something was copied or changed here: the others hear of it at once. */
    fun push(clips: Boolean = false, setup: Boolean = false, members: Boolean = false, except: String? = null): List<Job> {
        changed()
        if (!isRunning) return emptyList()
        val peers = store.group.peers.filter { it.id != except && states.value[it.id] !is Status.Offline }   // that one is told when it is back
        return peers.map { peer ->
            scope.launch {
                try {
                    val conn = connect(peer)
                    try {
                        if (members) ping(conn, peer.id)
                        if (clips) exchange(conn, newest = true)
                        if (setup) syncSetup(conn, peer.id, null)
                    } finally {
                        conn.close()
                    }
                } catch (e: Exception) {
                    told(e)
                }
            }
        }
    }

    /** What went wrong, as the user may read it. Anything unexpected (the storage is full, ...) ends one
     *  connection, never the keyboard. */
    private fun told(e: Exception): SyncError = when (e) {
        is CancellationException -> throw e
        is SyncError -> e
        else -> {
            e.printStackTrace()
            SyncError.Words("同步失败（${e.message ?: e.javaClass.simpleName}）")
        }
    }

    private fun set(id: String, state: Status) {
        if (!isRunning || id !in links || states.value[id] == state) return
        states.value += id to state
        onChange()
    }

    // ---- connecting

    private fun places(member: Member): List<SyncConnection.Companion.Place> {
        val known = if (member.p > 0) member.a.map { a -> SyncConnection.Companion.Place { InetSocketAddress(a, member.p) } } else emptyList()
        // Last known addresses first (fast), then the service, which knows where the device is now.
        return if (member.sn.isEmpty()) known else known + SyncConnection.Companion.Place(if (known.isEmpty()) 0 else 250) { home.find(member.sn) }
    }

    private suspend fun connect(peer: Peer, milliseconds: Long = 4000): SyncConnection {
        val key = store.memberKey(peer.member) ?: throw SyncError.NotPaired()
        val state = store.now
        val ticket = state.tickets[peer.id]
        try {
            val conn = SyncConnection.open(SyncConnection.Link(state.deviceId, peer.id, key, member = state.group.me, ticket = ticket), places(peer.member), milliseconds, home.routes)
            if (peer.refused || ticket != null) store.update { it.copy(tickets = it.tickets - peer.id, group = it.group.change(peer.id) { p -> p.copy(refused = false) }) }
            return conn
        } catch (e: SyncError.Rejected) {
            val refused = e.code == "removed"
            if (refused != peer.refused) store.group { it.change(peer.id) { p -> p.copy(refused = refused) } }
            throw e
        }
    }

    /** Pairs with the device that shows [link]; its group and ours become one. Keeps trying for a while: the
     *  Wi-Fi may just be changing. */
    suspend fun pair(link: PairingLink, patience: Long = 20_000): Peer {
        store.identity()
        val state = store.now
        if (link.peerId == state.deviceId) throw SyncError.Words("这是这台设备自己的二维码，请用另一台设备来扫。")
        val key = SyncCrypto.deviceKey(link.secret, link.peerId, state.deviceId)
        val host = Member(link.peerId, link.name, link.kind, a = link.addresses, p = link.port, sn = link.serviceName)
        val deadline = now + patience
        var conn: SyncConnection? = null
        while (conn == null) try {
            conn = SyncConnection.open(SyncConnection.Link(state.deviceId, host.id, key, pairing = true), places(host), 5000, home.routes)
        } catch (e: SyncError.Rejected) {
            throw e
        } catch (e: SyncError) {
            if (e is SyncError.Permission || now + 1000 > deadline) throw e
            delay(1000)
        }
        try {
            val answer = conn.request(buildJsonObject {
                put("op", "pair")
                put("name", state.deviceName)
                put("member", state.group.me.toJson())
                put("members", members())
            })
            val all = Member.list(answer.list("members"))
            val paired = all.firstOrNull { it.id == host.id && it.key.isNotEmpty() } ?: throw SyncError.Words("请先把那台设备上的月影输入法更新到最新版本。")
            val time = now
            return store.update { s ->
                var group = s.group.add(paired, time).hear(all, paired.id)
                if (!group.me.isActive) group = group.copy(me = group.me.copy(joined = maxOf(time, group.me.removed + 1)))
                s.copy(staysOut = false, group = group.change(paired.id) { it.copy(lastSeen = time) }).keep(Introductions.from(answer.obj("intro")), paired.id)
            }.group[paired.id] ?: Peer(paired)
        } finally {
            conn.close()
        }
    }

    private fun members() = JsonArray(store.group.members.map(Member::toJson))

    // ---- towards the others

    private suspend fun link(id: String) {
        var failures = 0
        while (currentCoroutineContext().isActive) {
            val peer = store.group[id]?.takeIf { it.member.isActive } ?: break
            try {
                val conn = connect(peer)
                failures = 0
                try {
                    talk(conn, id)
                } finally {
                    conn.close()
                }
            } catch (any: Exception) {
                currentCoroutineContext().ensureActive()
                val e = told(any)
                failures++
                if (e is SyncError.Rejected && e.code == "unpaired" && peer.lastSeen == 0L && failures < 8) {
                    delay(1000)   // introduced by another device; this one has not heard of it yet
                    continue
                }
                // A connection may end at any time; only when there is no new one, something is wrong.
                if (failures > 1 || states.value[id] != Status.Online) set(id, Status.Offline(e.message.orEmpty()))
            }
            delay(if (failures == 0) 1000 else minOf(2000L shl failures, 60_000))
        }
    }

    private suspend fun talk(conn: SyncConnection, id: String) {
        var info = JsonObject(emptyMap())
        var toldMembers: List<Member>? = null
        var toldSetup: Long? = null
        var theirMembers = 0L
        var theirSetup = 0L
        while (true) {
            currentCoroutineContext().ensureActive()
            if (store.group[id]?.member?.isActive != true) return
            if (toldMembers != store.group.members) {
                info = ping(conn, id)
                val known = toldMembers
                toldMembers = store.group.members
                if (known != null && known != toldMembers) push(members = true, except = id)
                theirMembers = info.time("mv")
                set(id, Status.Online)
                connect()   // it may know others
            }
            if (settings.sharesSetup && toldSetup != setupVersion()) {
                val before = setupVersion()
                theirSetup = syncSetup(conn, id, info)
                toldSetup = setupVersion()
                if (toldSetup != before) changed()
                onChange()
            }
            if (settings.dictionary && info.flag("dictionary") != false) syncWords(conn, id)
            if (!settings.clipboard || info.flag("clipboard") == false) {
                delay(20_000)
                toldMembers = null
                continue
            }
            val started = now
            val answer = exchange(conn, wait = WAIT, members = theirMembers, setup = theirSetup)
            if (answer.time("mv") != theirMembers) toldMembers = null
            if (theirSetup > 0 && answer.time("av") != theirSetup) toldSetup = null
            if (now - started < 1000 && answer.list("items").isEmpty() && answer.list("want").isEmpty()) delay(1000)
        }
    }

    /** Tells who belongs to the group and hears what the other device knows about it. */
    private suspend fun ping(conn: SyncConnection, id: String): JsonObject {
        val answer = conn.request(buildJsonObject {
            put("op", "ping")
            put("members", members())
            if (store.group.peers.any { it.lastSeen == 0L && it.id != id }) put("strange", true)
        })
        store.update { s ->
            s.copy(group = s.group.hear(Member.list(answer.list("members")), id).change(id) { it.copy(lastSeen = now) }).keep(Introductions.from(answer.obj("intro")), id)
        }
        return answer
    }

    /** Exchanges the settings, the AI services and the cloud storages, as far as both devices share them; [info]
     *  is the answer to `ping`, null: whatever it takes. Returns the version there. */
    private suspend fun syncSetup(conn: SyncConnection, id: String, info: JsonObject?): Long {
        val shared = settings.copy(
            ai = settings.ai && info?.flag("ai") != false, settings = settings.settings && info?.flag("sharesSettings") != false,
            dictionary = settings.dictionary && info?.flag("dictionary") != false,
        )
        if (!shared.ai) setAccount(false, id)
        if (!shared.sharesSetup) return 0
        val answer = try {
            conn.request(JsonObject(home.setup.told(shared) + ("op" to JsonPrimitive("ai.sync"))))
        } catch (e: SyncError) {
            if (!shared.ai && (e is SyncError.Server || e is SyncError.Words)) return 0
            throw e
        }
        home.setup.heard(answer, shared)
        if (shared.ai) setAccount(answer.flag("account") ?: false, id)
        return answer.time("av")
    }

    private fun setAccount(account: Boolean, id: String) {
        val state = store.group { g -> g.change(id) { it.copy(account = account) } }
        home.setAccount(state.group.peers.any { it.account })
    }

    /** Both sides tell what they have; each gives what the other lacks. */
    private suspend fun exchange(conn: SyncConnection, newest: Boolean = false, wait: Int = 0, members: Long = 0, setup: Long = 0): JsonObject {
        val time = now
        val items = if (!newest) emptyList() else home.clips { log -> log.items.firstOrNull()?.let { log.give(listOf(it.id), time) }.orEmpty() }
        val answer = conn.request(known(time, items) { o ->
            JsonObject(o + mapOf("wait" to JsonPrimitive(wait), "mv" to JsonPrimitive(members), "av" to JsonPrimitive(setup)))
        }, wait + 15)
        take(answer)
        val want = answer.texts("want")
        if (want.isNotEmpty()) {
            val given = home.clips { it.give(want, time) }
            if (given.isNotEmpty()) take(conn.request(known(time, given) { it }, 30))
        }
        return answer
    }

    private fun known(time: Long, items: List<Clip>, more: (JsonObject) -> JsonObject): JsonObject = home.clips { log ->
        more(buildJsonObject {
            put("op", "clip.sync")
            put("have", timesJson(log.have(time)))
            put("seen", timesJson(log.seen(time)))
            if (items.isNotEmpty()) put("items", json(items))
        })
    }

    private fun json(clips: List<Clip>) = buildJsonArray {
        for (c in clips) add(buildJsonObject {
            put("text", c.text)
            put("time", c.time)
            put("from", c.from)
        })
    }

    private fun take(o: JsonObject) {
        val clips = o.list("items").mapNotNull { e ->
            val item = e as? JsonObject ?: return@mapNotNull null
            val text = item.text("text")?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val from = item.text("from")?.takeIf(Member::isValidId) ?: return@mapNotNull null
            Clip(SyncCrypto.clipId(text), text, item.time("time"), from)
        }
        if (clips.isEmpty() || !home.take(clips)) return
        changed()
        onChange()
    }

    // ---- words

    /** At the next occasion, which is now if a device is connected. */
    fun requestWords() {
        wordsRequested = true
        wordsTried.clear()
        stopLinks()   // they may be waiting for something to be copied
        connect()
    }

    private suspend fun syncWords(conn: SyncConnection, id: String) {
        val last = if (wordsRequested) 0 else store.group[id]?.lastDict ?: 0
        if (!home.canMerge || wordsBusy || now - last <= WORDS_INTERVAL || now - (wordsTried[id] ?: 0) <= if (wordsRequested) 20_000 else WORDS_RETRY) return
        wordsBusy = true
        wordsTried[id] = now
        try {
            // 1. The other side merges what we sent last time and gives its words.
            val answer = conn.request(buildJsonObject { put("op", "dict.get") }, 100)
            val installation = answer.text("installation") ?: throw SyncError.Protocol()
            val theirs = withContext(Dispatchers.IO) {
                val files = files(answer)
                home.files.store(files, installation)
                files.sumOf { it.wordCount }
            }
            // 2. Merge them here; librime exports our own words, too.
            if (!merge()) throw SyncError.Server("merge")
            // 3. Send ours back.
            val (mine, files) = withContext(Dispatchers.IO) { home.files.installationId() to home.files.own() }
            if (mine == null) throw SyncError.Server("engine")
            if (files.isNotEmpty()) conn.request(withContext(Dispatchers.Default) { words(files, "installation" to mine, "op" to "dict.put") }, 60)
            wordsRequested = false
            val count = withContext(Dispatchers.Default) { files.sumOf { it.wordCount } }
            store.update { s -> s.copy(wordsError = null, ownWords = count, group = s.group.change(id) { it.copy(lastDict = now, words = theirs) }) }
            onChange()
        } catch (any: Exception) {
            val e = told(any)
            store.update { it.copy(wordsError = e.message) }
            if (e !is SyncError.Server && e !is SyncError.Words) throw e   // a clear answer: everything else goes on
        } finally {
            wordsBusy = false
        }
    }

    private val merging = Mutex()
    private suspend fun merge(): Boolean = merging.withLock { home.mergeWords() }

    private fun files(o: JsonObject): List<DictFile> = o.list("files").mapNotNull { e ->
        val f = e as? JsonObject ?: return@mapNotNull null
        DictFile(f.text("name") ?: return@mapNotNull null, SyncCrypto.unbase64(f.text("data")) ?: return@mapNotNull null)
    }

    private fun words(files: List<DictFile>, vararg more: Pair<String, String>): JsonObject = buildJsonObject {
        for ((name, value) in more) put(name, value)
        put("files", buildJsonArray {
            for (f in files) add(buildJsonObject {
                put("name", f.name)
                put("data", SyncCrypto.base64(f.data))
            })
        })
    }

    // ---- for the others

    /** A computer waits for phones all the time. Phones and tablets only have to find each other. */
    private fun updateListener() {
        val wanted = isRunning && (offer != null || store.group.peers.any { !it.member.isComputer })
        if (wanted == (listener != null)) return
        if (!wanted) {
            runCatching { listener?.close() }
            listener = null
            port = 0
            return home.announce("", 0)
        }
        val socket = runCatching { ServerSocket(0) }.getOrNull() ?: return
        listener = socket
        port = socket.localPort
        home.announce(store.me, port)
        Thread({
            while (true) {
                val guest = runCatching { socket.accept() }.getOrNull() ?: break
                scope.launch {
                    if (listener !== socket || guests.size >= 16 || !home.accepts(guest)) runCatching { guest.close() } else serve(guest)
                }
            }
        }, "sync-listen").apply { isDaemon = true }.start()
    }

    private fun serve(socket: Socket) {
        val job = scope.launch {
            try {
                val (conn, hello) = SyncConnection.accept(socket, store.me, ::key)
                try {
                    while (true) conn.answer(answer(conn.nextRequest(), hello) ?: break)
                } finally {
                    conn.close()
                }
            } catch (e: Exception) {
                told(e)
            } finally {
                runCatching { socket.close() }
            }
        }
        guests += job
        job.invokeOnCompletion { scope.launch { guests -= job } }
    }

    private fun key(hello: SyncConnection.Hello): ByteArray {
        if (hello.pair) {
            val offer = offer?.takeIf { it.until > now } ?: throw SyncError.Rejected("no-pairing")
            return SyncCrypto.deviceKey(offer.secret, store.me, hello.id)
        }
        if (!hello.isMember) throw SyncError.Rejected("unpaired")
        val ticket = hello.ticket
        val stranger = hello.member?.takeIf { it.id == hello.id && it.key.isNotEmpty() }
        if (ticket != null && stranger != null && store.group[hello.id]?.member?.isActive != true) {
            val voucher = store.group[ticket.by]?.member?.takeIf { it.isActive }
            val shared = voucher?.let(store::memberKey)
            if (shared != null && SyncCrypto.isIntroduction(ticket.mac, stranger, ticket.joined, shared)) {
                store.group { it.admit(stranger, ticket.joined) }
                if (store.group[hello.id]?.member?.isActive == true) {
                    connect()
                    push(members = true, except = hello.id)
                }
            }
        }
        val member = store.group[hello.id]?.member ?: throw SyncError.Rejected("unpaired")
        if (!member.isActive) throw SyncError.Rejected("removed")
        return store.memberKey(member) ?: throw SyncError.Rejected("unpaired")
    }

    /** For a new device: what it can show to the members that have never heard of it. */
    private fun introductions(id: String): JsonObject? {
        val newcomer = store.group[id]?.member?.takeIf { it.isActive && it.key.isNotEmpty() } ?: return null
        val macs = HashMap<String, ByteArray>()
        for (peer in store.group.peers) if (peer.id != id) store.memberKey(peer.member)?.let { macs[peer.id] = SyncCrypto.introduction(newcomer, newcomer.joined, it) }
        return if (macs.isEmpty()) null else Introductions(newcomer.joined, macs).toJson()
    }

    private fun error(code: String, message: String? = null) = buildJsonObject {
        put("ok", false)
        put("error", code)
        if (message != null) put("message", message)
    }

    private suspend fun answer(o: JsonObject, hello: SyncConnection.Hello): JsonObject? {
        val op = o.text("op")
        if (hello.pair) return if (op == "pair") pair(o, hello.id) else null
        if (store.group[hello.id]?.member?.isActive != true) return null   // removed while connected
        return when (op) {
            "ping" -> {
                val before = store.group.members
                store.group { g -> g.hear(Member.list(o.list("members")), hello.id).change(hello.id) { it.copy(lastSeen = now) } }
                connect()
                if (store.group.members != before) push(members = true, except = hello.id)
                buildJsonObject {
                    put("ok", true)
                    put("name", store.now.deviceName)
                    put("clipboard", settings.clipboard)
                    put("dictionary", settings.dictionary)
                    put("ai", settings.ai)
                    put("sharesSettings", settings.settings)
                    put("members", members())
                    put("mv", membersVersion())
                    if (o.flag("strange") == true) introductions(hello.id)?.let { put("intro", it) }
                }
            }
            "clip.sync" -> if (settings.clipboard) clips(o) else error("disabled")
            "dict.get" -> {
                if (!settings.dictionary) return error("disabled")
                val id = home.files.installationId() ?: return error("engine")
                if (home.canMerge && !withContext(Dispatchers.IO) { home.files.hasExport }) merge()   // the first time anybody asks
                withContext(Dispatchers.IO) { JsonObject(words(home.files.own(), "installation" to id) + ("ok" to JsonPrimitive(true))) }
            }
            "dict.put" -> {
                if (!settings.dictionary) return error("disabled")
                val count = try {
                    withContext(Dispatchers.IO) { files(o).also { home.files.store(it, o.text("installation").orEmpty()) }.sumOf { it.wordCount } }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    return error("bad-request")
                }
                store.group { g -> g.change(hello.id) { it.copy(words = count) } }
                onChange()
                if (home.canMerge && withContext(Dispatchers.IO) { home.files.others() }.isNotEmpty()) scope.launch {
                    try {
                        if (merge()) onChange()   // otherwise with the next exchange of our own
                    } catch (e: Exception) {
                        told(e)
                    }
                }
                buildJsonObject { put("ok", true) }
            }
            "ai.sync" -> {
                if (!settings.sharesSetup) return error("disabled")
                val before = setupVersion()
                home.setup.heard(o, settings)
                val after = setupVersion()
                if (after != before) {
                    changed()
                    onChange()
                }
                JsonObject(home.setup.told(settings) + mapOf("ok" to JsonPrimitive(true), "account" to JsonPrimitive(false), "av" to JsonPrimitive(after)))
            }
            else -> error("unknown-op")
        }
    }

    private suspend fun clips(o: JsonObject): JsonObject {
        take(o)
        val have = o.times("have")
        val known = o.times("seen") + have
        val until = now + ((o.number("wait") ?: 0.0).coerceIn(0.0, 60.0) * 1000).toLong()
        while (true) {
            val at = revision.value
            val news = home.clips { it.news(known, now) }
            val want = home.clips { it.wanted(have) }
            val mv = membersVersion()
            val av = setupVersion()
            val waits = news.isEmpty() && want.isEmpty() && (o.time("mv") == 0L || o.time("mv") == mv) && (o.time("av") == 0L || o.time("av") == av)
            if (!waits || now >= until || !isRunning || !settings.clipboard) return buildJsonObject {
                put("ok", true)
                put("items", json(news))
                put("want", JsonArray(want.map(::JsonPrimitive)))
                put("mv", mv)
                put("av", av)
            }
            while (revision.value == at && now < until) delay(150)
        }
    }

    // ---- a QR code on this device

    /** The code for another device; it is good for five minutes and for one of them, then there is a new one. */
    fun offerPairing(): String? {
        if (!isRunning) return null
        store.identity()
        val offer = offer?.takeIf { it.until > now + 1000 } ?: Offer(SyncCrypto.random(32), now + 300_000).also { offer = it }
        updateListener()
        if (port == 0) return null
        return PairingLink.url(store.me, store.now.deviceName, store.group.me.kind, home.addresses(), port, offer.secret)
    }

    val offerEnds: Long get() = offer?.until ?: 0

    fun endPairing() {
        offer = null
        joined.value = emptyList()
        updateListener()
    }

    /** The devices that came in with the codes shown here. */
    val joined = MutableStateFlow<List<String>>(emptyList())

    private fun pair(o: JsonObject, id: String): JsonObject {
        if (offer?.let { it.until > now } != true) return error("no-pairing")
        val member = Member.from(o["member"])?.takeIf { it.id == id && it.key.isNotEmpty() }
            ?: return error("old", "请先把那台设备上的月影输入法更新到最新版本。")
        offer = null
        val time = now
        store.update { s ->
            val new = member.copy(joined = 0, name = member.name.ifEmpty { cut(o.text("name").orEmpty(), 160) })
            var group = s.group.add(new, time).hear(Member.list(o.list("members")), id)
            if (!group.me.isActive) group = group.copy(me = group.me.copy(joined = maxOf(time, group.me.removed + 1)))
            s.copy(staysOut = false, group = group.change(id) { it.copy(lastSeen = time) })
        }
        joined.value = joined.value - id + id
        connect()
        push(members = true, except = id)
        return buildJsonObject {
            put("ok", true)
            put("name", store.now.deviceName)
            put("port", port)
            put("serviceName", store.me)
            put("members", members())
            introductions(id)?.let { put("intro", it) }
        }
    }

    // ---- the group

    fun remove(id: String) {
        store.group { it.remove(id, now) }
        connect()
        push(members = true)
    }

    fun rename(id: String, name: String) {
        store.rename(id, name)
        connect()
        push(members = true)
    }

    /** This device leaves: whoever can be reached is told, and tells the others. */
    suspend fun leave() {
        store.group { it.copy(me = it.me.copy(removed = maxOf(now, it.me.joined + 1))) }
        val told = store.group.peers.map { peer ->
            scope.launch {
                try {
                    val conn = connect(peer, 2000)
                    try {
                        conn.request(buildJsonObject { put("op", "ping"); put("members", members()) }, 3)
                    } finally {
                        conn.close()
                    }
                } catch (_: SyncError) {
                }
            }
        }
        told.forEach { it.join() }
        stopLinks()
        states.value = emptyMap()
        store.leave()
        home.setAccount(false)
        connect()
    }

    /** A computer translates: with its ChatGPT account, or with a model that runs on it. */
    suspend fun translate(text: String, service: String, target: String, needsAccount: Boolean): String {
        var failure: SyncError = SyncError.NotPaired()
        for (peer in store.group.peers.filter { if (needsAccount) it.account else it.member.isComputer }.sortedByDescending { it.lastSeen }) try {
            val conn = connect(peer)
            try {
                val answer = conn.request(buildJsonObject {
                    put("op", "ai.translate")
                    put("text", text)
                    put("service", service)
                    put("target", target)
                }, 60)
                return answer.text("text")?.takeIf { it.isNotEmpty() } ?: throw SyncError.Words("电脑没有给出译文")
            } finally {
                conn.close()
            }
        } catch (e: SyncError) {
            failure = e
        }
        throw failure
    }

    // ---- versions: short numbers that change with the content, for a device that asks whether there is something new

    private fun fingerprint(text: String): Long = SyncCrypto.sha256(text.encodeToByteArray()).take(6).fold(0L) { n, b -> n shl 8 or (b.toLong() and 0xff) } or 1

    private var membersSeen: Pair<List<Member>, Long>? = null
    private fun membersVersion(): Long {
        val members = store.group.members
        membersSeen?.let { if (it.first == members) return it.second }
        return fingerprint(members().toString()).also { membersSeen = members to it }
    }

    private fun setupVersion(): Long = fingerprint(home.setup.told(settings).toString())

    private companion object {
        const val WAIT = 25
        const val WORDS_INTERVAL = 30 * 60_000L
        const val WORDS_RETRY = 5 * 60_000L
    }
}

private val AYSettings.Sync.sharesSetup: Boolean get() = ai || dictionary || settings
