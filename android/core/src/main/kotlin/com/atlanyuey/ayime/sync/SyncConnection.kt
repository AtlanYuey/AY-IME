package com.atlanyuey.ayime.sync

import java.io.DataInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

sealed class SyncError(message: String) : Exception(message) {
    class NotPaired : SyncError("还没有添加其他设备")
    class Unreachable : SyncError("找不到。请确认它开着，并与这台设备在同一个网络里。")

    /** Android does not let the app talk to devices in the network. */
    class Permission : SyncError("没有「本地网络」权限。请在系统设置里为月影输入法打开它。")
    class Rejected(val code: String) : SyncError(
        when (code) {
            "unpaired" -> "它还不认识这台设备，组里有别的设备在线时会自动介绍"
            "removed" -> "这台设备已被移出设备组，要扫码重新加入"
            "no-pairing" -> "二维码已失效，请重新生成"
            "busy" -> "它暂时拒绝连接，请稍后再试"
            else -> "它拒绝了连接（$code）"
        },
    )

    /** A clear answer; the connection goes on. */
    class Server(val code: String) : SyncError(if (code == "disabled") "它关闭了这项同步" else "同步失败（$code）")

    /** In words, from the other device or for the user. */
    class Words(text: String) : SyncError(text)
    class Protocol : SyncError("数据校验失败，请重新配对")
    class Closed : SyncError("连接已断开")
}

/** One member of the group vouches for a device to another one (docs/SYNC.md, 介绍信). */
data class Ticket(val by: String, val joined: Long, val mac: ByteArray) {
    fun toJson(): JsonObject = buildJsonObject {
        put("by", by)
        put("joined", joined)
        put("mac", SyncCrypto.base64(mac))
    }

    override fun equals(other: Any?) = other is Ticket && by == other.by && joined == other.joined && mac.contentEquals(other.mac)
    override fun hashCode() = mac.contentHashCode()

    companion object {
        fun from(o: JsonObject?): Ticket? {
            val mac = SyncCrypto.unbase64(o?.text("mac"))?.takeIf { it.size == 32 } ?: return null
            return Ticket(o?.text("by") ?: return null, o.time("joined"), mac)
        }
    }
}

/** One encrypted connection to another device (docs/SYNC.md). */
class SyncConnection private constructor(private val socket: Socket) {
    private var sendKey = ByteArray(0)
    private var receiveKey = ByteArray(0)
    private var sent = 0L
    private var received = 0L
    private val turn = Mutex()
    private val input by lazy { DataInputStream(socket.getInputStream().buffered(1 shl 16)) }

    /** Who connects to whom, and with which key. */
    class Link(
        val me: String, val peer: String, val key: ByteArray, val pairing: Boolean = false,
        /** For a member that may never have heard of this device: who it is, and who vouches for it. */
        val member: Member? = null, val ticket: Ticket? = null,
    )

    class Hello(val id: String, val pair: Boolean, val isMember: Boolean, val member: Member?, val ticket: Ticket?)

    fun close() {
        runCatching { socket.close() }
    }

    /** Runs [body] where it may wait; a connection that takes too long, or that nobody wants any more, is
     *  closed, which ends the waiting. */
    private suspend fun <T> waiting(milliseconds: Long, body: () -> T): T = try {
        withTimeout(milliseconds) {
            suspendCancellableCoroutine { done ->
                done.invokeOnCancellation { close() }
                threads.execute {
                    runCatching(body).fold({ done.resume(it) }, { done.resumeWithException(it) })
                }
            }
        }
    } catch (_: TimeoutCancellationException) {
        throw SyncError.Closed()
    } catch (e: SyncError) {
        throw e
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        throw if (isDenied(e)) SyncError.Permission() else SyncError.Closed()
    }

    // ---- frames

