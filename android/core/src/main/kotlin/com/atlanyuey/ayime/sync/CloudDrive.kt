package com.atlanyuey.ayime.sync

import java.io.ByteArrayInputStream
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Base64
import java.util.UUID
import javax.xml.parsers.DocumentBuilderFactory
import kotlinx.serialization.json.JsonObject
import org.w3c.dom.Element

// The places where words and settings can be kept in the cloud (docs/CLOUD.md): a WebDAV server or
// Google Drive.

/** A code shared with the other editions: "auth", "forbidden", "offline", "tls", "timeout", "insecure", "url",
 *  "path", "quota", "busy", "gone", "api", "server"… */
class CloudProblem(val code: String) : Exception(code)

data class CloudEntry(
    val name: String,
    /** Another one when the content changes. */
    val tag: String,
    /** Google */
    val id: String = "",
) {
    /** The device that writes it. */
    val device: String get() = name.take(16)

    /** The settings and so on; the others are words. */
    val isConfig: Boolean get() = name.endsWith(".cfg.ayw")

    companion object {
        /** "<16 hex digits>.all.ayw", ".new.ayw" or ".cfg.ayw" */
        fun isOurs(name: String): Boolean = name.length == 24 && name.substring(16) in setOf(".all.ayw", ".new.ayw", ".cfg.ayw") &&
            name.take(16).all { it in '0'..'9' || it in 'a'..'f' }
    }
}

interface CloudDrive {
    /** The files of this input method, and nothing else that may be there. Makes the folder if it is missing. */
    suspend fun list(): List<CloudEntry>
    suspend fun get(entry: CloudEntry): ByteArray
    suspend fun put(name: String, data: ByteArray)
    suspend fun remove(entry: CloudEntry)
}

/** Sends requests without following redirects: a password belongs to one host. Throws only [CloudProblem]. */
fun interface CloudHttp {
    class Answer(val status: Int, val data: ByteArray)

    suspend fun send(method: String, url: String, headers: Map<String, String>, body: ByteArray?): Answer
}

private fun check(status: Int) {
    if (status in 200..299) return
    throw CloudProblem(
        when (status) {
            401 -> "auth"
            403 -> "forbidden"
            404, 410 -> "gone"
            408, 423, 429, 502, 503, 504 -> "busy"
            507 -> "quota"
            else -> "server"
        },
    )
}

