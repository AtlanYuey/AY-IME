package com.atlanyuey.ayime.engine

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.atlanyuey.ayime.Settings
import com.atlanyuey.ayime.Web
import com.atlanyuey.ayime.cloud.Cloud
import com.atlanyuey.ayime.sync.SyncCrypto
import com.atlanyuey.ayime.sync.json
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import okhttp3.Request

/** Downloads what the `hotwords` workflow published: hot words and the words of games and other topics. The
 *  files land in the Rime user folder, and compiling picks them up. */
object WordsUpdater {
    data class State(val isWorking: Boolean = false, val message: String? = null)

    private const val BASE = "https://github.com/AtlanYuey/AY-IME/releases/download/hotwords/"
    private const val MAX_MANIFEST = 64 * 1024
    private const val MAX_FILE = 32 * 1024 * 1024
    private val now = MutableStateFlow(State())
    val state: StateFlow<State> get() = now

    val isDue: Boolean get() = Settings.now.hotwords.autoUpdate && System.currentTimeMillis() - EngineState.load().wordsCheckedAt > 90 * 60_000L   // Android calls a little early or late

    private suspend fun fetch(name: String, most: Int): ByteArray = Web.send(Request.Builder().url(BASE + name).build(), seconds = 90, redirects = true) { answer ->
        if (answer.code != 200) throw IOException("服务器暂时无法访问")
        val out = ByteArrayOutputStream()
        val part = ByteArray(1 shl 16)
        answer.body.byteStream().use { input ->
            while (true) {
                val n = input.read(part)
                if (n < 0) break
                out.write(part, 0, n)
                if (out.size() > most) throw IOException("热词文件体积超出限制")
            }
        }
        out.toByteArray()
    }

    private fun sum(data: ByteArray) = SyncCrypto.hex(SyncCrypto.sha256(data))

    /** The new version and its number of words, or null: there is nothing new. */
    private suspend fun download(context: Context): WordsManifest? {
        val manifest = runCatching { json.decodeFromString<WordsManifest>(fetch("words.json", MAX_MANIFEST).decodeToString()) }
            .getOrElse { throw it as? IOException ?: IOException("词库清单格式无效，已放弃更新") }
        val files = manifest.files.filter { it.file in DataInstaller.wordFiles }   // others: for later versions
        if (files.size != DataInstaller.wordFiles.size || files.any { it.size !in 1..MAX_FILE || it.sha256.length != 64 }) throw IOException("词库清单格式无效，已放弃更新")
        val checked = System.currentTimeMillis()
        val installed = EngineState.load().wordsVersion.ifEmpty { DataInstaller.wordsVersion(context) }
        if (installed.isNotEmpty() && compareVersions(manifest.version, installed) <= 0) {
            EngineState.update { it.copy(wordsCheckedAt = checked) }
            return null
        }
        // Only what differs from the file in use: hot words change every day, the rest hardly ever.
        val fresh = files.mapNotNull { item ->
            val own = File(Folders.rimeUser, item.file)
            val used = if (own.exists()) own else File(Folders.rimeShared, item.file)
            if (used.exists() && sum(used.readBytes()) == item.sha256.lowercase()) return@mapNotNull null
            val data = fetch(item.file, MAX_FILE)
            if (data.size.toLong() != item.size || sum(data) != item.sha256.lowercase()) throw IOException("词库文件校验失败，已放弃更新")
            own to data
        }
        for ((file, data) in fresh) file.writeWhole(data)
        EngineState.update { it.copy(wordsVersion = manifest.version, wordsCheckedAt = checked) }
        return manifest.takeIf { fresh.isNotEmpty() }
    }

    /** [asked]: the user wants to know; otherwise only good news are told. */
    suspend fun update(context: Context, asked: Boolean) {
        if (now.value.isWorking) return
        now.value = State(isWorking = true)
        now.value = try {
            val news = withContext(Dispatchers.IO) { download(context) }
            if (news != null) withContext(Dispatchers.Main) { Deployer.run() }
            State(message = if (news != null) "已更新到 ${news.version}，共 ${news.count} 个词" else if (asked) "已是最新（${EngineState.load().wordsVersion}）" else null)
        } catch (e: IOException) {
            State(message = if (asked) e.message?.takeIf { it.any { c -> c.code > 0x2E80 } } ?: Web.explain(e) else null)
        } finally {
            if (now.value.isWorking) now.value = State()
        }
    }

    /** New words and the cloud storages, several times a day without anybody asking. */
    fun schedule(context: Context) {
        val request = PeriodicWorkRequestBuilder<Work>(2, TimeUnit.HOURS).setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).setRequiresBatteryNotLow(true).build()).build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork("words", ExistingPeriodicWorkPolicy.UPDATE, request)
    }

    class Work(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
        override suspend fun doWork(): Result {
            if (isDue && EngineState.load().deployed > 0) update(applicationContext, asked = false)
            withContext(Dispatchers.Main) { Cloud.tellSetup() }
            return Result.success()
        }
    }
}
