package com.atlanyuey.ayime.sync

import com.atlanyuey.ayime.engine.writeWhole
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** What a device gives a new one, so that the rest of the group lets it in: for every member a proof that
 *  only the two could have made. */
class Introductions(val joined: Long, val macs: Map<String, ByteArray>) {
    fun toJson(): JsonObject = buildJsonObject {
        put("joined", joined)
        put("macs", buildJsonObject { for ((id, mac) in macs) put(id, SyncCrypto.base64(mac)) })
    }

    companion object {
        fun from(o: JsonObject?): Introductions? = o?.obj("macs")?.let { macs ->
            Introductions(o.time("joined"), macs.keys.mapNotNull { id -> SyncCrypto.unbase64(macs.text(id))?.takeIf { it.size == 32 }?.let { id to it } }.toMap())
        }
    }
}

/** sync.json */
data class SyncState(
    val deviceId: String,
    val group: DeviceGroup,
    /** Introductions to members that have not met this device yet, by their id. */
    val tickets: Map<String, Ticket> = emptyMap(),
    /** Left the group: a common cloud storage does not bring this device back. */
    val staysOut: Boolean = false,
    /** Personal words at the last merge. */
    val ownWords: Int? = null,
    val wordsError: String? = null,
) {
    val deviceName: String get() = group.me.shown

    /** Keeps what a member gave this device for those who have never heard of it. */
    fun keep(intro: Introductions?, from: String): SyncState {
        if (intro == null) return this
        val new = intro.macs.filterKeys { group[it]?.lastSeen == 0L }.mapValues { Ticket(from, intro.joined, it.value) }
        return if (new.isEmpty()) this else copy(tickets = tickets + new)
    }

    fun toJson(): JsonObject = buildJsonObject {
        put("deviceID", deviceId)
        put("group", group.toJson())
        put("tickets", JsonObject(tickets.mapValues { it.value.toJson() }))
        put("staysOut", staysOut)
        ownWords?.let { put("ownWords", it) }
        wordsError?.let { put("wordsError", it) }
    }

    companion object {
        /** A new device for everybody else. */
        fun fresh(old: Member? = null): SyncState {
            val id = UUID.randomUUID().toString()
            val me = Member(id)
            return SyncState(id, DeviceGroup(if (old == null) me else me.mergeName(old)))
        }

        fun from(o: JsonObject): SyncState? {
            val id = o.text("deviceID")?.takeIf(Member::isValidId) ?: return null
            return SyncState(
                id, o.obj("group")?.let(DeviceGroup::from)?.takeIf { it.me.id == id } ?: DeviceGroup(Member(id)),
                o.obj("tickets").orEmpty().mapNotNull { (to, t) -> Ticket.from(t as? JsonObject)?.let { to to it } }.toMap(),
                o.flag("staysOut") ?: false, o.number("ownWords")?.toInt(), o.text("wordsError"),
            )
        }
    }
}

/** Where the private key of this device lies. */
interface KeyPlace {
    fun read(): ByteArray?
    fun write(data: ByteArray)
    fun delete()
}

/** Who this device is, and the group it belongs to. [name] and [kind]: what it calls itself. */
class SyncStore(private val file: File, private val keys: KeyPlace, private val name: String, private val kind: String) {
    private val queue = Executors.newSingleThreadExecutor { Thread(it, "sync-store").apply { isDaemon = true } }
    private val state = MutableStateFlow(load())
    val flow: StateFlow<SyncState> = state.asStateFlow()
    val now: SyncState get() = state.value
    val me: String get() = now.deviceId
    val group: DeviceGroup get() = now.group
    private var identity: ByteArray? = null

    private fun load(): SyncState = runCatching { parseObject(file.readBytes())?.let(SyncState::from) }.getOrNull() ?: SyncState.fresh().also(::write)

    private fun write(state: SyncState) = queue.execute { runCatching { file.writeWhole(state.toJson().toString().encodeToByteArray()) } }

    @Synchronized
    fun update(change: (SyncState) -> SyncState): SyncState {
        val new = describe(change(now))
        if (new != now) {
            write(new)
            state.value = new
        }
        return new
    }

    fun group(change: (DeviceGroup) -> DeviceGroup): SyncState = update { it.copy(group = change(it.group)) }

    /** What the others are told about this device. No address: the network knows where it is. */
    private fun describe(s: SyncState): SyncState {
        val me = s.group.me
        val called = me.given.ifEmpty { name }
        if (me.name == called && me.kind == kind && me.sn == s.deviceId) return s
        val updated = maxOf(System.currentTimeMillis(), me.updated + 1)
        return s.copy(group = s.group.copy(me = me.copy(name = called, kind = kind, sn = s.deviceId, updated = updated)))
    }

    /** The private key, made when it is first needed. */
    @Synchronized
    fun identity(): ByteArray {
        identity?.let { return it }
        val stored = keys.read()?.let { data ->
            val point = data.copyOfRange(data.size - POINT, data.size)
            data.copyOf(data.size - POINT) to SyncCrypto.base64(point)
        }
        val (key, public) = stored ?: SyncCrypto.newIdentity().let { new ->
            // A backup restored on another phone brings the file but not the key: that is another device.
            if (group.me.key.isNotEmpty()) update { SyncState.fresh(it.group.me) }
            keys.write(new.stored + SyncCrypto.unbase64(new.publicKey)!!)
            new.stored to new.publicKey
        }
        group { it.copy(me = it.me.copy(key = public)) }
        identity = key
        return key
    }

    fun memberKey(peer: Member): ByteArray? = if (peer.key.isEmpty()) null else SyncCrypto.memberKey(identity(), me, peer)

    /** Any device of the group, this one too. An empty name: its own one again. */
    fun rename(id: String, name: String) {
        group { it.rename(id, cut(name.trim(), 120), System.currentTimeMillis()) }
    }

    /** This device leaves the group: new id, new key. */
    @Synchronized
    fun leave() {
        keys.delete()
        identity = null
        update { SyncState.fresh(it.group.me).copy(staysOut = true) }
    }

    // ---- the group and the cloud

    /** Who has the sync password belongs to the same person: devices with a common storage are one group,
     *  without a QR code. null: this one left, and stays out until somebody asks it in. */
    fun cloudMembers(): List<Member>? {
        if (now.staysOut) return null
        identity()
        val me = group.me
        if (me.joined != 0L || me.removed != 0L) return group.members
        return group { it.copy(me = it.me.copy(joined = System.currentTimeMillis())) }.group.members
    }

    fun hearFromCloud(members: List<Member>) {
        update { if (it.staysOut) it else it.copy(group = it.group.hear(members, "")) }
    }

    private companion object {
        /** 04‖X‖Y */
        const val POINT = 65
    }
}
