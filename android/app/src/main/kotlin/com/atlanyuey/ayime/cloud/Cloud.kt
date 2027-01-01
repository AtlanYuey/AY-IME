package com.atlanyuey.ayime.cloud

import android.content.Context
import android.os.SystemClock
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.Web
import com.atlanyuey.ayime.ai.AiStore
import com.atlanyuey.ayime.engine.Engine
import com.atlanyuey.ayime.sync.CloudAccount
import com.atlanyuey.ayime.sync.CloudDrive
import com.atlanyuey.ayime.sync.CloudHttp
import com.atlanyuey.ayime.sync.CloudMemory
import com.atlanyuey.ayime.sync.CloudProblem
import com.atlanyuey.ayime.sync.CloudRound
import com.atlanyuey.ayime.sync.CloudSetup
import com.atlanyuey.ayime.sync.GoogleDrive
import com.atlanyuey.ayime.sync.Sync
import com.atlanyuey.ayime.sync.open
import java.io.IOException
import java.io.InterruptedIOException
import java.net.UnknownServiceException
import javax.net.ssl.SSLException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/**
 * When the phone looks into the cloud storages: as soon as the keyboard appears and every half minute while it is
 * in use. New words go up in a pause and once more when the keyboard goes away. Every storage has its own
 * times; one that does not answer holds nobody up for long. The counterpart of ios/Keyboard/KeyboardCloud.swift.
 * Main thread only.
 */
object Cloud {
    private class Place(val account: CloudAccount, val drive: CloudDrive, var hasWords: Boolean) {
        var nextLook = 0L
        var nextTelling = 0L
        var failures = 0
    }

    val http = CloudHttp { method, url, headers, body ->
        val request = try {
            Request.Builder().url(url).method(method, body?.toRequestBody() ?: if (method == "POST" || method == "PUT" || method == "PATCH") ByteArray(0).toRequestBody() else null)
                .apply { for ((name, value) in headers) header(name, value) }.build()
        } catch (_: IllegalArgumentException) {
            throw CloudProblem("url")
        }
        try {
            Web.send(request, seconds = 90) { CloudHttp.Answer(it.code, it.body.bytes()) }
        } catch (e: InterruptedIOException) {
            throw CloudProblem("timeout")
        } catch (e: SSLException) {
            throw CloudProblem("tls")
        } catch (e: UnknownServiceException) {
            throw CloudProblem("insecure")
        } catch (e: IOException) {
            throw CloudProblem("offline")
        }
    }
    val setup by lazy { CloudSetup(Sync.clouds, Sync.setup, Sync.store, http) }

    private lateinit var scope: CoroutineScope
    private var places = emptyList<Place>()
    private var isVisible = false
    private var work: Job? = null

    /** One round at a time: also the one that only looks at the settings. */
    private val turn = Mutex()

    /** The export of the own words is of now. */
    private var isExported = false
    private val now get() = SystemClock.elapsedRealtime()
    private val pause get() = Engine.user?.pause ?: Long.MAX_VALUE

    fun init(context: Context, scope: CoroutineScope) {
        this.scope = scope
        google = Google(context)
        GoogleDrive.phone = google
        take()
        scope.launch { Sync.clouds.flow.drop(1).collect { take(); tellSetup() } }
        scope.launch { merge(Settings.flow.drop(1), AiStore.flow.drop(1)).collect { tellSetup() } }
        scope.launch { Sync.store.flow.drop(1).collect { if (it.group.members != members) { members = it.group.members; tellSetup() } } }
    }
    private var members = emptyList<Any>()

    private fun take() {
        places = Sync.clouds.now.active.mapNotNull { account ->
            val old = places.firstOrNull { it.account.slot == account.slot }
            if (old?.account == account) old else Place(account, account.open(http) ?: return@mapNotNull null, old?.hasWords ?: false)
        }
    }

    fun appeared() {
        isVisible = true
        for (p in places) if (p.failures == 0) p.nextLook = 0
        if (work == null) work = scope.launch { try { work() } finally { work = null } }
    }

    fun disappeared() {
        isVisible = false
    }

    /** The dictionary changed here. */
    fun changed() {
        isExported = false
        for (p in places) p.hasWords = true
    }

    private var telling: Job? = null

    /** Something that the other devices take over; a slider changes many times in a row. */
    fun tellSetup() {
        telling?.cancel()
        telling = scope.launch {
            delay(2500)
            for (place in places) {
                if (place.failures > 0 && now < place.nextLook) continue
                // Whatever goes wrong, the next round will tell.
                try { turn.withLock { withContext(Dispatchers.IO) { round(place).config() } } } catch (_: CloudProblem) {}
            }
        }
    }

    /** In the background, from time to time. */
    suspend fun lookNow() {
        for (place in places.toList()) round(place, place.hasWords)
    }

    private suspend fun work() {
        while (true) {
            if (!isVisible) {
                if (places.none { it.hasWords }) return
                delay(1500)   // it may only have gone from one text field to the next
                if (isVisible) continue
                // Those that worked last time first: there may not be time for all.
                for (place in places.sortedBy { it.failures }) if (place.hasWords && !isVisible) round(place, true)
                for (place in places) if (place.hasWords) remember(place.account) { it.copy(words = true) }
                if (!isVisible) return
            } else {
                for (place in places) {
                    if (!isVisible) break
                    if (now >= place.nextLook || (place.hasWords && place.failures == 0 && now >= place.nextTelling && pause > 10_000)) round(place, place.hasWords)
                }
            }
            delay(1000)
        }
    }

    private fun round(place: Place) = CloudRound(Sync.clouds, Sync.setup, place.account, place.drive)

    private suspend fun merge(news: Boolean): Boolean = withContext(Dispatchers.Main) {
        if (!news && isExported) return@withContext true
        if (!Sync.canMerge) return@withContext false
        isExported = true   // a word typed meanwhile takes it back
        Sync.mergeWords().also { if (!it) isExported = false }
    }

    private suspend fun round(place: Place, words: Boolean) = turn.withLock {
        place.hasWords = false
        try {
            val news = withContext(Dispatchers.IO) { round(place).run(words, Sync.files, Sync.store.now.deviceName, ::merge) }
            place.failures = 0
            place.nextLook = now + if (pause < 300_000) 30_000 else 300_000
            if (words) place.nextTelling = now + 120_000
            if (news) for (p in places) if (p !== place) p.hasWords = true
        } catch (e: CloudProblem) {
            place.hasWords = place.hasWords || words
            val wait = when (e.code) {
                "again" -> 1000L
                "engine", "damaged" -> 20_000L
                "auth", "forbidden", "path", "quota", "api", "insecure", "url", "tls" -> 600_000L
                else -> minOf(30_000L shl minOf(place.failures, 6), 600_000L)
            }
            place.failures = if (wait < 30_000) 0 else place.failures + 1   // otherwise nothing to worry about
            place.nextLook = now + wait
            place.nextTelling = maxOf(place.nextTelling, place.nextLook)   // words that wait are no reason to hurry
            if (wait >= 30_000) remember(place.account) { it.copy(problem = e.code) }
        }
    }

    private suspend fun remember(account: CloudAccount, change: (CloudMemory) -> CloudMemory) = withContext(Dispatchers.IO) {
        val notes = Sync.clouds.notes(account)
        notes.save(change(notes.load()))
        Sync.clouds.looked.value++
    }

    lateinit var google: Google
        private set
}
