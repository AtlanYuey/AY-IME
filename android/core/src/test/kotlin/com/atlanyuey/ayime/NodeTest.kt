package com.atlanyuey.ayime

import com.atlanyuey.ayime.ai.AiData
import com.atlanyuey.ayime.ai.AiService
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.sync.*
import com.atlanyuey.ayime.sync.GoogleDrive
import com.atlanyuey.ayime.sync.PhoneGoogle
import com.sun.net.httpserver.HttpServer
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Whole devices, without Android: they pair, talk and use a cloud storage as the real ones do. */
class NodeTest {
    @get:Rule val folder = TemporaryFolder()

    private class Memory : KeyPlace {
        var data: ByteArray? = null
        override fun read() = data
        override fun write(data: ByteArray) { this.data = data }
        override fun delete() { data = null }
    }

    private val network = ConcurrentHashMap<String, Int>()
    private val devices = ArrayList<Device>()

    /** [words]: code, word, uses; merged as librime does it. */
    private inner class Device(name: String, kind: String = "phone") : SyncHome {
        val dir: File = folder.newFolder(name)
        val thread = Executors.newSingleThreadExecutor { Thread(it, name) }.asCoroutineDispatcher()
        val scope = CoroutineScope(thread + SupervisorJob())
        val store = SyncStore(File(dir, "sync.json"), Memory(), name, kind)
        val log = ClipLog()
        var board = ""
        val words = HashMap<String, Int>()
        val settings = object : SettingsPlace {
            override var now = AYSettings()
            override var written = 0L
            override fun change(body: (AYSettings) -> AYSettings): AYSettings {
                now = body(now)
                written = System.currentTimeMillis()
                return now
            }
        }
        val ai = object : AiPlace {
            override var now = AiData()
            override fun change(body: (AiData, Long) -> AiData) = body(now, System.currentTimeMillis()).also { now = it }
        }
        val clouds = CloudStore(Memory(), File(dir, "cloud").apply { mkdirs() })
        override val setup = Setup(settings, ai, clouds, store, File(dir, "settings-log.json"), kind)
        override val files = SnapshotFiles(File(dir, "user").apply { mkdirs() })
        var hasAccount = false
        val node = SyncNode(store, this, scope)

        init {
            File(dir, "user/installation.yaml").writeText("installation_id: \"$name\"\nsync_dir: \"elsewhere\"\n")
            devices += this
        }

        override fun <T> clips(body: (ClipLog) -> T): T = body(log)
        override fun take(clips: List<Clip>): Boolean = log.take(clips, System.currentTimeMillis()).also { if (it) log.forBoard(store.me)?.let { c -> board = c.text } }
        override fun setAccount(any: Boolean) { hasAccount = any }
        override val canMerge get() = true

        override suspend fun mergeWords(): Boolean {
            files.beforeMerge()
            val waiting = files.waiting()
            for (f in waiting.keys) for (row in CloudWords.fromSnapshot(f.readBytes())!!.rows) {
                if (kotlin.math.abs(row.commits) > kotlin.math.abs(words[row.key] ?: 0)) words[row.key] = row.commits
            }
            files.merged(waiting)
            val own = File(dir, "user/sync/${files.installationId()}").apply { mkdirs() }
            File(own, SnapshotFiles.WORDS).writeBytes(CloudWords(words.map { CloudRow(it.key, it.value, 1.0) }, 10.0).snapshot("x"))
            files.afterMerge()
            return true
        }

        override suspend fun find(service: String) = network[service]?.let { InetSocketAddress("127.0.0.1", it) }
        override fun announce(service: String, port: Int) { if (port == 0) network.remove(store.me) else network[service] = port }
        override fun addresses() = listOf("127.0.0.1")
        override val routes: List<() -> Socket> get() = listOf(::Socket, ::Socket)

        fun <T> on(body: suspend () -> T): T = runBlocking(thread) { body() }
        fun copy(text: String) = on {
            log.copied(SyncCrypto.clipId(text), text, store.me, true, System.currentTimeMillis())
            node.push(clips = true)
        }
    }