    private fun send(data: ByteArray) {
        if (data.size > MAX_FRAME) throw SyncError.Protocol()
        val n = data.size
        val frame = ByteArray(4 + n)
        for (i in 0..3) frame[i] = (n ushr (24 - 8 * i)).toByte()
        data.copyInto(frame, 4)
        socket.getOutputStream().run {
            write(frame)
            flush()
        }
    }

    private fun receive(most: Int): ByteArray {
        val size = input.readInt()
        if (size !in 1..most) throw SyncError.Protocol()
        // Whoever claims a large size has to send it before it costs memory.
        val out = java.io.ByteArrayOutputStream(minOf(size, 1 shl 16))
        val chunk = ByteArray(minOf(size, 1 shl 16))
        while (out.size() < size) {
            val n = input.read(chunk, 0, minOf(chunk.size, size - out.size()))
            if (n < 0) throw IOException("closed")
            out.write(chunk, 0, n)
        }
        return out.toByteArray()
    }

    private fun write(o: JsonObject) = send(SyncCrypto.encrypt(o.toString().encodeToByteArray(), sendKey, SyncCrypto.frameNonce(sent++)))

    private fun read(): JsonObject {
        val plain = SyncCrypto.decrypt(receive(MAX_FRAME), receiveKey, SyncCrypto.frameNonce(received++)) ?: throw SyncError.Protocol()
        return parseObject(plain) ?: throw SyncError.Protocol()
    }

    // ---- requests

    suspend fun request(o: JsonObject, seconds: Int = 20): JsonObject = turn.withLock {
        val answer = try {
            waiting(seconds * 1000L) {
                write(o)
                read()
            }
        } catch (e: SyncError) {
            close()
            throw e
        }
        when (answer.flag("ok")) {
            true -> answer
            false -> throw answer.text("message")?.takeIf { it.isNotEmpty() }?.let { SyncError.Words(it) } ?: SyncError.Server(answer.text("error") ?: "error")
            null -> {
                close()
                throw SyncError.Protocol()
            }
        }
    }

    suspend fun nextRequest(): JsonObject = waiting(120_000) { read() }
    suspend fun answer(o: JsonObject) = waiting(60_000) { write(o) }

    // ---- handshake

    private suspend fun greet(link: Link, milliseconds: Long) = waiting(milliseconds) {
        val nonce = SyncCrypto.random(16)
        send(buildJsonObject {
            put("v", 1)
            put("op", "hello")
            put("id", link.me)
            put("nonce", SyncCrypto.base64(nonce))
            put("pair", link.pairing)
            if (!link.pairing) put("m", 1)
            if (link.ticket != null && link.member != null) {
                put("member", link.member.toJson())
                put("intro", link.ticket.toJson())
            }
        }.toString().encodeToByteArray())
        val reply = parseObject(receive(MAX_HELLO)) ?: throw SyncError.Protocol()
        reply.text("error")?.let { throw SyncError.Rejected(if (reply.flag("removed") == true) "removed" else it) }
        val theirs = SyncCrypto.unbase64(reply.text("nonce"))
        if (reply.number("v") != 1.0 || reply.text("id") != link.peer || theirs?.size != 16) throw SyncError.Protocol()
        val (mine, other) = SyncCrypto.sessionKeys(link.key, nonce, theirs)
        sendKey = mine
        receiveKey = other
    }

