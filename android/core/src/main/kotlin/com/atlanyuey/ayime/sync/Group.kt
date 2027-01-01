package com.atlanyuey.ayime.sync

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.add

// The devices that belong together (docs/SYNC.md). Every device keeps the list and merges what it
// hears from the others; the order in which it hears them does not matter. The same rules as
// ios/Shared/Sync/Group.swift and windows/server/Group.h. Nothing here changes in place.

/** All times are milliseconds since 1970. */
data class Member(
    val id: String,
    val name: String = "",
    /** pc | phone | pad */
    val kind: String = "phone",
    /** P-256 public key: base64 of 04‖X‖Y. */
    val key: String = "",
    /** Addresses where it listens; phones only listen while somebody uses them. */
    val a: List<String> = emptyList(),
    val p: Int = 0,
    /** DNS-SD service name. */
    val sn: String = "",
    val joined: Long = 0,
    val removed: Long = 0,
    /** When it last changed name, kind or address. */
    val updated: Long = 0,
    /** The name a person gave it, on any device; empty: [name]. */
    val given: String = "",
    val named: Long = 0,
) {
    val shown: String
        get() = given.ifEmpty { name.ifEmpty { if (kind == "pc") "电脑" else if (kind == "pad") "平板" else "手机" } }
    val isActive: Boolean get() = joined > removed
    val isComputer: Boolean get() = kind == "pc"

    /** What another member vouches for ([SyncCrypto.introduction]). */
    fun introduced(joined: Long): ByteArray = "AY-IME intro v1|$id|$key|$joined".toByteArray()

    /** Whoever gave a name last is right, whichever device it was on. */
    fun mergeName(heard: Member): Member = if (heard.named > named) copy(given = heard.given, named = heard.named) else this

    /** What another device says about this one. A removed device stays out until somebody pairs with it
     *  again: it cannot do that itself, so its word on when it joined does not count. */
    fun merge(heard: Member, fromItself: Boolean): Member {
        var m = this
        if (heard.joined > joined && !(fromItself && joined > 0)) {
            m = m.copy(joined = heard.joined, key = heard.key.ifEmpty { key })
        } else if (key.isEmpty()) {
            m = m.copy(key = heard.key)
        }
        m = m.copy(removed = maxOf(removed, heard.removed))
        if (heard.updated > updated) m = m.copy(name = heard.name, kind = heard.kind, a = heard.a, p = heard.p, sn = heard.sn, updated = heard.updated)
        return m.mergeName(heard)
    }

    fun toJson(): JsonObject = buildJsonObject {
        put("id", id)
        put("name", name)
        put("kind", kind)
        put("key", key)
        putJsonArray("a") { a.forEach { add(it) } }
        put("p", p)
        put("sn", sn)
        put("joined", joined)
        put("removed", removed)
        put("updated", updated)
        put("given", given)
        put("named", named)
    }

    companion object {
        fun isValidId(s: String): Boolean =
            s.length in 1..64 && s.all { it in '0'..'9' || it in 'A'..'Z' || it in 'a'..'z' || it == '-' || it == '_' }

        fun from(e: JsonElement?): Member? {
            val o = e as? JsonObject ?: return null
            val id = o.text("id")?.takeIf(::isValidId) ?: return null
            return Member(
                id = id,
                name = cut(o.text("name").orEmpty(), 160),
                kind = o.text("kind")?.takeIf { it == "phone" || it == "pad" } ?: "pc",
                key = o.text("key")?.takeIf { it.length == 88 && it.endsWith("=") }.orEmpty(),
                a = o.texts("a").filter(LocalNetwork::isIPv4).take(8),
                p = o.number("p")?.toInt()?.takeIf { it in 0..65535 } ?: 0,
                sn = cut(o.text("sn").orEmpty(), 63),
                joined = o.time("joined"),
                removed = o.time("removed"),
                updated = o.time("updated"),
                given = cut(o.text("given").orEmpty(), 160),
                named = o.time("named"),
            )
        }

        fun list(all: List<JsonElement>): List<Member> = all.mapNotNull(::from)
    }
}

