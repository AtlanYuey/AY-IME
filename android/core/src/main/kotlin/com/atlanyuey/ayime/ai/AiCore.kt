package com.atlanyuey.ayime.ai

import com.atlanyuey.ayime.sync.flag
import com.atlanyuey.ayime.sync.json
import com.atlanyuey.ayime.sync.list
import com.atlanyuey.ayime.sync.obj
import com.atlanyuey.ayime.sync.text
import com.atlanyuey.ayime.sync.time
import java.net.URI
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.JsonArray

// AI translation: the catalog of providers and languages (data/ai/catalog.json, shared with the other
// editions), the user's services, and how devices agree on them (docs/SYNC.md).

@Serializable
data class AiCatalog(
    val prompt: String = "Translate the user's message into {language}. Reply with the translation alone.",
    val light: List<Light> = emptyList(),
    val groups: List<Group> = emptyList(),
    val languages: List<Language> = listOf(Language("en", "英语", "English")),
    val providers: List<Provider> = listOf(CUSTOM),
) {
    /** Fields that keep a thinking model from thinking about a short translation. */
    @Serializable
    data class Light(val host: String, val model: String = "", val body: JsonObject)

    @Serializable
    data class Group(val id: String, val name: String)

    @Serializable
    data class Language(val id: String, val name: String, val prompt: String)

    @Serializable
    data class Provider(
        val id: String, val name: String, val group: String, val url: String,
        val intl: String? = null, val search: String? = null, val icon: String? = null, val noKey: Boolean = false,
    )

    fun provider(id: String): Provider = providers.firstOrNull { it.id == id } ?: CUSTOM
    fun languageName(id: String): String = languages.firstOrNull { it.id == id }?.name ?: id
    fun systemPrompt(target: String): String = prompt.replace("{language}", languages.firstOrNull { it.id == target }?.prompt ?: target)

    fun lightOptions(host: String, model: String): JsonObject {
        val id = model.substringAfterLast('/').lowercase()
        return light.firstOrNull { it.host == host && (it.model.isEmpty() || Regex(it.model).containsMatchIn(id)) }?.body ?: JsonObject(emptyMap())
    }

    companion object {
        val CUSTOM = Provider("other", "自定义", "custom", "")
        fun parse(text: String): AiCatalog = runCatching { json.decodeFromString<AiCatalog>(text) }.getOrDefault(AiCatalog())
    }
}

/** One translation service. A removed one stays behind as a marker, so that it does not come back from
 *  another device. */
data class AiService(
    val id: String, val provider: String = "", val name: String = "", val url: String = "", val model: String = "", val key: String = "",
    val modified: Long = 0, val deleted: Boolean = false,
) {
    val isValid: Boolean
        get() {
            fun bytes(s: String) = s.toByteArray().size
            return id.isNotEmpty() && bytes(id) <= 64 &&
                (deleted || (AiUrl.problem(url) == null && bytes(key) < 4096 && bytes(name) < 512 && bytes(model) < 512))
        }

    fun toJson(): JsonObject = buildJsonObject {
        put("id", id)
        put("modified", modified)
        if (deleted) {
            put("deleted", true)
        } else {
            put("provider", provider)
            put("name", name)
            put("url", url)
            put("model", model)
            put("key", key)
        }
    }

    companion object {
        fun from(e: JsonElement?): AiService? {
            val o = e as? JsonObject ?: return null
            val id = o.text("id") ?: return null
            if (o.flag("deleted") == true) return AiService(id, modified = o.time("modified"), deleted = true)
            return AiService(
                id, o.text("provider").orEmpty(), o.text("name").orEmpty(), AiUrl.base(o.text("url").orEmpty()),
                o.text("model").orEmpty(), AiUrl.cleanKey(o.text("key").orEmpty()), o.time("modified"),
            )
        }
    }
}

data class AiPrefs(val service: String = "", val target: String = "en", val modified: Long = 0) {
    fun toJson(): JsonObject = buildJsonObject {
        put("service", service)
        put("target", target)
        put("modified", modified)
    }

    companion object {
        fun from(o: JsonObject?): AiPrefs? = o?.let { AiPrefs(it.text("service").orEmpty(), it.text("target") ?: "en", it.time("modified")) }
    }
}