    @After fun end() {
        for (d in devices) {
            d.on { d.node.stop() }
            d.scope.cancel()
            d.thread.close()
        }
    }

    private fun until(what: String, seconds: Int = 15, done: () -> Boolean) = runBlocking {
        val end = System.currentTimeMillis() + seconds * 1000
        while (!done()) {
            if (System.currentTimeMillis() > end) throw AssertionError("never happened: $what; " + devices.joinToString { "${it.store.now.deviceName}: ${it.node.status.value} ${it.store.now.wordsError}" })
            delay(30)
        }
    }

    private fun code(d: Device): PairingLink = runBlocking {
        d.on { d.node.start(AYSettings.Sync()) }
        PairingLink.parse(d.on { d.node.offerPairing() }!!)!!
    }

    private fun join(new: Device, member: Device) {
        val link = code(member)
        new.on { new.node.pair(link, 2000) }
        new.on { new.node.start(AYSettings.Sync()) }
    }

    private fun online(d: Device, vararg others: Device) = others.all { d.node.status.value[it.store.me] == SyncNode.Status.Online }

    @Test fun group() {
        val a = Device("Pixel")
        val b = Device("Tab", "pad")
        val c = Device("Old")
        a.words["ni hao\t你好"] = 5
        a.settings.change { it.copy(input = it.input.copy(traditional = true)) }
        b.words["yue ying\t月影"] = 3
        b.ai.change { d, now -> d.save(AiService("s1", "custom", "Mine", "https://example.com/v1", "m", "key"), now) }
        join(b, a)
        until("a and b are connected") { online(a, b) && online(b, a) }
        until("settings and services") { b.settings.now.input.traditional && a.ai.now.visible.any { it.key == "key" } }
        until("words both ways") { b.words["ni hao\t你好"] == 5 && a.words["yue ying\t月影"] == 3 }
        a.on { a.words["xin\t新"] = 1 }
        a.on { a.node.requestWords() }
        until("a new word when asked") { b.words["xin\t新"] == 1 }

        // The third joins at b only, and is connected to both.
        join(c, b)
        until("all are connected") { online(a, b, c) && online(b, a, c) && online(c, a, b) }
        assertEquals(3, a.store.group.members.size)

        val started = System.currentTimeMillis()
        a.copy("从 Pixel 复制")
        until("the copied text everywhere") { b.board == "从 Pixel 复制" && c.board == "从 Pixel 复制" }
        assertTrue("took ${System.currentTimeMillis() - started} ms", System.currentTimeMillis() - started < 3000)
        c.copy("第二条")
        until("and back") { a.board == "第二条" && b.board == "第二条" }

        a.on { a.node.rename(c.store.me, "旧手机") }
        until("a name for c") { c.store.now.deviceName == "旧手机" && b.store.group.label(c.store.me) == "旧手机" }

        a.on { a.node.remove(c.store.me) }
        until("c is out") { c.store.group.peers.all { it.refused } && b.store.group.peers.map { it.id } == listOf(a.store.me) }

        // b leaves by itself and is another device afterwards.
        val before = b.store.me
        b.on { b.node.leave() }
        until("b is out") { a.store.group.isEmpty }
        assertTrue(b.store.me != before && b.store.group.isEmpty)
    }

