package com.atlanyuey.ayime.ai

import com.atlanyuey.ayime.Web
import com.atlanyuey.ayime.sync.json
import com.atlanyuey.ayime.sync.list
import com.atlanyuey.ayime.sync.obj
import com.atlanyuey.ayime.sync.text
import java.io.IOException
import java.util.Collections
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** [detail]: what the service itself said, if anything. */
class AiFailure(override val message: String, val detail: String = "") : Exception(message) {
    companion object {
        fun http(status: Int, detail: String) = AiFailure(
            when (status) {
                401 -> "密钥不正确"
                402 -> "账户余额不足"
                403 -> "没有使用权限"
                404 -> "地址或模型不存在"
                413 -> "内容太长"
                429 -> "请求太频繁，或额度已用完"
                in 300..399 -> "地址不正确"
                in 500..999 -> "服务暂时不可用"
                else -> "服务返回错误 $status"
            },
            detail,
        )
    }
}

/** Talks to one service through the OpenAI-compatible chat interface that all of them offer. */
object AiClient {
    const val MAX_TEXT = 12_000
    private val type = "application/json".toMediaType()

    /** Models that refused the fields which turn thinking off. */
    private val plain = Collections.synchronizedSet(HashSet<String>())

    // ---- translation

    suspend fun translate(text: String, service: AiService, target: String, catalog: AiCatalog = AiStore.catalog): String {
        if (text.toByteArray().size > MAX_TEXT) throw AiFailure("内容太长")
        AiUrl.problem(service.url)?.let { throw AiFailure(it) }
        val host = AiUrl.host(service.url).orEmpty()
        var model = service.model.trim()
        if (host == "generativelanguage.googleapis.com") model = model.removePrefix("models/")
        if (model.isEmpty()) throw AiFailure("还没有选择模型")

        fun message(role: String, content: String) = buildJsonObject { put("role", role); put("content", content) }
        val body = buildJsonObject {
            put("model", model)
            put("messages", buildJsonArray { add(message("system", catalog.systemPrompt(target))); add(message("user", text)) })
            put("stream", false)
            if (host == "api.anthropic.com") put("max_tokens", 4096)   // required there
        }
        // Current models think before they answer unless told otherwise, which makes a short translation
        // slow and expensive. A model that refuses the switch is asked without it.
        val identity = service.url + "\n" + model
        val light = if (identity in plain) JsonObject(emptyMap()) else catalog.lightOptions(host, model)
        var retried = false
        var withdrew = false
        while (true) {
            val request = request(service.url + "/chat/completions").header("Accept", "application/json")
            if (service.key.isNotEmpty()) request.header("Authorization", "Bearer ${service.key}")
            val full = if (withdrew) body else JsonObject(body + light)
            val (status, data, wait) = send(request.post(full.toString().encodeToByteArray().toRequestBody(type)).build(), 60)
            if (light.isNotEmpty() && !withdrew && (status == 400 || status == 422)) {
                withdrew = true
                continue
            }
            if (!retried && (status == 429 || status in 500..504)) {
                retried = true   // usually momentary
                delay(((wait ?: 0.8).coerceIn(0.3, 3.0) * 1000).toLong())
                continue
            }
            if (status !in 200..299) throw AiFailure.http(status, serviceMessage(data))
            if (withdrew) plain += identity
            return answer(data, text)
        }
    }

    private fun parse(data: ByteArray): JsonElement? = runCatching { json.parseToJsonElement(data.decodeToString()) }.getOrNull()

    private fun answer(data: ByteArray, source: String): String {
        val choice = (parse(data) as? JsonObject)?.list("choices")?.firstOrNull() as? JsonObject
            ?: throw AiFailure("看不懂服务的回答", serviceMessage(data))
        val message = choice.obj("message")
        val content = clean(message?.text("content") ?: message?.list("content").orEmpty().mapNotNull { (it as? JsonObject)?.text("text") }.joinToString(""), source)
        when (choice.text("finish_reason")) {
            "content_filter" -> throw AiFailure("服务拒绝翻译这段内容")
            "length" -> throw AiFailure("译文太长，没有写完")
        }
        if (content.isEmpty()) throw AiFailure("服务没有给出译文")
        return content
    }

    fun clean(answer: String, source: String): String {
        var text = answer.trim()
        // Some reasoning models put their thoughts in front of the answer.
        if (text.startsWith("<think>")) text = text.substringAfter("</think>", "").trim()
        // Quotation marks around everything, although the text had none.
        if (text.length <= 2 || source.firstOrNull()?.let { it in "\"“「" } == true) return text
        for ((open, close) in listOf('"' to '"', '“' to '”', '「' to '」')) {
            if (text.first() != open || text.last() != close) continue
            val inner = text.substring(1, text.length - 1)
            if (open !in inner) return inner.trim()
        }
        return text
    }

    // ---- models

    private val others = listOf(
        "embed", "rerank", "whisper", "tts", "dall-e", "image", "moderation", "transcribe", "realtime",
        "audio", "video", "sora", "veo", "imagen", "speech", "-asr", "bge-",
    )

    /** What a service offers, without the models that cannot translate text. */
    suspend fun models(base: String, key: String): List<String> {
        AiUrl.problem(base)?.let { throw AiFailure(it) }
        val anthropic = AiUrl.host(base) == "api.anthropic.com"
        val request = request(base + "/models" + if (anthropic) "?limit=1000" else "").header("Accept", "application/json")
        if (anthropic) request.header("anthropic-version", "2023-06-01")
        if (key.isNotEmpty()) if (anthropic) request.header("x-api-key", key) else request.header("Authorization", "Bearer $key")
        val (status, data) = send(request.build(), 20)
        if (status !in 200..299) throw AiFailure.http(status, serviceMessage(data))
        val answer = parse(data) ?: throw AiFailure("这个服务没有提供模型列表")
        val list = answer as? JsonArray ?: (answer as? JsonObject)?.let { o -> o.list("data").ifEmpty { o.list("models") } }.orEmpty()
        return list.mapNotNull { item ->
            val id = ((item as? JsonPrimitive)?.content ?: (item as? JsonObject)?.let { it.text("id") ?: it.text("name") }).orEmpty().removePrefix("models/")
            id.takeIf { it.isNotEmpty() && it.length <= 200 && others.none(it.lowercase()::contains) }
        }.distinct().sortedBy { it.lowercase() }
    }

    // ---- transport

    private fun request(url: String): Request.Builder = try {
        Request.Builder().url(url)
    } catch (_: IllegalArgumentException) {
        throw AiFailure("地址不正确")
    }

    private data class Answer(val status: Int, val data: ByteArray, val wait: Double?)

    private suspend fun send(request: Request, seconds: Long): Answer = try {
        Web.send(request, seconds) { Answer(it.code, it.body.bytes(), it.header("Retry-After")?.toDoubleOrNull()) }
    } catch (e: IOException) {
        throw AiFailure(Web.explain(e))
    }

    private fun serviceMessage(data: ByteArray): String {
        val answer = parse(data)
        // Gemini wraps errors in an array.
        val o = (answer as? JsonArray)?.firstOrNull() as? JsonObject ?: answer as? JsonObject ?: return ""
        val text = o.text("error") ?: o.obj("error")?.text("message") ?: o.text("message") ?: o.text("error_msg") ?: o.text("detail").orEmpty()
        return text.trim().take(200)
    }
}