/** Another device, and what this one has done with it. */
data class Peer(
    val member: Member,
    val lastSeen: Long = 0,
    val lastDict: Long = 0,
    /** Personal words it had at that time. */
    val words: Int? = null,
    /** Signed in to ChatGPT; translates for the others. */
    val account: Boolean = false,
    /** It says that this device was removed. */
    val refused: Boolean = false,
) {
    val id: String get() = member.id

    fun toJson(): JsonObject = buildJsonObject {
        put("member", member.toJson())
        put("lastSeen", lastSeen)
        put("lastDict", lastDict)
        words?.let { put("words", it) }
        put("account", account)
        put("refused", refused)
    }

    companion object {
        fun from(e: JsonElement): Peer? {
            val o = e as? JsonObject ?: return null
            return Peer(
                Member.from(o["member"]) ?: return null, o.time("lastSeen"), o.time("lastDict"),
                o.number("words")?.toInt(), o.flag("account") ?: false, o.flag("refused") ?: false,
            )
        }
    }
}

data class DeviceGroup(
    val me: Member,
    /** Also those that were removed: the others have to hear of it. */
    val all: List<Peer> = emptyList(),
) {
    val peers: List<Peer> get() = all.filter { it.member.isActive }
    val isEmpty: Boolean get() = all.none { it.member.isActive }

    /** What the others are told. */
    val members: List<Member> get() = listOf(me) + all.map { it.member }.filter { it.key.isNotEmpty() || !it.isActive }

    operator fun get(id: String): Peer? = all.firstOrNull { it.id == id }

    /** The names to show, by id. Of devices with the same name, the one that joined second gets a 2,
     *  and so on; every device comes to the same result. */
    val labels: Map<String, String> by lazy {
        val members = (listOf(me) + peers.map { it.member }).sortedWith(compareBy({ it.joined }, { it.id }))
        val used = members.map { it.shown }.toSet()
        val count = HashMap<String, Int>()
        members.associate { member ->
            val name = member.shown
            var n = (count[name] ?: 0) + 1
            while (n > 1 && "$name $n" in used) n++
            count[name] = n
            member.id to if (n > 1) "$name $n" else name
        }
    }

    fun label(id: String): String? = labels[id] ?: this[id]?.member?.shown

    fun change(id: String, body: (Peer) -> Peer): DeviceGroup = copy(all = all.map { if (it.id == id) body(it) else it })

    /** [name] empty: its own one again. */
    fun rename(id: String, name: String, now: Long): DeviceGroup {
        fun renamed(m: Member) = if (m.given == name) m else m.copy(given = name, named = maxOf(now, m.named + 1))
        return if (id == me.id) copy(me = renamed(me)) else change(id) { it.copy(member = renamed(it.member)) }
    }

    /** Takes over what [sender] says. */
    fun hear(members: List<Member>, sender: String): DeviceGroup {
        var me = me
        val all = all.toMutableList()
        for (heard in members) {
            if (heard.id == me.id) {
                me = me.copy(joined = maxOf(me.joined, heard.joined), removed = maxOf(me.removed, heard.removed)).mergeName(heard)
                continue
            }
            val i = all.indexOfFirst { it.id == heard.id }
            if (i >= 0) {
                all[i] = all[i].copy(member = all[i].member.merge(heard, heard.id == sender))
            } else if (all.size < LIMIT && (heard.key.isNotEmpty() || !heard.isActive)) {
                all += Peer(heard)
            }
        }
        return DeviceGroup(me, all)
    }

    /** Another member vouches for a device that wants to connect: it joined at [joined]. */
    fun admit(member: Member, joined: Long): DeviceGroup = hear(listOf(member.copy(joined = joined, removed = 0)), "")

    /** Paired with it just now, by QR code. */
    fun add(member: Member, now: Long): DeviceGroup {
        val old = this[member.id]?.member
        var m = member.copy(
            joined = maxOf(now, (old?.removed ?: 0) + 1, member.joined), removed = 0, key = member.key.ifEmpty { old?.key.orEmpty() },
        )
        if (old != null) m = m.mergeName(old)
        return copy(all = all.filter { it.id != member.id } + Peer(m))
    }

    fun remove(id: String, now: Long): DeviceGroup =
        change(id) { it.copy(member = it.member.copy(removed = maxOf(now, it.member.joined + 1)), account = false) }

    fun toJson(): JsonObject = buildJsonObject {
        put("me", me.toJson())
        put("all", JsonArray(all.map(Peer::toJson)))
    }

    companion object {
        const val LIMIT = 64

        fun from(o: JsonObject): DeviceGroup? = Member.from(o["me"])?.let { DeviceGroup(it, o.list("all").mapNotNull(Peer::from)) }
    }
}

/** `{"id": time}` for a request. */
fun timesJson(times: Map<String, Long>): JsonObject = JsonObject(times.mapValues { JsonPrimitive(it.value) })