    /** Several devices send words at the same time, one of them over two connections, and while librime merges. */
    @Test fun wordFiles() {
        val user = folder.newFolder("files")
        File(user, "installation.yaml").writeText("installation_id: \"me\"\n")
        val files = SnapshotFiles(user)
        fun rows(from: Int, to: Int) = CloudWords((from until to).map { CloudRow("ci\t词$it", 1, 1.0) }, 10.0).snapshot("x")
        val threads = (0 until 8).map { t ->
            Thread { for (i in 0 until 40) files.store(listOf(DictFile(SnapshotFiles.WORDS, rows(t * 1000, t * 1000 + i + 1))), if (t < 2) "a" else "d$t") }
        }
        val errors = ConcurrentHashMap<String, Int>()
        threads.forEach { it.setUncaughtExceptionHandler { _, e -> errors[e.toString()] = 1 }; it.start() }
        val seen = HashSet<String>()
        fun merge() {
            val waiting = files.waiting()
            for (f in waiting.keys) for (row in CloudWords.fromSnapshot(f.readBytes())!!.rows) seen += row.key
            Thread.sleep(3)
            files.merged(waiting)
        }
        while (threads.any { it.isAlive }) merge()
        merge()
        assertEquals("{}", errors.toString())
        assertEquals(8 * 40, seen.size)
        assertTrue(files.others().isEmpty())
    }

    /** a and c never met and b, who introduced them, is off. */
    @Test fun introduction() {
        val a = Device("A")
        val b = Device("B")
        val c = Device("C")
        join(b, a)
        until("a and b") { online(a, b) && online(b, a) }
        a.on { a.node.stop() }
        join(c, b)
        until("b and c") { online(b, c) && online(c, b) }
        b.on { b.node.stop() }
        assertEquals(1, a.store.group.peers.size)
        a.on { a.node.start(AYSettings.Sync()) }
        until("a lets c in", 20) { a.store.group.peers.size == 2 && online(c, a) }
    }

    @Test fun refusals() {
        val a = Device("A")
        val b = Device("B")
        val link = code(a)
        a.on { a.node.endPairing() }
        val late = runCatching { b.on { b.node.pair(link, 500) } }.exceptionOrNull()
        assertTrue("$late", late is SyncError)
        a.on { a.node.start(AYSettings.Sync()) }
        assertTrue("$late", b.store.group.isEmpty)
        val mine = code(a)
        val own = runCatching { a.on { a.node.pair(mine) } }.exceptionOrNull()
        assertTrue("$own", own is SyncError.Words)
    }

    // ---- the cloud

    private class Dav {
        val files = ConcurrentHashMap<String, ByteArray>()
        val server: HttpServer = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        var hasFolder = false
        var requests = 0
        val url get() = "http://127.0.0.1:${server.address.port}/dav"

        init {
            server.executor = Executors.newCachedThreadPool()
            server.createContext("/") { x ->
                requests++
                val name = x.requestURI.path.substringAfterLast('/')
                val body = x.requestBody.readBytes()
                fun answer(status: Int, data: ByteArray = ByteArray(0)) {
                    x.sendResponseHeaders(status, if (data.isEmpty()) -1 else data.size.toLong())
                    if (data.isNotEmpty()) x.responseBody.write(data)
                    x.close()
                }
                if (x.requestHeaders.getFirst("Authorization") != "Basic bWU6cHc=") return@createContext answer(401)
                when (x.requestMethod) {
                    "PROPFIND" -> if (!hasFolder) answer(404) else answer(207, buildString {
                        append("<?xml version=\"1.0\"?><D:multistatus xmlns:D=\"DAV:\"><D:response><D:href>/dav/AY-IME/</D:href></D:response>")
                        for ((n, d) in files) append("<D:response><D:href>/dav/AY-IME/$n</D:href><D:propstat><D:prop><D:getetag>\"${d.contentHashCode()}\"</D:getetag></D:prop></D:propstat></D:response>")
                        append("</D:multistatus>")
                    }.encodeToByteArray())
                    "MKCOL" -> { hasFolder = true; answer(201) }
                    "GET" -> files[name]?.let { answer(200, it) } ?: answer(404)
                    "PUT" -> { files[name] = body; answer(201) }
                    "DELETE" -> { files.remove(name); answer(204) }
                    else -> answer(405)
                }
            }
            server.start()
        }
    }

