package com.atlanyuey.ayime.sync

import com.atlanyuey.ayime.ai.AiUrl
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Looking, merging and telling (docs/CLOUD.md). The same as ios/Shared/Sync/CloudRound.swift and
// windows/server/Cloud.cpp. All of this runs in the background.

/** One look at the storage [account]. */
class CloudRound(private val store: CloudStore, private val setup: Setup, private val account: CloudAccount, private val drive: CloudDrive) {
    private val id = store.now.id
    private val notes = store.notes(account)
    private val place = id + account.place

    // ---- everything but the words

    /** [listed]: what there is, if somebody has just looked. */
    suspend fun config(listed: List<CloudEntry>? = null) {
        val own = "$id.cfg.ayw"
        val files = (listed ?: drive.list()).filter { it.isConfig }
        val before = notes.config()
        var memory = if (before.account == place) before else CloudNotes.Config(place)
        for (entry in files) {
            if (entry.name == own || memory.tags[entry.name] == entry.tag) continue
            // One that cannot be read now is read next time.
            val sealed = try { drive.get(entry) } catch (_: CloudProblem) { continue }
            when (val opened = CloudSeal.open(sealed, account.password, entry.name)) {
                CloudSeal.Opened.Damaged -> continue
                CloudSeal.Opened.OtherPassword -> {}
                is CloudSeal.Opened.Plain -> parseObject(CloudPack.unsqueeze(opened.data) ?: continue)?.let(setup::heardFile)
            }
            memory = memory.copy(tags = memory.tags + (entry.name to entry.tag))
        }
        memory = memory.copy(tags = memory.tags.filterKeys { name -> files.any { it.name == name } })

        // Another device may just have said that this storage is no longer used.
        if (store.now.active.none { it.slot == account.slot }) return
        val here = setup.file()
        val mark = Setup.mark(here)
        if (memory.told != mark || files.none { it.name == own }) {
            tell(here)
            memory = memory.copy(told = mark)
        }
        if (memory != before) notes.save(memory)
    }

    private suspend fun tell(config: JsonObject) {
        val text = JsonObject(config + ("time" to JsonPrimitive(System.currentTimeMillis()))).toString()
        put("$id.cfg.ayw", text.encodeToByteArray())
    }

    /** The last word: this storage was disconnected. */
    suspend fun farewell() {
        drive.list()   // Google has to know its files first
        tell(setup.file())
    }

    // ---- the words

    private class Incoming(val entry: CloudEntry, val words: CloudWords, val news: List<CloudRow>)

