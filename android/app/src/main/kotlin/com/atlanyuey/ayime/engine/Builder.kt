package com.atlanyuey.ayime.engine

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Process
import java.io.File
import java.util.zip.ZipFile
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.Serializable

@Serializable
data class WordsManifest(val version: String, val count: Int = 0, val files: List<Item> = emptyList()) {
    @Serializable
    data class Item(val file: String, val size: Long, val sha256: String)
}

/** Copies the schema data out of the package: librime maps its files, and writes beside them. */
object DataInstaller {
    /** Hot words, the words of games and other topics, which topic a word belongs to, and what 万象 has changed since the package. */
    val wordFiles = listOf("ay_hot.dict.yaml", "ay_topics.dict.yaml", "ay_topics.bin", "ay_main.txt")

    private fun text(context: Context, name: String): String =
        runCatching { context.assets.open("rime/$name").use { it.readBytes().decodeToString().trim() } }.getOrDefault("")

    fun version(context: Context): String = text(context, "ay_data_version.txt")

    /** The version of 万象 in use: the one in the package, or a later one whose changes were downloaded. */
    fun wanxiangVersion(context: Context): String {
        val packed = text(context, "version.txt")
        val changes = runCatching { File(Folders.rimeUser, "ay_main.txt").useLines { it.first() } }.getOrDefault("").substringAfter("AYW1 v", "")
        return if (changes.isNotEmpty() && compareVersions(changes, packed) > 0) changes else packed
    }

    fun wordsVersion(context: Context): String =
        runCatching { com.atlanyuey.ayime.sync.json.decodeFromString<WordsManifest>(text(context, "ay_words.json")).version }.getOrDefault("")

    /**
     * The large language model (150 MB) stays in the package: its place in there goes into a small file, which our
     * librime follows (android/patches). The package has another path after every update, so this runs at every start.
     */
    fun linkGrammar(context: Context) {
        if (!Folders.rimeShared.isDirectory) return
        val place = context.assets.openFd("rime/$GRAMMAR").use { "AYIME-PART\n${it.startOffset} ${it.length}\n${context.applicationInfo.sourceDir}\n" }
        val file = File(Folders.rimeShared, GRAMMAR)
        if (file.length() < 4096 && runCatching { file.readText() }.getOrNull() == place) return
        file.writeWhole(place.encodeToByteArray())
    }
    private const val GRAMMAR = "wanxiang-lts-zh-hans.gram"

    /** Everything below `assets/[from]` of the package. */
    private fun extract(context: Context, from: String, to: File) {
        ZipFile(context.applicationInfo.sourceDir).use { zip ->
            val prefix = "assets/$from/"
            for (entry in zip.entries()) {
                if (entry.isDirectory || !entry.name.startsWith(prefix) || entry.name.endsWith("/$GRAMMAR")) continue
                val target = File(to, entry.name.removePrefix(prefix))
                check(target.canonicalPath.startsWith(to.canonicalPath + File.separator))
                target.parentFile!!.mkdirs()
                zip.getInputStream(entry).use { input -> target.outputStream().use { input.copyTo(it, 1 shl 16) } }
            }
        }
    }

    /** True if data was copied, which calls for compiling it. */
    fun installIfNeeded(context: Context): Boolean {
        val version = version(context)
        check(version.isNotEmpty()) { "安装包里缺少词库数据" }
        val state = EngineState.load()
        if (state.dataVersion == version && File(Folders.rimeShared, "wanxiang.schema.yaml").exists()) return false
        val incoming = File(Folders.root, "RimeShared.incoming")
        incoming.deleteRecursively()
        extract(context, "rime", incoming)
        Folders.rimeShared.deleteRecursively()
        check(incoming.renameTo(Folders.rimeShared)) { "词库没有复制成功" }
        linkGrammar(context)
        // Newer words in the package replace older downloaded ones.
        val words = wordsVersion(context)
        val newer = state.wordsVersion.isEmpty() || compareVersions(words, state.wordsVersion) > 0
        if (newer) for (name in wordFiles) File(Folders.rimeUser, name).delete()
        EngineState.update { it.copy(dataVersion = version, wordsVersion = if (newer) words else it.wordsVersion) }
        return true
    }

    /** The small language model; the library maps a file, not a part of the package. */
    fun installSense(context: Context) {
        val target = Folders.senseModel
        val size = runCatching { context.assets.openFd("sense/model.gguf").use { it.length } }.getOrNull() ?: return
        if (target.length() == size) return
        val temp = File(target.parentFile, "model.tmp")
        context.assets.open("sense/model.gguf").use { input -> temp.outputStream().use { input.copyTo(it, 1 shl 16) } }
        temp.renameTo(target)
    }
}

/**
 * Compiles schemas and dictionaries.
 *
 * There are two folders with compiled data. The keyboard uses one of them; the other one is compiled
 * into, in a process of its own ([BuildService]): librime exists once per process, and the one of
 * the keyboard goes on typing. Then the keyboard switches over between two words.
 */
object Builder {
    data class Outcome(val ok: Boolean, val problem: String? = null)

