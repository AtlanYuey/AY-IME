package com.atlanyuey.ayime

import java.io.IOException
import java.io.InterruptedIOException
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** One client for everything in the web. It follows no redirects by itself: keys belong to one host. */
object Web {
    private val client by lazy {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).cookieJar(CookieJar.NO_COOKIES)
            .connectTimeout(15, TimeUnit.SECONDS).readTimeout(40, TimeUnit.SECONDS).writeTimeout(40, TimeUnit.SECONDS).build()
    }

    /** [read] runs in the background, with the answer still open. */
    suspend fun <T> send(request: Request, seconds: Long = 60, redirects: Boolean = false, read: (Response) -> T): T {
        val client = client.newBuilder().callTimeout(seconds, TimeUnit.SECONDS).followRedirects(redirects).followSslRedirects(redirects).build()
        val call = client.newCall(request)
        return suspendCancellableCoroutine { waiting ->
            waiting.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) = waiting.resumeWithException(e)

                override fun onResponse(call: Call, response: Response) {
                    val result = runCatching { response.use(read) }
                    result.fold({ waiting.resume(it) }, { waiting.resumeWithException(it) })
                }
            })
        }
    }

    fun explain(e: IOException): String = when (e) {
        is InterruptedIOException -> "等待超时"
        is SSLException -> "无法建立安全连接"
        is UnknownHostException -> "连接不上，请检查网络"
        else -> "连接不上，请检查网络"
    }
}