    /** [asked]: something was typed here since the last time. [merge] lets librime merge what lies in its sync
     *  folder and export the own words; with `false` nothing lies there, and an export that is still true will
     *  do. Returns whether words came from the storage: the other storages have to hear of them. */
    suspend fun run(asked: Boolean, files: SnapshotFiles, name: String, merge: suspend (Boolean) -> Boolean): Boolean {
        val listed = drive.list()
        // Before the words, which wait until nobody types.
        config(listed)
        currentCoroutineContext().ensureActive()

        var memory = notes.load()
        if (memory.account != place) {
            memory = CloudMemory(place)
            notes.forget()
        }
        val all = "$id.all.ayw"
        val fresh = "$id.new.ayw"
        val there = listed.filter { !it.isConfig }
        fun has(name: String) = there.any { it.name == name }
        if (!has(all)) memory = memory.copy(uploaded = false)   // somebody emptied the folder
        val first = !memory.uploaded
        // Once a day even if nothing seems to have changed: a keyboard may end at any moment.
        val words = asked || memory.words || first || now - memory.exported > 24 * 3_600_000L

        // The own files matter when this device has forgotten what is in them.
        val forgot = !notes.hasKnown
        val known by lazy { notes.known() }
        val incoming = ArrayList<Incoming>()
        var later: String? = null
        for (entry in there) {
            if (memory.tags[entry.name] == entry.tag || memory.strangers[entry.name] == entry.tag) continue
            val own = entry.device == id
            if (own && !forgot) continue
            val sealed = try {
                drive.get(entry)
            } catch (e: CloudProblem) {
                if (e.code == "gone") continue
                if (own) throw e   // it must not be written over before it was read
                later = e.code
                continue
            }
            when (val opened = CloudSeal.open(sealed, account.password, entry.name)) {
                CloudSeal.Opened.OtherPassword -> if (!own) memory = memory.copy(strangers = memory.strangers + (entry.name to entry.tag))
                CloudSeal.Opened.Damaged -> later = "damaged"   // half-written; it is read again next time
                is CloudSeal.Opened.Plain -> {
                    val some = CloudPack.unsqueeze(opened.data)?.let(CloudWords::fromWritten)
                    if (some == null) {
                        later = "damaged"
                        continue
                    }
                    memory = memory.copy(strangers = memory.strangers - entry.name)
                    if (!own) {
                        val time = maxOf(some.time, memory.devices[entry.device]?.time ?: 0)
                        memory = memory.copy(devices = memory.devices + (entry.device to CloudMemory.Device(some.name, time)))
                    }
                    incoming += Incoming(entry, some, some.news(known))
                }
            }
        }
        memory = memory.copy(strangers = memory.strangers.filterKeys(::has), devices = memory.devices.filterKeys { d -> there.any { it.device == d } })

        val news = incoming.any { it.news.isNotEmpty() }
        var own = CloudWords()
        if (news || words) {
            val waiting = ArrayList<File>()
            try {
                for (one in incoming) {
                    if (one.news.isEmpty()) continue
                    val folder = files.incoming("cloud-" + one.entry.name.take(20))
                    waiting += folder
                    folder.mkdirs()
                    try {
                        File(folder, SnapshotFiles.WORDS).writeBytes(CloudWords(one.news, one.words.tick).snapshot(one.entry.device))
                    } catch (_: java.io.IOException) {
                        throw CloudProblem("disk")
                    }
                }
                if (!merge(news)) throw CloudProblem("engine")
                own = runCatching { File(files.export, SnapshotFiles.WORDS).readBytes() }.getOrNull()?.let(CloudWords::fromSnapshot) ?: throw CloudProblem("engine")
            } finally {
                for (folder in waiting) folder.deleteRecursively()
            }
        }
        for (one in incoming) {
            known.remember(one.words.rows)
            memory = memory.copy(tags = memory.tags + (one.entry.name to one.entry.tag))
        }

        if (news || words) {
            // The dictionary here was lost or started anew: the storage has more than there is here.
            if (memory.count > 200 && own.rows.size < memory.count / 2) {
                notes.forget()
                save(CloudMemory(place, devices = memory.devices))
                throw CloudProblem("again")
            }
            own = own.copy(name = name, time = now)
            val changed = own.changed(known)
            var mine = notes.mine()
            if (first || changed.isNotEmpty()) {
                val before = mine
                mine = mine.copy(name = own.name, time = own.time).overlay(changed, own.tick)
                if (first || mine.rows.size > maxOf(1000, own.rows.size / 4)) {
                    put(all, own.full(before, changed).written())
                    memory = memory.copy(uploaded = true)
                    mine = mine.copy(rows = emptyList())
                    // The words are in `.all` now, whatever becomes of this one.
                    known.remember(changed)
                    notes.save(known, mine)
                    save(memory)
                    if (has(fresh)) put(fresh, mine.written())
                } else {
                    put(fresh, mine.written())
                    known.remember(changed)
                }
            }
            notes.save(known, mine)
            memory = memory.copy(count = own.rows.size, exported = own.time, words = false)
        } else if (incoming.isNotEmpty()) {
            notes.save(known, notes.mine())
        }
        save(memory.copy(lastSync = now, problem = null))
        later?.let { throw CloudProblem(it) }
        return news
    }

    private fun save(memory: CloudMemory) {
        notes.save(memory)
        store.looked.value++
    }

    private suspend fun put(name: String, text: ByteArray) = drive.put(name, CloudSeal.seal(CloudPack.squeeze(text), account.password, name))

    private companion object {
        val now: Long get() = System.currentTimeMillis()
    }
}