    private val client = HttpClient.newBuilder().version(HttpClient.Version.HTTP_1_1).build()
    private val http = CloudHttp { method, url, headers, body ->
        withContext(Dispatchers.IO) {
            val request = HttpRequest.newBuilder(URI(url)).method(method, if (body == null) HttpRequest.BodyPublishers.noBody() else HttpRequest.BodyPublishers.ofByteArray(body))
            for ((n, v) in headers) request.header(n, v)
            val answer = client.send(request.build(), HttpResponse.BodyHandlers.ofByteArray())
            CloudHttp.Answer(answer.statusCode(), answer.body())
        }
    }

    private fun Device.round(asked: Boolean = true): Boolean = runBlocking {
        val account = clouds.now.active.first()
        CloudRound(clouds, setup, account, account.open(http)!!).run(asked, files, store.now.deviceName) { mergeWords() }
    }

    private fun Device.connect(dav: Dav, password: String = "") = runBlocking {
        CloudSetup(clouds, setup, store, http).connect(CloudAccount("webdav", url = dav.url, user = "me", pass = "pw"), password)
    }

    @Test fun cloud() {
        val dav = Dav()
        try {
            val a = Device("A")
            val b = Device("B")
            a.words["ni hao\t你好"] = 5
            a.settings.change { it.copy(input = it.input.copy(traditional = true)) }
            assertEquals("auth", (runCatching { runBlocking { CloudSetup(a.clouds, a.setup, a.store, http).connect(CloudAccount("webdav", url = dav.url, user = "me", pass = "no")) } }.exceptionOrNull() as? CloudProblem)?.code)
            assertEquals(CloudSetup.Answer.CONNECTED, a.connect(dav))
            a.round()
            assertEquals(2, dav.files.size)   // .cfg and .all
            assertTrue(dav.files.values.none { "你好" in it.decodeToString() })

            assertEquals(CloudSetup.Answer.NEEDS_PASSWORD, b.connect(dav))
            assertEquals("password", (runCatching { b.connect(dav, CloudPassword.make()) }.exceptionOrNull() as? CloudProblem)?.code)
            assertEquals("password-typo", (runCatching { b.connect(dav, "ABC") }.exceptionOrNull() as? CloudProblem)?.code)
            assertEquals(CloudSetup.Answer.CONNECTED, b.connect(dav, CloudPassword.shown(a.clouds.now.live.first().password).lowercase()))
            b.words["yue ying\t月影"] = 2
            assertTrue(b.round())
            assertEquals(5, b.words["ni hao\t你好"])
            assertTrue(b.settings.now.input.traditional)
            assertEquals("the same storage makes one group", listOf(a.store.me), b.store.group.peers.map { it.id })
            assertTrue(a.round())
            assertEquals(2, a.words["yue ying\t月影"])
            assertEquals(listOf(b.store.me), a.store.group.peers.map { it.id })
            assertNotNull(a.clouds.memory(a.clouds.now.live.first()).devices.values.firstOrNull { it.name == "B" })

            // A word deleted here goes there, too; and nothing is sent when nothing changed.
            a.words["ni hao\t你好"] = -5
            a.round()
            b.round()
            assertTrue("${b.words}", b.words["ni hao\t你好"]!! < 0)
            a.round(false); b.round(false)
            val before = dav.requests
            a.round(false)
            assertEquals(1, dav.requests - before)

            // Switched off on one device: the other one hears of it in the storage.
            runBlocking { CloudSetup(a.clouds, a.setup, a.store, http).disconnect(a.clouds.now.live.first().slot)!!() }
            b.round(false)
            assertTrue(b.clouds.now.live.isEmpty())
        } finally {
            dav.server.stop(0)
        }
    }