/** Everything about AI translation that a device keeps. */
data class AiData(
    val services: List<AiService> = emptyList(),
    val prefs: AiPrefs = AiPrefs(),
    /** A computer of the group is signed in to ChatGPT and translates for this device. */
    val account: Boolean = false,
) {
    val visible: List<AiService> get() = services.filter { !it.deleted }
    fun service(id: String): AiService? = services.firstOrNull { it.id == id && !it.deleted }

    /** The service in use: the chosen one, or else the first there is. */
    val activeId: String?
        get() = when {
            prefs.service == CHATGPT && account -> CHATGPT
            service(prefs.service) != null -> prefs.service
            else -> visible.firstOrNull()?.id ?: if (account) CHATGPT else null
        }
    val activeName: String get() = activeId?.let { if (it == CHATGPT) "ChatGPT" else service(it)?.name.orEmpty() } ?: "未设置"

    // ---- changes made here

    private fun put(service: AiService, now: Long): AiData {
        val old = services.firstOrNull { it.id == service.id } ?: return copy(services = services + service.copy(modified = now))
        val new = service.copy(modified = maxOf(now, old.modified + 1))
        return copy(services = services.map { if (it.id == new.id) new else it })
    }

    fun save(service: AiService, now: Long): AiData = put(service.copy(deleted = false), now)
    fun remove(id: String, now: Long): AiData = if (services.none { it.id == id }) this else put(AiService(id, deleted = true), now)
    fun use(id: String, now: Long): AiData = copy(prefs = prefs.copy(service = id, modified = maxOf(now, prefs.modified + 1)))
    fun target(id: String, now: Long): AiData = copy(prefs = prefs.copy(target = id, modified = maxOf(now, prefs.modified + 1)))

    // ---- the other devices

    /** With what is newer on another device. */
    fun merge(remote: List<AiService>, other: AiPrefs?, now: Long): AiData {
        val latest = now + 24 * 3_600_000L   // a clock far ahead must not win for ever
        val all = services.toMutableList()
        for (s in remote) {
            if (!s.isValid || s.modified > latest) continue
            val i = all.indexOfFirst { it.id == s.id }
            if (i >= 0) {
                if (s.modified > all[i].modified) all[i] = s
            } else if (all.size < MAX_SERVICES) {
                all += s
            }
        }
        val newer = other != null && other.modified > prefs.modified && other.modified <= latest && other.target.isNotEmpty() &&
            other.target.toByteArray().size < 32 && other.service.toByteArray().size <= 64
        return copy(services = all, prefs = if (newer) other else prefs)
    }

    /** Markers older than a year are no longer needed. */
    fun withoutOldMarkers(now: Long): AiData = copy(services = services.filter { !it.deleted || it.modified >= now - 365 * 24 * 3_600_000L })

    fun toJson(): JsonObject = buildJsonObject {
        put("services", JsonArray(services.map { it.toJson() }))
        put("prefs", prefs.toJson())
        put("account", account)
    }

    companion object {
        const val MAX_SERVICES = 64

        /** [AiPrefs.service] when the computer translates with its ChatGPT account. */
        const val CHATGPT = "chatgpt"

        fun from(o: JsonObject): AiData =
            AiData(o.list("services").mapNotNull(AiService::from), AiPrefs.from(o.obj("prefs")) ?: AiPrefs(), o.flag("account") ?: false)
    }
}

/** Rules for service addresses and keys, the same on every platform. */
object AiUrl {
    /** People paste addresses that already point at the chat endpoint. */
    fun base(text: String): String {
        var s = text.trim().trimEnd('/')
        for (tail in listOf("/chat/completions", "/models")) if (s.length > tail.length && s.endsWith(tail, ignoreCase = true)) s = s.dropLast(tail.length)
        return s.trimEnd('/')
    }

    fun cleanKey(text: String): String {
        val key = text.trim()
        return if (key.startsWith("bearer ", ignoreCase = true)) key.drop(7).trim() else key
    }

    private fun uri(text: String): URI? = runCatching { URI(text) }.getOrNull()

    fun host(text: String): String? {
        val uri = uri(text) ?: return null
        if (uri.userInfo != null) return null
        return uri.host?.lowercase()?.trim('[', ']')?.takeIf { it.isNotEmpty() }
    }

    /** Why an address cannot be used; null if it can. Without encryption only nearby devices are allowed. */
    fun problem(text: String): String? {
        val host = host(text)
        val uri = uri(text)
        if (host == null || uri == null || uri.fragment != null) return "地址不正确"
        return when (uri.scheme?.lowercase()) {
            "https" -> null
            "http" -> if (isNearby(host)) null else "地址要以 https:// 开头"
            else -> "地址不正确"
        }
    }

    /** The service runs on the computer itself (Ollama, LM Studio…), out of reach from here. */
    fun isLoopback(text: String): Boolean {
        val host = host(text) ?: return false
        return host == "localhost" || host.endsWith(".localhost") || host == "::1" || ipv4(host)?.get(0) == 127
    }

    fun isNearby(host: String): Boolean {
        if (host == "localhost" || host == "::1") return true
        if (listOf(".local", ".localhost", ".lan").any { host.endsWith(it) && host.length > it.length }) return true
        if (':' in host) return listOf("fd", "fc", "fe80").any(host::startsWith)
        val p = ipv4(host) ?: return false
        return p[0] == 127 || p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && p[1] in 16..31) || (p[0] == 169 && p[1] == 254)
    }

    private fun ipv4(host: String): List<Int>? =
        host.split('.').takeIf { it.size == 4 }?.map { p -> p.toIntOrNull()?.takeIf { it in 0..255 && p.all(Char::isDigit) } ?: return null }
}
