package com.atlanyuey.ayime.sync

import com.atlanyuey.ayime.ai.AiUrl
import com.atlanyuey.ayime.engine.writeWhole
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.put

// What belongs to a person in cloud storage: which places there are, and what this device remembers of
// each. docs/CLOUD.md; the other editions are ios/Shared/Sync/Cloud.swift and windows/server/Cloud.cpp.

/** One storage and the sync password there. All devices use the same ones. */
data class CloudAccount(
    /** "webdav", "gdrive"; "icloud" is only passed on: Android has no way into it. */
    val kind: String,
    /** The last change counts for all devices. */
    val modified: Long = 0,
    val url: String = "", val user: String = "", val pass: String = "",
    /** Google: the client the sign-in belongs to. */
    val client: String = "", val secret: String = "", val refresh: String = "", val email: String = "",
    /** See [CloudPassword]. */
    val password: String = "",
    /** Disconnected: the other devices have to hear of it. */
    val deleted: Boolean = false,
) {
    val isValid: Boolean
        get() = when (kind) {
            "webdav" -> deleted || (password.isNotEmpty() && AiUrl.problem(url) == null)
            "gdrive" -> deleted || (password.isNotEmpty() && (client == GoogleDrive.PHONE || (refresh.isNotEmpty() && client.isNotEmpty())))
            "icloud" -> deleted || password.isNotEmpty()
            else -> false
        }

    /** The same storage, whatever its password is by now. Names the folder with the notes on it. */
    val slot: String get() = hash(kind, url.lowercase().trimEnd('/'), user, email.lowercase())

    /** What is known of one place says nothing about another, nor about the same one with a new password. */
    val place: String get() = hash(kind, url, user, email, password)

    /** Disconnected at [time]. */
    fun gone(time: Long) = CloudAccount(kind, maxOf(time, modified + 1), url = url, user = user, email = email, deleted = true)

    fun toJson(): JsonObject = buildJsonObject {
        put("kind", kind)
        put("modified", modified)
        for ((name, text) in listOf("url" to url, "user" to user, "pass" to pass, "client" to client, "secret" to secret, "refresh" to refresh, "email" to email, "password" to password)) {
            if (text.isNotEmpty()) put(name, text)
        }
        if (deleted) put("deleted", true)
    }

    override fun toString() = "CloudAccount($kind, $slot)"   // never a password in a log

    companion object {
        private fun hash(vararg parts: String) = SyncCrypto.hex(SyncCrypto.sha256(parts.joinToString("\n").encodeToByteArray()).copyOf(8))

        fun from(e: JsonElement?): CloudAccount? {
            val o = e as? JsonObject ?: return null
            fun text(name: String) = o.text(name).orEmpty().take(4096)
            return CloudAccount(
                text("kind").ifEmpty { return null }, o.time("modified"), text("url"), text("user"), text("pass"), text("client"), text("secret"), text("refresh"),
                text("email"), CloudPassword.clean(text("password")).orEmpty(), o.flag("deleted") ?: false,
            )
        }
    }
}

data class CloudData(
    /** Names the files of this device. */
    val id: String = "",
    /** Also the disconnected ones. */
    val accounts: List<CloudAccount> = emptyList(),
    /** Not used on this device. */
    val off: Set<String> = emptySet(),
) {
    val live: List<CloudAccount> get() = accounts.filter { !it.deleted }

    /** Those that this device looks after. */
    val active: List<CloudAccount> get() = if (id.isEmpty()) emptyList() else live.filter { it.slot !in off && it.kind != "icloud" }

    operator fun get(slot: String): CloudAccount? = accounts.firstOrNull { it.slot == slot }

    fun put(account: CloudAccount): CloudData {
        val slot = account.slot
        return copy(accounts = if (this[slot] == null) accounts + account else accounts.map { if (it.slot == slot) account else it })
    }

    /** From another device: for each storage the last change counts. */
    fun merge(heard: List<CloudAccount>, now: Long): CloudData = heard.fold(this) { all, account ->
        val known = all[account.slot]
        val isNews = account.isValid && account.modified > 0 && account.modified < now + 24 * 3_600_000L &&
            if (known != null) account.modified > known.modified else all.accounts.size < LIMIT
        if (isNews) all.put(account) else all
    }

    fun toJson(): JsonObject = buildJsonObject {
        put("id", id)
        put("accounts", JsonArray(accounts.map(CloudAccount::toJson)))
        put("off", JsonArray(off.sorted().map(::JsonPrimitive)))
    }

    companion object {
        const val LIMIT = 16
        fun from(o: JsonObject) = CloudData(o.text("id").orEmpty(), o.list("accounts").mapNotNull(CloudAccount::from), o.texts("off").toSet())
    }
}