/** Connecting, in the app. */
class CloudSetup(private val store: CloudStore, private val setup: Setup, private val sync: SyncStore, private val http: CloudHttp) {
    enum class Answer {
        CONNECTED,

        /** There are words already, written with a password this device does not know. */
        NEEDS_PASSWORD,
    }

    suspend fun connect(wanted: CloudAccount, typed: String = ""): Answer {
        var account = wanted
        if (account.kind == "webdav") {
            val url = account.url.trim().let { if ("://" in it) it else "https://$it" }
            account = account.copy(url = url)
            if (AiUrl.host(url) == null) throw CloudProblem("url")
            if (AiUrl.problem(url) != null) throw CloudProblem(if (url.lowercase().startsWith("http:")) "insecure" else "url")
            if (account.user.isEmpty() || account.pass.isEmpty()) throw CloudProblem("auth")
        }
        val password = CloudPassword.clean(typed)
        if (typed.isNotEmpty() && password == null) throw CloudProblem("password-typo")
        // One password for everything is enough: a new storage gets that of the others.
        val before = store.now
        // A sign-in that came from a computer or an iPhone serves the whole group, one of this phone only phones.
        if (account.client == GoogleDrive.PHONE) before[account.slot]?.takeIf { !it.deleted && it.refresh.isNotEmpty() }?.let { shared ->
            try {
                shared.open(http)?.list()
                account = shared
            } catch (_: CloudProblem) {
            }
        }
        val known = (listOfNotNull(before[account.slot]) + before.live.sortedByDescending { it.modified }).map { it.password }.filter { it.isNotEmpty() }.distinct()
        val drive = account.open(http) ?: throw CloudProblem("server")
        val files = drive.list().ifEmpty { drive.list() }.filter { it.device != before.id }   // the folder may just have been made
        if (files.isEmpty()) {
            take(account.copy(password = password ?: known.firstOrNull() ?: newPassword()))
            return Answer.CONNECTED
        }
        var hasRead = false
        var problem = CloudProblem("server")
        for (entry in files) try {
            val sealed = drive.get(entry)
            hasRead = true
            val right = (if (password != null) listOf(password) else known).firstOrNull { CloudSeal.open(sealed, it, entry.name) is CloudSeal.Opened.Plain } ?: continue
            take(account.copy(password = right))
            return Answer.CONNECTED
        } catch (e: CloudProblem) {
            problem = e
        }
        if (!hasRead) throw problem
        if (password != null) throw CloudProblem("password")
        return Answer.NEEDS_PASSWORD
    }

    /** Without the old password: what is in the storage goes, every device brings its own again. */
    suspend fun startAgain(account: CloudAccount) {
        val drive = account.open(http) ?: throw CloudProblem("server")
        for (entry in drive.list()) try { drive.remove(entry) } catch (e: CloudProblem) { if (e.code != "gone") throw e }
        take(account.copy(password = newPassword()))
    }

    /** Off, on the other devices too. The files stay. What is returned does the rest: the others hear of it
     *  through the storage itself, too. */
    fun disconnect(slot: String): (suspend () -> Unit)? {
        val old = store.now[slot]?.takeIf { !it.deleted } ?: return null
        val isShared = store.memory(old).devices.isNotEmpty()
        val last = old.open(http)?.let { CloudRound(store, setup, old, it) }
        store.update { it.put(old.gone(System.currentTimeMillis())) }
        return {
            // With the same sign-in the others read the last word.
            try {
                if (isShared) last?.farewell() else if (old.kind == "gdrive") GoogleDrive.revoke(http, old)
            } catch (e: CancellationException) {
                throw e
            } catch (_: CloudProblem) {
            }
        }
    }

    private fun take(account: CloudAccount) {
        store.update { data ->
            val time = maxOf(System.currentTimeMillis(), (data[account.slot]?.modified ?: 0) + 1)
            data.put(account.copy(modified = time)).copy(off = data.off - account.slot)
        }
        sync.update { it.copy(staysOut = false) }
    }

    private fun newPassword(): String = CloudPassword.make()
}
