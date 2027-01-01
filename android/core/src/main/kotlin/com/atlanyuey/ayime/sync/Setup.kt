package com.atlanyuey.ayime.sync

import com.atlanyuey.ayime.ai.AiData
import com.atlanyuey.ayime.ai.AiPrefs
import com.atlanyuey.ayime.ai.AiService
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.writeWhole
import java.io.File
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** settings.json */
interface SettingsPlace {
    val now: AYSettings

    /** When it was last changed. */
    val written: Long
    fun change(body: (AYSettings) -> AYSettings): AYSettings
}

/** The AI services with their keys. */
interface AiPlace {
    val now: AiData

    /** [body] gets the time as well. */
    fun change(body: (AiData, Long) -> AiData): AiData
}

/** Everything that is set up, as the other devices get it: in the local network and through the cloud. Of each
 *  item the last change counts. [log]: settings-log.json, next to the settings. */
class Setup(
    private val settings: SettingsPlace, private val ai: AiPlace, private val clouds: CloudStore, private val store: SyncStore, private val log: File, private val kind: String,
) {
    // ---- the settings, by SettingsLog

    private fun values(settings: AYSettings): Map<String, JsonElement> =
        settings.tree().leaves().mapNotNull { (path, value) -> SettingsLog.key(path, kind)?.let { it to value } }.toMap()

    private var known: SettingsLog? = null
    private var seen: AYSettings? = null

    /** Compares the settings with what was known of them. What the app and the keyboard changed since then was
     *  changed when the file was written. */
    private fun note(): SettingsLog {
        val log = known ?: (runCatching { parseObject(log.readBytes()) }.getOrNull()?.let(SettingsLog::from) ?: SettingsLog()).also { known = it }
        val now = settings.now
        if (now == seen) return log
        val before = log.toJson()
        log.note(values(now), values(AYSettings()), settings.written.coerceAtLeast(1000))
        seen = now
        if (log.toJson() != before) write(log)
        return log
    }

    private fun write(log: SettingsLog) {
        runCatching { this.log.writeWhole(log.toJson().toString().encodeToByteArray()) }
    }

    private fun mergeSettings(remote: Map<String, SettingsLog.Entry>) {
        if (remote.isEmpty()) return
        val log = note()
        if (!log.merge(remote, System.currentTimeMillis())) return
        write(log)   // first: these are not changes of this device
        val due = log.due(values(settings.now))
        if (due.isEmpty()) return
        val next = settings.change { old ->
            AYSettings.from(due.entries.fold(old.tree()) { tree, (key, value) -> SettingsLog.path(key, kind)?.let { tree.with(it.split('.'), value) } ?: tree })
        }
        log.written(due.keys, values(next))
        seen = next
        write(log)
    }

    // ---- all of it

    private fun here(ai: Boolean, settings: Boolean, clouds: Boolean): Map<String, JsonElement> = buildMap {
        if (ai) putAll(this@Setup.ai.now.toJson().filterKeys { it == "services" || it == "prefs" })
        if (clouds) put("clouds", JsonArray(this@Setup.clouds.now.accounts.map(CloudAccount::toJson)))
        if (settings) put("settings", SettingsLog.json(note().shared))
    }

    private fun merge(o: JsonObject, ai: Boolean, settings: Boolean, clouds: Boolean) {
        if (ai && ("services" in o || "prefs" in o)) {
            this.ai.change { data, now -> data.merge(o.list("services").mapNotNull(AiService::from), AiPrefs.from(o.obj("prefs")), now) }
        }
        if (clouds) this.clouds.merge(o.list("clouds"), o["cloud"])
        if (settings) mergeSettings(SettingsLog.entries(o.obj("settings")))
    }

    /** What `ai.sync` exchanges, as far as [sync] shares it. */
    @Synchronized
    fun told(sync: AYSettings.Sync): JsonObject {
        val all = here(sync.ai, sync.settings, sync.dictionary)
        // For a device with a version that knows a single storage: the one connected last.
        val one = if (sync.dictionary) clouds.now.live.maxByOrNull { it.modified } else null
        return JsonObject(if (one == null) all else all + ("cloud" to one.toJson()))
    }

    @Synchronized
    fun heard(o: JsonObject, sync: AYSettings.Sync) = merge(o, sync.ai, sync.settings, sync.dictionary)

    /** The content of `<id>.cfg.ayw`, without the time. */
    @Synchronized
    fun file(): JsonObject {
        val sync = settings.now.sync
        return JsonObject(here(sync.ai, sync.settings, clouds = true) + buildJsonObject {
            put("v", 1)
            if (sync.enabled) store.cloudMembers()?.let { members -> put("members", JsonArray(members.map(Member::toJson))) }
            put("name", store.now.deviceName)
        })
    }

    @Synchronized
    fun heardFile(o: JsonObject) {
        val sync = settings.now.sync
        merge(o, sync.ai, sync.settings, clouds = true)
        if (sync.enabled && "members" in o) store.hearFromCloud(Member.list(o.list("members")))
    }

    companion object {
        /** Changes with the content, whatever the order. */
        fun mark(o: JsonObject): String = SyncCrypto.hex(SyncCrypto.sha256(sorted(o).toString().encodeToByteArray()).copyOf(12))

        private fun sorted(e: JsonElement): JsonElement = when (e) {
            is JsonObject -> JsonObject(e.toSortedMap().mapValues { sorted(it.value) })
            is JsonArray -> JsonArray(e.map(::sorted))
            is JsonPrimitive -> e
        }
    }
}