/** What this device remembers of one storage. */
@Serializable
data class CloudMemory(
    /** The own id and [CloudAccount.place]. */
    val account: String = "",
    /** Files as last read. */
    val tags: Map<String, String> = emptyMap(),
    /** Written with another password. */
    val strangers: Map<String, String> = emptyMap(),
    val devices: Map<String, Device> = emptyMap(),
    /** Own words at the last look. */
    val count: Int = 0,
    val uploaded: Boolean = false,
    /** Typed here and not told yet. */
    val words: Boolean = false,
    /** When the own words were last compared. */
    val exported: Long = 0,
    val lastSync: Long = 0,
    val problem: String? = null,
) {
    @Serializable
    data class Device(val name: String, val time: Long)
}

/** The folder with what is known of one storage. */
class CloudNotes(private val dir: File) {
    private inline fun <reified T> read(name: String, otherwise: () -> T): T =
        runCatching { json.decodeFromString<T>(File(dir, name).readText()) }.getOrNull() ?: otherwise()

    private fun write(name: String, data: ByteArray) {
        dir.mkdirs()
        runCatching { File(dir, name).writeWhole(data) }
    }

    fun load(): CloudMemory = read("state.json") { CloudMemory() }
    fun save(memory: CloudMemory) = write("state.json", json.encodeToString(CloudMemory.serializer(), memory).encodeToByteArray())

    /** The configurations of the other devices as last read, and the own one as last told. */
    @Serializable
    data class Config(val account: String = "", val tags: Map<String, String> = emptyMap(), val told: String = "")

    fun config(): Config = read("config.json") { Config() }
    fun save(config: Config) = write("config.json", json.encodeToString(Config.serializer(), config).encodeToByteArray())

    fun known(): CloudKnown = runCatching { CloudKnown.from(File(dir, "known.bin").readBytes()) }.getOrNull() ?: CloudKnown()
    fun mine(): CloudWords = runCatching { CloudWords.fromWritten(File(dir, "mine.txt").readBytes()) }.getOrNull() ?: CloudWords()
    fun save(known: CloudKnown, mine: CloudWords) {
        write("mine.txt", mine.written())
        write("known.bin", known.bytes())
    }

    val hasKnown: Boolean get() = File(dir, "known.bin").exists()

    fun forget() {
        for (name in listOf("known.bin", "mine.txt")) File(dir, name).delete()
    }
}

/** The accounts ([place]: encrypted) and the notes on them (in [dir]). */
class CloudStore(private val place: KeyPlace, private val dir: File) {
    private val state = MutableStateFlow(place.read()?.let(::parseObject)?.let(CloudData::from) ?: CloudData())
    val flow: StateFlow<CloudData> = state.asStateFlow()
    val now: CloudData get() = state.value

    /** Counts what the rounds wrote into the notes, for who shows them. */
    val looked = MutableStateFlow(0)

    @Synchronized
    fun update(change: (CloudData) -> CloudData): CloudData {
        var new = change(now)
        if (new == now) return new
        // Not restored with a backup: a second phone never writes the files of the first.
        if (new.id.isEmpty()) new = new.copy(id = SyncCrypto.hex(SyncCrypto.random(8)))
        place.write(new.toJson().toString().encodeToByteArray())
        state.value = new
        tidy()
        return new
    }

    /** From another device; [old]: from a version that knows only one storage. */
    fun merge(accounts: List<JsonElement>, old: JsonElement? = null) {
        val heard = accounts.ifEmpty { listOfNotNull(old) }.mapNotNull(CloudAccount::from)
        if (heard.isNotEmpty()) update { it.merge(heard, System.currentTimeMillis()) }
    }

    fun notes(account: CloudAccount) = CloudNotes(File(dir, account.slot))

    /** Of now, not of an earlier password or an earlier life of this device. */
    fun memory(account: CloudAccount): CloudMemory = notes(account).load().takeIf { it.account == now.id + account.place } ?: CloudMemory()

    /** Notes on a storage that is gone go too. */
    private fun tidy() {
        val wanted = now.live.map { it.slot }.toSet()
        for (f in dir.listFiles().orEmpty()) if (f.name.length == 16 && f.name !in wanted) f.deleteRecursively()
    }
}