    /** Signed in with the services of the phone: no client, no lasting token, and who else gets to know it. */
    @Test fun google() {
        val good = mutableSetOf("first", "second")
        val asked = ArrayList<String>()
        val drive = CloudHttp { method, url, headers, body ->
            fun answer(status: Int, text: String) = CloudHttp.Answer(status, text.encodeToByteArray())
            when {
                url == "https://oauth2.googleapis.com/token" -> if ("refresh_token=lasting" in body!!.decodeToString()) answer(200, """{"access_token":"second","expires_in":3599}""") else answer(400, "{}")
                headers["Authorization"]?.removePrefix("Bearer ") !in good -> answer(401, "{}")
                "/about" in url -> answer(200, """{"user":{"emailAddress":"me@example.com"}}""")
                method == "GET" -> answer(200, """{"files":[]}""")
                else -> answer(500, "{}")
            }
        }
        val a = Device("A")
        val b = Device("B")
        try {
            assertEquals("play", (runCatching { runBlocking { CloudAccount("gdrive", client = GoogleDrive.PHONE, email = "me@example.com").open(drive)!!.list() } }.exceptionOrNull() as? CloudProblem)?.code)
            GoogleDrive.phone = object : PhoneGoogle {
                override suspend fun token(email: String, rejected: String): String {
                    asked += "$email/$rejected"
                    return if (rejected.isEmpty()) "old" else "second"
                }
                override suspend fun revoke(email: String) { asked += "revoke $email" }
            }
            fun Device.signIn() = runBlocking { CloudSetup(clouds, setup, store, drive).connect(GoogleDrive.signedIn(drive, "first")) }
            assertEquals(CloudSetup.Answer.CONNECTED, a.signIn())
            val account = a.clouds.now.active.single()
            assertEquals("me@example.com", account.email)
            assertEquals("a token that is no longer taken is traded once", listOf("me@example.com/", "me@example.com/old"), asked)
            b.setup.heard(a.setup.told(AYSettings.Sync()), AYSettings.Sync())
            assertEquals("another phone takes it over", account, b.clouds.now.active.single())

            // The same account from a computer serves all devices, so a later sign-in here does not replace it.
            val shared = CloudAccount("gdrive", account.modified + 5, client = "c", refresh = "lasting", email = account.email, password = account.password)
            b.clouds.update { it.put(shared) }
            b.signIn()
            assertEquals("lasting", b.clouds.now.active.single().refresh)
            b.clouds.update { it.put(shared.copy(modified = account.modified + 9, refresh = "taken back")) }
            b.signIn()
            assertEquals(GoogleDrive.PHONE, b.clouds.now.active.single().client)

            asked.clear()
            runBlocking { CloudSetup(a.clouds, a.setup, a.store, drive).disconnect(account.slot)!!() }
            assertEquals(listOf("revoke me@example.com"), asked)
        } finally {
            GoogleDrive.phone = null
        }
    }

    /** What an iPhone or a computer says has more in it than this edition understands, and less. */
    @Test fun setup() {
        val a = Device("A")
        val heard = parseObject("""{"ok":true,"services":[{"id":"x","provider":"openai","name":"O","key":"k","modified":1700000000000.0}],"prefs":{"service":"x","target":"ja","modified":1700000000000.0},
            "clouds":[{"kind":"icloud","password":"${CloudPassword.make()}","modified":1700000000000.0},{"kind":"webdav","url":"http://evil.example","modified":5,"password":"x"}],
            "settings":{"input.traditional":{"v":true,"t":1700000000000},"ios:appearance.fontWeight":{"v":500,"t":1700000000000},"new.thing":{"v":1,"t":1700000000000}},"av":17.0}""")!!
        a.setup.heard(heard, AYSettings.Sync())
        assertEquals("ja", a.ai.now.prefs.target)
        assertEquals(listOf("icloud"), a.clouds.now.live.map { it.kind })
        assertTrue("there is no way into iCloud", a.clouds.now.active.isEmpty())
        assertTrue(a.settings.now.input.traditional && a.settings.now.appearance.fontWeight == 500)
        val told = a.setup.told(AYSettings.Sync())
        assertTrue("$told", "new.thing" in told.obj("settings")!! && told.list("clouds").size == 1)
        assertTrue(a.setup.told(AYSettings.Sync(ai = false, settings = false, dictionary = false)).isEmpty())
    }
}