    companion object {
        const val MAX_FRAME = 64 * 1024 * 1024 + 16
        private const val MAX_HELLO = 4096
        private val threads = Executors.newCachedThreadPool { Thread(it, "sync").apply { isDaemon = true } }

        /** Android 17 refuses connections in the local network without the permission for it. */
        private fun isDenied(e: Exception): Boolean = generateSequence<Throwable>(e) { it.cause }.any { "EPERM" in it.message.orEmpty() || "EACCES" in it.message.orEmpty() }

        /** Somewhere a device may be found: an address, known or still to be looked up. */
        class Place(val delay: Long = 0, val address: suspend () -> InetSocketAddress?)

        /** Tries every place at once, over every one of [routes]. The first that completes the handshake
         *  wins: a computer may be on several networks, and another machine can have one of its addresses on
         *  ours. */
        suspend fun open(link: Link, places: List<Place>, milliseconds: Long, routes: List<() -> Socket> = listOf(::Socket)): SyncConnection = coroutineScope {
            val results = Channel<Result<SyncConnection>?>(Channel.UNLIMITED)
            val attempts = launch {
                for (place in places) routes.forEachIndexed { i, route ->
                    launch {
                        delay(place.delay + 300 * i)
                        results.trySend(runCatching { attempt(link, place, route, milliseconds) })
                    }
                }
            }
            var failure: Throwable = SyncError.Unreachable()
            var left = places.size * routes.size
            var found: SyncConnection? = null
            var clock: Job? = null
            try {
                while (left > 0 && found == null) {
                    val result = results.receive() ?: break
                    left--
                    result.onSuccess { found = it }.onFailure { e ->
                        // A clear answer from the device; another address can still do better, but soon.
                        if (e is SyncError.Rejected) {
                            if (failure !is SyncError.Rejected) clock = launch { delay(1000); results.trySend(null) }
                            failure = e
                        } else if (e is SyncError.Permission && failure is SyncError.Unreachable) {
                            failure = e
                        }
                    }
                }
            } finally {
                attempts.cancel()
                clock?.cancel()
            }
            attempts.cancelAndJoin()
            while (true) (results.tryReceive().getOrNull() ?: break).onSuccess { if (found == null) found = it else it.close() }
            found ?: throw failure
        }

        private suspend fun attempt(link: Link, place: Place, route: () -> Socket, milliseconds: Long): SyncConnection {
            val address = withTimeoutOrNull(milliseconds) { place.address() } ?: throw SyncError.Unreachable()
            val conn = SyncConnection(route())
            try {
                conn.waiting(milliseconds + 500) {
                    conn.socket.tcpNoDelay = true
                    conn.socket.connect(address, milliseconds.toInt())
                }
                conn.greet(link, milliseconds)
                return conn
            } catch (e: Throwable) {
                conn.close()
                throw e
            }
        }

        /** Another device connected to this one. [choose] gives the key for it, or throws why there is none. */
        suspend fun accept(socket: Socket, me: String, choose: suspend (Hello) -> ByteArray): Pair<SyncConnection, Hello> {
            val conn = SyncConnection(socket)
            try {
                socket.tcpNoDelay = true
                val first = conn.waiting(5000) { parseObject(conn.receive(MAX_HELLO)) } ?: throw SyncError.Protocol()
                val id = first.text("id").orEmpty()
                val theirs = SyncCrypto.unbase64(first.text("nonce"))
                if (first.number("v") != 1.0 || first.text("op") != "hello" || !Member.isValidId(id) || theirs?.size != 16) throw SyncError.Protocol()
                val hello = Hello(id, first.flag("pair") == true, first.number("m") == 1.0, Member.from(first["member"]), Ticket.from(first.obj("intro")))
                val key = try {
                    choose(hello)
                } catch (e: SyncError.Rejected) {
                    conn.waiting(5000) {
                        conn.send(buildJsonObject {
                            put("error", if (e.code == "removed") "unpaired" else e.code)
                            if (e.code == "removed") put("removed", true)
                        }.toString().encodeToByteArray())
                    }
                    throw e
                }
                val nonce = SyncCrypto.random(16)
                val (other, mine) = SyncCrypto.sessionKeys(key, theirs, nonce)
                conn.sendKey = mine
                conn.receiveKey = other
                conn.waiting(5000) {
                    conn.send(buildJsonObject {
                        put("v", 1)
                        put("id", me)
                        put("nonce", SyncCrypto.base64(nonce))
                    }.toString().encodeToByteArray())
                }
                return conn to hello
            } catch (e: Throwable) {
                conn.close()
                throw e
            }
        }
    }
}