    private val lock = Mutex()
    private val working = MutableStateFlow(false)

    /** Something is being compiled. */
    val isWorking: StateFlow<Boolean> get() = working

    /** Whether [dir] holds data that the keyboard can open. */
    fun isUsable(dir: File): Boolean =
        listOf("wanxiang.schema.yaml", "wanxiang_t9.schema.yaml", "wanxiang.table.bin").all { File(dir, it).exists() }

    /** Makes [target] a copy of [source], or empty, so that only what changed gets compiled. Files are
     *  replaced, never written into: a keyboard that still uses them keeps the old ones. */
    private fun prepare(target: File, source: File?) {
        target.mkdirs()
        target.listFiles { f: File -> f.isFile }?.forEach(File::delete)
        source?.listFiles { f: File -> f.isFile }?.forEach { it.copyTo(File(target, it.name)).setLastModified(it.lastModified()) }
    }

    /** What the settings and words ask for is not what was compiled. */
    fun isNeeded(context: Context, settings: AYSettings): Boolean {
        val state = EngineState.load()
        return state.deployed == 0L || state.dataVersion != DataInstaller.version(context) ||
            state.configHash != RimeConfigWriter.render(settings).hash || state.deployedWords != state.wordsVersion || !isUsable(state.buildDir)
    }

    suspend fun run(context: Context, settings: AYSettings, fromScratch: Boolean = false): Outcome = lock.withLock {
        working.value = true
        try {
            withContext(Dispatchers.IO) { build(context.applicationContext, settings, fromScratch) }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            val problem = e.message ?: e.javaClass.simpleName
            EngineState.update { it.copy(problem = problem) }
            Outcome(false, problem)
        } finally {
            working.value = false
        }
    }

    private suspend fun build(context: Context, settings: AYSettings, fromScratch: Boolean): Outcome {
        DataInstaller.installIfNeeded(context)
        val hash = RimeConfigWriter.write(settings, Folders.rimeUser)
        val state = EngineState.load()
        val usable = state.deployed > 0 && isUsable(state.buildDir)
        val name = if (usable) state.otherBuild else state.build
        val target = File(Folders.rimeUser, name)
        prepare(target, state.buildDir.takeIf { usable && !fromScratch })
        BuildService.compile(context, target)
        Folders.pruneLogs()
        // The keyboard can do without the hot words; everyday words are in the main dictionary.
        if (!isUsable(target)) {
            val problem = "词库没有编译完整，键盘继续使用原来的词库"
            EngineState.update { it.copy(problem = problem) }
            return Outcome(false, problem)
        }
        EngineState.update { it.copy(build = name, configHash = hash, deployedWords = state.wordsVersion, deployed = System.currentTimeMillis(), problem = null) }
        withContext(Dispatchers.Main) { Engine.deployed() }
        return Outcome(true)
    }
}

/** Runs in the process ":build", which ends with the work. */
class BuildService : Service() {
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { message -> received(message) })

    override fun onBind(intent: Intent): IBinder = messenger.binder

    private fun received(message: Message): Boolean {
        val target = File(message.data.getString(TARGET) ?: return false)
        val reply = message.replyTo
        Thread {
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            Folders.init(this)
            Native.setUp(target, "build")
            val ok = Native.compile()
            reply.send(Message.obtain(null, if (ok) DONE else PARTLY))
        }.start()
        return true
    }

    override fun onUnbind(intent: Intent?): Boolean {
        // Nobody waits any more: everything is written, and its memory is worth more than the process.
        Process.killProcess(Process.myPid())
        return false
    }

    companion object {
        private const val TARGET = "target"
        private const val DONE = 1
        private const val PARTLY = 2
        private const val LONGEST = 15 * 60_000L

        /** True if everything was compiled. */
        suspend fun compile(context: Context, target: File): Boolean = withTimeoutOrNull(LONGEST) { ask(context, target) } ?: false

        @OptIn(ExperimentalCoroutinesApi::class)
        private suspend fun ask(context: Context, target: File): Boolean = suspendCancellableCoroutine { waiting ->
            lateinit var connection: ServiceConnection
            var bound = false
            fun end(ok: Boolean) {
                if (bound) {
                    bound = false
                    context.unbindService(connection)
                }
                if (waiting.isActive) waiting.resume(ok)
            }
            val answers = Messenger(Handler(Looper.getMainLooper()) { end(it.what == DONE); true })
            connection = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName, service: IBinder) {
                    val message = Message.obtain(null, 0)
                    message.data = Bundle().apply { putString(TARGET, target.path) }
                    message.replyTo = answers
                    runCatching { Messenger(service).send(message) }.onFailure { end(false) }
                }

                override fun onServiceDisconnected(name: ComponentName) = end(false)
                override fun onNullBinding(name: ComponentName) = end(false)
            }
            Handler(Looper.getMainLooper()).post {
                bound = context.bindService(Intent(context, BuildService::class.java), connection, Context.BIND_AUTO_CREATE)
                if (!bound) end(false)
            }
            waiting.invokeOnCancellation { Handler(Looper.getMainLooper()).post { end(false) } }
        }
    }
}
