package com.atlanyuey.ayime.sync

import kotlin.math.abs
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.put

// The settings that devices share: every single one with the time when somebody changed it, so that
// the last change counts and two devices can change different ones at the same time. docs/SYNC.md;
// the same rules as ios/Shared/Sync/SettingsLog.swift and windows/server/SettingsLog.h.

private enum class Shape { FLAG, NUMBER, TEXT, LIST, OTHER }

private fun shape(v: JsonElement): Shape = when {
    v is JsonArray -> if (v.all { it is JsonPrimitive && it.isString }) Shape.LIST else Shape.OTHER
    v !is JsonPrimitive -> Shape.OTHER
    v.isString -> Shape.TEXT
    v.booleanOrNull != null -> Shape.FLAG
    v.doubleOrNull != null -> Shape.NUMBER
    else -> Shape.OTHER
}

/** Numbers are written differently by the platforms. */
private fun isSame(a: JsonElement, b: JsonElement): Boolean =
    if (shape(a) == Shape.NUMBER && shape(b) == Shape.NUMBER) abs((a as JsonPrimitive).content.toDouble() - (b as JsonPrimitive).content.toDouble()) < 1e-6
    else a == b

private fun isReasonable(v: JsonElement): Boolean = when (shape(v)) {
    Shape.FLAG -> true
    Shape.NUMBER -> (v as JsonPrimitive).content.toDouble().isFinite()
    Shape.TEXT -> (v as JsonPrimitive).content.toByteArray().size <= 256
    Shape.LIST -> (v as JsonArray).size <= 16 && v.all { (it as JsonPrimitive).content.toByteArray().size <= 64 }
    Shape.OTHER -> false
}

/** "input.fuzzy.zh_z" → false, for every value in the tree. */
fun JsonObject.leaves(front: String = ""): Map<String, JsonElement> {
    val out = HashMap<String, JsonElement>()
    for ((name, member) in this) if (member is JsonObject) out += member.leaves("$front$name.") else out[front + name] = member
    return out
}

fun JsonObject.with(path: List<String>, value: JsonElement): JsonObject {
    val first = path.firstOrNull() ?: return this
    val next = if (path.size == 1) value else (this[first] as? JsonObject ?: JsonObject(emptyMap())).with(path.drop(1), value)
    return JsonObject(this + (first to next))
}

class SettingsLog(entries: Map<String, Entry> = emptyMap(), here: Set<String> = emptySet()) {
    /** [t]: ms; 0: nobody ever touched it. */
    data class Entry(val v: JsonElement, val t: Long)

    var entries: Map<String, Entry> = entries
        private set

    /** Those that are in the settings of this device as well. The others are for another kind of
     *  device, or for a newer version, and are only passed on. */
    var here: Set<String> = here
        private set

    /** Looks at the settings of this device, by key. What is not as it was has been changed by
     *  somebody, at the time [at]. */
    fun note(now: Map<String, JsonElement>, defaults: Map<String, JsonElement>, at: Long) {
        for ((key, value) in now) {
            val known = entries[key]
            if (known != null) {
                if (key in here && !isSame(known.v, value)) entries = entries + (key to Entry(value, maxOf(at, known.t + 1)))
            } else {
                val untouched = defaults[key]?.let { isSame(value, it) } ?: false
                entries = entries + (key to Entry(value, if (untouched) 0 else at))
                here = here + key
            }
        }
    }

    /** Takes over what somebody changed later than what is known here; true if there was something. */
    fun merge(remote: Map<String, Entry>, now: Long): Boolean {
        val before = entries
        for ((key, heard) in remote) {
            if (!isKey(key) || !isReasonable(heard.v) || heard.t <= 0 || heard.t >= now + 24 * 3_600_000L) continue
            val known = entries[key]
            if (known != null) {
                if (heard.t <= known.t) continue
                if (!isSame(known.v, heard.v)) here = here - key
            } else if (entries.size >= LIMIT) {
                continue
            }
            entries = entries + (key to heard)
        }
        return entries != before
    }

    /** What has to be written into the settings of this device; [known]: the ones it has. */
    fun due(known: Map<String, JsonElement>): Map<String, JsonElement> = entries
        .filter { (key, entry) -> key !in here && entry.t > 0 && known[key]?.let { shape(it) == shape(entry.v) } == true }
        .mapValues { it.value.v }

    /** They were written; [now] is what the settings made of them (a size may be out of range). */
    fun written(keys: Collection<String>, now: Map<String, JsonElement>) {
        for (key in keys) {
            val value = now[key]
            val entry = entries[key]
            if (value != null && entry != null) entries = entries + (key to entry.copy(v = value))
            here = here + key
        }
    }

    /** What the others are told. */
    val shared: Map<String, Entry> get() = entries.filterValues { it.t > 0 }

    fun toJson(): JsonObject = buildJsonObject {
        put("entries", json(entries))
        put("here", JsonArray(here.sorted().map(::JsonPrimitive)))
    }

    override fun equals(other: Any?) = other is SettingsLog && entries == other.entries && here == other.here
    override fun hashCode() = entries.hashCode()

    companion object {
        private const val LIMIT = 400

        fun from(o: JsonObject): SettingsLog = SettingsLog(entries(o.obj("entries")), o.texts("here").toSet())

        /** A value that this version does not understand is left out. */
        fun entries(o: JsonObject?): Map<String, Entry> = o.orEmpty().mapNotNull { (key, e) ->
            val value = (e as? JsonObject)?.get("v") ?: return@mapNotNull null
            if (shape(value) == Shape.OTHER || e.number("t") == null) null else key to Entry(value, e.time("t"))
        }.toMap()

        fun json(entries: Map<String, Entry>): JsonObject = JsonObject(entries.mapValues { (_, e) ->
            buildJsonObject {
                put("v", e.v)
                put("t", e.t)
            }
        })

        /** The name of a setting among all devices; null: it is a matter of this device. Fonts are not
         *  the same on a computer and a phone ("ios:" stands for every phone and tablet), and a tablet
         *  has more room than a phone. */
        fun key(path: String, kind: String): String? = when {
            path.substringBefore('.') !in setOf("appearance", "input", "keyboard", "hotwords", "windows") -> null
            path == "appearance.fontFamily" || path == "appearance.fontWeight" -> (if (kind == "pc") "pc:" else "ios:") + path
            path == "keyboard.heightScale" || path == "input.defaultLayout" -> "$kind:$path"
            else -> path
        }

        fun path(key: String, kind: String): String? = key.substringAfter(':').takeIf { key(it, kind) == key }

        private fun isKey(key: String): Boolean =
            key.length in 1..64 && key.all { it in '0'..':' || it in 'A'..'Z' || it in 'a'..'z' || it == '.' || it == '_' }
    }
}
