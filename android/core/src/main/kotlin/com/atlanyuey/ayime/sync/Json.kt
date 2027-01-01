package com.atlanyuey.ayime.sync

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull

// What other devices send is read member by member: one that is missing or odd must not spoil the rest.

val json = Json {
    ignoreUnknownKeys = true
    coerceInputValues = true
    encodeDefaults = true
}

fun parseObject(text: String): JsonObject? = runCatching { json.parseToJsonElement(text) as? JsonObject }.getOrNull()
fun parseObject(bytes: ByteArray): JsonObject? = parseObject(bytes.decodeToString())

fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
fun JsonObject.flag(key: String): Boolean? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull
fun JsonObject.number(key: String): Double? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull
fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject
fun JsonObject.list(key: String): List<JsonElement> = (this[key] as? JsonArray).orEmpty()
fun JsonObject.texts(key: String): List<String> = list(key).mapNotNull { (it as? JsonPrimitive)?.takeIf { p -> p.isString }?.contentOrNull }

/** Milliseconds since 1970; 0 for anything that cannot be a time. */
fun JsonObject.time(key: String): Long {
    val value = number(key) ?: return 0
    return if (value.isFinite() && value > 0 && value < 1e15) value.toLong() else 0
}

/** `{"id": time}` */
fun JsonObject.times(key: String): Map<String, Long> =
    obj(key)?.let { all -> all.keys.associateWith { all.time(it) }.filterValues { it > 0 } }.orEmpty()

/** At most [limit] bytes of UTF-8. */
fun cut(s: String, limit: Int): String {
    if (s.toByteArray().size <= limit) return s
    val out = StringBuilder()
    var bytes = 0
    for (c in com.atlanyuey.ayime.predict.characters(s)) {
        bytes += c.toByteArray().size
        if (bytes > limit) break
        out.append(c)
    }
    return out.toString()
}