private fun encoded(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

fun CloudAccount.open(http: CloudHttp): CloudDrive? = when (kind) {
    "webdav" -> WebDavDrive(this, http)
    "gdrive" -> GoogleDrive(this, http)
    else -> null
}

// ---- WebDAV

class WebDavDrive(account: CloudAccount, private val http: CloudHttp) : CloudDrive {
    private val folder = account.url.trimEnd('/').let { if (it.lowercase().endsWith("/ay-ime")) "$it/" else "$it/AY-IME/" }
    private val login = "Basic " + Base64.getEncoder().encodeToString("${account.user}:${account.pass}".encodeToByteArray())

    private suspend fun send(method: String, name: String, body: ByteArray? = null, vararg headers: Pair<String, String>) =
        http.send(method, folder + name, mapOf("Authorization" to login, *headers), body)

    override suspend fun list(): List<CloudEntry> {
        val ask = "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:getetag/><d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>"
        val answer = send("PROPFIND", "", ask.encodeToByteArray(), "Depth" to "1", "Content-Type" to "application/xml; charset=utf-8")
        if (answer.status == 207) return parse(answer.data).filter { CloudEntry.isOurs(it.name) }
        if (answer.status != 404 && answer.status != 409) {   // some servers say 409 when a folder is missing
            if (answer.status in 200..399 || answer.status == 405) throw CloudProblem("path")
            check(answer.status)
        }
        val made = send("MKCOL", "").status
        if (made == 201 || made == 405) return emptyList()
        if (made == 404 || made == 409 || made in 200..399) throw CloudProblem("path")
        check(made)
        return emptyList()
    }

    override suspend fun get(entry: CloudEntry): ByteArray = send("GET", entry.name).also { check(it.status) }.data

    override suspend fun put(name: String, data: ByteArray) {
        val status = send("PUT", name, data, "Content-Type" to "application/octet-stream").status
        if (status == 409) throw CloudProblem("gone")
        check(status)
    }

    override suspend fun remove(entry: CloudEntry) = check(send("DELETE", entry.name).status)

    companion object {
        /** The entries of a PROPFIND answer: last part of the address and tag. */
        fun parse(xml: ByteArray): List<CloudEntry> = runCatching {
            if ("<!DOCTYPE" in xml.decodeToString()) return emptyList()   // no answer has one; entities in it could do harm
            val document = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }.newDocumentBuilder().parse(ByteArrayInputStream(xml))
            val all = document.getElementsByTagNameNS("DAV:", "response")
            (0 until all.length).mapNotNull { i ->
                val response = all.item(i) as Element
                fun text(name: String): String {
                    val found = response.getElementsByTagNameNS("DAV:", name)
                    return (0 until found.length).map { found.item(it).textContent.trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
                }
                val last = text("href").takeWhile { it != '?' && it != '#' }.split('/').lastOrNull { it.isNotEmpty() } ?: return@mapNotNull null
                val name = runCatching { URLDecoder.decode(last.replace("+", "%2B"), "UTF-8") }.getOrDefault(last)
                CloudEntry(name, "${text("getetag")}|${text("getlastmodified")}|${text("getcontentlength")}")
            }
        }.getOrDefault(emptyList())
    }
}

// ---- Google Drive

/** Sees only the files this app made itself. For one caller at a time. */
class GoogleDrive(private val account: CloudAccount, private val http: CloudHttp) : CloudDrive {
    private var access = ""
    private var until = 0L
    private var folder = ""
    private var known = emptyList<CloudEntry>()

    override suspend fun list(): List<CloudEntry> {
        val found = LinkedHashMap<String, CloudEntry>()
        var folder = ""
        var page = ""
        do {
            val answer = parseObject(ask("GET", "/drive/v3/files?spaces=drive&pageSize=200&orderBy=createdTime&q=trashed%3Dfalse" +
                "&fields=nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime)" + if (page.isEmpty()) "" else "&pageToken=${encoded(page)}")) ?: throw CloudProblem("server")
            for (e in answer.list("files")) {
                val file = e as? JsonObject ?: continue
                val name = file.text("name").orEmpty()
                val id = file.text("id") ?: continue
                if (file.text("mimeType") == FOLDER) {
                    if (name == "AY-IME" && folder.isEmpty()) folder = id   // the oldest one
                } else if (CloudEntry.isOurs(name)) {
                    found.putIfAbsent(name, CloudEntry(name, file.text("md5Checksum").orEmpty() + file.text("modifiedTime").orEmpty(), id))
                }
            }
            page = answer.text("nextPageToken").orEmpty()
        } while (page.isNotEmpty())
        this.folder = folder
        known = found.values.toList()
        return known
    }

    override suspend fun get(entry: CloudEntry): ByteArray = ask("GET", "/drive/v3/files/${entry.id}?alt=media")
    override suspend fun remove(entry: CloudEntry) { ask("DELETE", "/drive/v3/files/${entry.id}") }

    override suspend fun put(name: String, data: ByteArray) {
        known.firstOrNull { it.name == name }?.let {
            ask("PATCH", "/upload/drive/v3/files/${it.id}?uploadType=media", data, "application/octet-stream")
            return
        }
        if (folder.isEmpty()) folder = made(ask("POST", "/drive/v3/files?fields=id", "{\"name\":\"AY-IME\",\"mimeType\":\"$FOLDER\"}".encodeToByteArray(), "application/json"))
        val edge = "ayime-" + UUID.randomUUID()
        val body = ("--$edge\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"name\":\"$name\",\"parents\":[\"$folder\"]}\r\n" +
            "--$edge\r\nContent-Type: application/octet-stream\r\n\r\n").encodeToByteArray() + data + "\r\n--$edge--\r\n".encodeToByteArray()
        known = known + CloudEntry(name, "", made(ask("POST", "/upload/drive/v3/files?uploadType=multipart&fields=id", body, "multipart/related; boundary=$edge")))
    }

    private fun made(answer: ByteArray): String = parseObject(answer)?.text("id") ?: throw CloudProblem("server")

    /** The address of the account, for the settings. */
    suspend fun email(): String = parseObject(ask("GET", "/drive/v3/about?fields=user(emailAddress)"))?.obj("user")?.text("emailAddress").orEmpty()

    private suspend fun ask(method: String, path: String, body: ByteArray? = null, type: String? = null): ByteArray {
        var isSecond = false
        while (true) {
            if (access.isEmpty() || until < System.currentTimeMillis()) renew()
            val headers = mapOf("Authorization" to "Bearer $access") + if (type == null) emptyMap() else mapOf("Content-Type" to type)
            val answer = http.send(method, API + path, headers, body)
            if (answer.status == 401 && !isSecond) {
                access = ""
                isSecond = true
                continue
            }
            if (answer.status == 403 || answer.status == 429) throw CloudProblem(refusal(answer.data.decodeToString()))
            check(answer.status)
            return answer.data
        }
    }

    private fun refusal(body: String): String = when {
        "storageQuotaExceeded" in body -> "quota"
        "accessNotConfigured" in body || "SERVICE_DISABLED" in body -> "api"
        "ateLimitExceeded" in body || "RESOURCE_EXHAUSTED" in body -> "busy"
        "insufficientPermissions" in body -> "auth"   // the box for Drive was not ticked
        else -> "forbidden"
    }

    private suspend fun renew() {
        // A computer that signed in by itself also passes on what Google asks of its client.
        val answer = http.form(TOKENS, "client_id" to account.client, "client_secret" to account.secret, "refresh_token" to account.refresh, "grant_type" to "refresh_token")
        if (answer.status == 400 || answer.status == 401) throw CloudProblem("auth")   // signed out, or taken back
        check(answer.status)
        val token = parseObject(answer.data)
        access = token?.text("access_token") ?: throw CloudProblem("server")
        until = System.currentTimeMillis() + (maxOf(60.0, (token.number("expires_in") ?: 3600.0) - 60) * 1000).toLong()
    }

    companion object {
        const val SCOPE = "https://www.googleapis.com/auth/drive.file"
        private const val API = "https://www.googleapis.com"
        private const val TOKENS = "https://oauth2.googleapis.com/token"
        private const val FOLDER = "application/vnd.google-apps.folder"

        private suspend fun CloudHttp.form(url: String, vararg fields: Pair<String, String>) = send(
            "POST", url, mapOf("Content-Type" to "application/x-www-form-urlencoded"),
            fields.filter { it.second.isNotEmpty() }.joinToString("&") { "${it.first}=${encoded(it.second)}" }.encodeToByteArray(),
        )

        /** Where the browser begins; [challenge]: BASE64URL(SHA-256(verifier)). */
        fun signIn(client: String, redirect: String, challenge: String, state: String): String = "https://accounts.google.com/o/oauth2/v2/auth?" + listOf(
            "client_id" to client, "redirect_uri" to redirect, "response_type" to "code", "scope" to SCOPE,
            "code_challenge" to challenge, "code_challenge_method" to "S256", "state" to state,
        ).joinToString("&") { "${it.first}=${encoded(it.second)}" }

        /** Trades the code of a finished sign-in for the lasting token. */
        suspend fun signedIn(http: CloudHttp, client: String, redirect: String, code: String, verifier: String): CloudAccount {
            val answer = http.form(TOKENS, "client_id" to client, "code" to code, "code_verifier" to verifier, "redirect_uri" to redirect, "grant_type" to "authorization_code")
            val token = if (answer.status == 200) parseObject(answer.data) else null
            val refresh = token?.text("refresh_token") ?: throw CloudProblem("auth")
            if ("drive.file" !in token.text("scope").orEmpty()) throw CloudProblem("scope")
            val account = CloudAccount("gdrive", client = client, refresh = refresh)
            return account.copy(email = GoogleDrive(account, http).email())
        }

        suspend fun revoke(http: CloudHttp, account: CloudAccount) {
            http.form("https://oauth2.googleapis.com/revoke", "token" to account.refresh)
        }
    }
}
