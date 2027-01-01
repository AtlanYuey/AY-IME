package com.atlanyuey.ayime.sync

import java.io.ByteArrayOutputStream
import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.Deflater
import java.util.zip.Inflater
import kotlin.math.abs
import kotlin.math.exp

// Personal words as every device keeps them in cloud storage (docs/CLOUD.md). The same rules as in
// windows/server/CloudWords.cpp and ios/Shared/Sync/CloudWords.swift, with shared cases in tools/cloud.
//
// Every device writes only its own files and reads those of the others, so nothing in the storage is
// ever overwritten by somebody else: `<id>.all` has all its words, `<id>.new` those that changed
// since. librime merges by the number of uses, in any order and any number of times.

/** [key]: "code\tword"; [commits] negative: deleted; [weight]: recent use, as of [CloudWords.tick]. */
data class CloudRow(val key: String, val commits: Int, val weight: Double = 0.0) {
    /** FNV-1a of the bytes. */
    val hash: Long by lazy { key.toByteArray().fold(-3750763034362895579L) { h, b -> (h xor (b.toLong() and 0xff)) * 1099511628211L } }
}

/** What the storage is known to have: hash of the key → uses. */
class CloudKnown(val uses: HashMap<Long, Int> = HashMap()) {
    val isEmpty: Boolean get() = uses.isEmpty()

    fun remember(rows: List<CloudRow>) {
        for (row in rows) {
            val known = uses[row.hash]
            if (known == null || CloudWords.says(row.commits, known)) uses[row.hash] = row.commits
        }
    }

    fun bytes(): ByteArray {
        val out = ByteBuffer.allocate(4 + uses.size * 12).order(ByteOrder.LITTLE_ENDIAN)
        out.put(MAGIC)
        for ((hash, commits) in uses) out.putLong(hash).putInt(commits)
        return out.array()
    }

    companion object {
        private val MAGIC = "AYK1".toByteArray()

        fun from(data: ByteArray): CloudKnown? {
            if (data.size < 4 || !data.copyOf(4).contentEquals(MAGIC) || (data.size - 4) % 12 != 0) return null
            val b = ByteBuffer.wrap(data, 4, data.size - 4).order(ByteOrder.LITTLE_ENDIAN)
            val uses = HashMap<Long, Int>((data.size - 4) / 8)
            while (b.hasRemaining()) uses[b.getLong()] = b.getInt()
            return CloudKnown(uses)
        }
    }
}

/**
 * [tick]: librime's clock of that dictionary: words typed so far. [name]: of the device.
 * [time]: when it was written, ms since 1970.
 */
data class CloudWords(val rows: List<CloudRow> = emptyList(), val tick: Double = 0.0, val name: String = "", val time: Long = 0) {

    // ---- librime's text snapshot (sync/<id>/wanxiang.userdb.txt)

    fun snapshot(from: String): ByteArray {
        val time = plain(tick)
        val out = StringBuilder("# Rime user dictionary\n#@/db_name\twanxiang\n#@/db_type\tuserdb\n#@/rime_version\t1.0\n#@/tick\t$time\n#@/user_id\t$from\n")
        for (row in rows) {
            val weight = if (row.commits > 0) maxOf(row.weight, LEAST) else row.weight
            out.append(row.key).append("\tc=").append(row.commits).append(" d=").append(general(weight, 6)).append(" t=").append(time).append('\n')
        }
        return out.toString().toByteArray()
    }

    // ---- the content of a file in the storage, before compression and encryption

    fun written(): ByteArray {
        val quoted = name.filter { it.code >= 0x20 }.replace("\\", "\\\\").replace("\"", "\\\"")
        val out = StringBuilder("{\"v\":1,\"tick\":${plain(tick)},\"time\":$time,\"name\":\"$quoted\"}\n")
        for (row in rows) {
            out.append(row.key).append('\t').append(row.commits)
            if (row.weight >= 0.001) out.append('\t').append(general(row.weight, 3))
            out.append('\n')
        }
        return out.toString().toByteArray()
    }

    // ---- what to tell, what to take

    /** Own words the storage does not have like this yet. */
    fun changed(known: CloudKnown): List<CloudRow> = rows.mapNotNull { row ->
        val there = known.uses[row.hash] ?: return@mapNotNull row
        when {
            row.commits > 0 && there == -row.commits -> row.copy(commits = row.commits + 1)     // used here while it was deleted elsewhere: it stays
            row.commits < 0 && there == 1 - row.commits -> row.copy(commits = row.commits - 1)  // one use behind here; deleting it still has to count
            says(row.commits, there) -> row
            else -> null
        }
    }

    /** Words of another device that are news here, with the uses librime needs to take them over.
     *  Once they are merged: `remember` everything in that file as it was. */
    fun news(known: CloudKnown): List<CloudRow> = rows.mapNotNull { row ->
        val there = known.uses[row.hash]
        if (there != null && !says(row.commits, there)) return@mapNotNull null
        // librime only takes over a larger number: a word deleted elsewhere needs one more than it
        // has here. Not again once the deletion is known, or two devices would go on for ever.
        if (row.commits < 0 && (there ?: 1) > 0) row.copy(commits = row.commits - 1) else row
    }

    /** With newer rows added to those already in the own `.new` file. */
    fun overlay(newer: List<CloudRow>, now: Double): CloudWords {
        val hashes = newer.mapTo(HashSet()) { it.hash }
        val kept = rows.filter { it.hash !in hashes }.map { it.copy(weight = faded(it.weight, tick, now)) }
        return copy(rows = (kept + newer).sortedWith { a, b -> compareBytes(a.key, b.key) }, tick = now)
    }

    /** A new `.all`: the own words with what `.new` and [changed] say beyond them. */
    fun full(mine: CloudWords, changed: List<CloudRow>): CloudWords {
        val uses = HashMap<Long, Int>()
        for (row in rows) uses.putIfAbsent(row.hash, row.commits)
        return overlay(mine.rows.filter { row -> uses[row.hash]?.let { says(row.commits, it) } ?: true }, tick).overlay(changed, tick)
    }

    companion object {
        private const val MAX_TEXT = 64 shl 20

        /** librime (since 1.19) no longer offers a word whose recent use has faded below 1e-200, however
         *  often it was used. 0 is that as well, and [written] leaves small weights out. */
        private const val LEAST = 1e-9

        /** Which of two records of a word counts, the same on every device: the one with more uses, and
         *  between equal ones the deletion. Using a deleted word again adds one use, so that wins. */
        fun says(commits: Int, known: Int): Boolean =
            abs(commits) > abs(known) || (abs(commits) == abs(known) && commits < 0 && known > 0)

        private fun faded(weight: Double, from: Double, to: Double): Double =
            if (from < to) weight * exp((from - to) / 200) else weight        // librime's formula_d

        private fun number(s: String): Double = s.take(40).toDoubleOrNull() ?: 0.0
        private fun uses(value: Double): Int = if (value.isFinite()) value.coerceIn(-1e9, 1e9).toInt() else 0

        private fun isKey(key: String): Boolean {
            val first = key.indexOf('\t')
            return first > 0 && first < key.length - 1 && key.indexOf('\t', first + 1) < 0 &&
                key.none { it < ' ' && it != '\t' } && key.toByteArray().size <= 512
        }

        fun fromSnapshot(data: ByteArray): CloudWords? {
            if (data.size > MAX_TEXT) return null
            val text = data.decodeToString()
            if ("#@/db_type\tuserdb" !in text) return null
            val mark = "#@/tick\t"
            val tick = text.indexOf(mark).let { if (it < 0) 0.0 else number(text.substring(it + mark.length).takeWhile { c -> c >= ' ' }) }
            val rows = text.lineSequence().mapNotNull { line ->
                val end = line.lastIndexOf('\t')
                if (line.startsWith("#") || end < 0 || !isKey(line.substring(0, end))) return@mapNotNull null
                var commits = 0
                var weight = 0.0
                var written = 0.0
                for (part in line.substring(end + 1).split(' ')) {
                    if (part.length < 3 || part[1] != '=') continue
                    val value = number(part.substring(2))
                    when (part[0]) {
                        'c' -> commits = uses(value)
                        'd' -> weight = value
                        't' -> written = value
                    }
                }
                if (commits == 0) null else CloudRow(line.substring(0, end), commits, faded(weight, written, tick))
            }.toList()
            return CloudWords(rows, tick)
        }

        /** The words in our own export that librime does not offer any more, or soon will not, as a
         *  snapshot that brings them back once it is merged. `null` if there are none. */
        fun woken(exported: ByteArray): ByteArray? {
            val words = fromSnapshot(exported) ?: return null
            val rows = words.rows.filter { it.commits >= 0 && it.weight <= 1e-100 }
            return if (rows.isEmpty()) null else words.copy(rows = rows).snapshot("woken")
        }

        fun fromWritten(data: ByteArray): CloudWords? {
            val end = data.indexOf('\n'.code.toByte())
            if (data.size > MAX_TEXT || end < 0) return null
            val head = parseObject(data.copyOf(end)) ?: return null
            val tick = head.number("tick") ?: 0.0
            if (head.number("v") != 1.0 || tick < 0 || tick >= 4e9) return null
            val rows = data.decodeToString(end + 1, data.size).lineSequence().mapNotNull { line ->
                val code = line.indexOf('\t')
                val word = if (code < 0) -1 else line.indexOf('\t', code + 1)
                if (word < 0 || !isKey(line.substring(0, word))) return@mapNotNull null
                val rest = line.substring(word + 1).split('\t', limit = 2)
                val commits = uses(number(rest[0]))
                val weight = if (rest.size > 1) number(rest[1]) else 0.0
                if (commits == 0 || weight < 0 || weight >= 1e9) null else CloudRow(line.substring(0, word), commits, weight)
            }.toList()
            return CloudWords(rows, tick, head.text("name").orEmpty(), head.time("time"))
        }

        private fun plain(value: Double): String = BigDecimal(value).setScale(0, RoundingMode.HALF_EVEN).toPlainString()

        /** What `%.<digits>g` of C writes: Java's %g keeps the zeros at the end. */
        internal fun general(value: Double, digits: Int): String {
            if (value == 0.0) return "0"
            val rounded = BigDecimal(value).round(MathContext(digits, RoundingMode.HALF_EVEN)).stripTrailingZeros()
            val exponent = rounded.precision() - rounded.scale() - 1
            if (exponent >= -4 && exponent < digits) return rounded.toPlainString()
            val figures = rounded.unscaledValue().abs().toString()
            return (if (rounded.signum() < 0) "-" else "") + figures[0] + (if (figures.length > 1) "." + figures.drop(1) else "") +
                (if (exponent < 0) "e-" else "e+") + abs(exponent).toString().padStart(2, '0')
        }

        /** As bytes of UTF-8, which is also the order of the code points. */
        private fun compareBytes(a: String, b: String): Int {
            val n = minOf(a.length, b.length)
            for (i in 0 until n) {
                if (a[i] == b[i]) continue
                val x = a[i]
                val y = b[i]
                // Surrogates stand for characters above everything else.
                return if (x.isSurrogate() == y.isSurrogate()) x.compareTo(y) else if (x.isSurrogate()) 1 else -1
            }
            return a.length - b.length
        }
    }
}

// ---- the file

/** Payload before encryption: 1 byte (0 as is, 1 deflated), size (4 bytes, little endian), data. */
object CloudPack {
    fun squeeze(text: ByteArray): ByteArray {
        val small = if (text.size > 64) deflate(text).takeIf { it.size < text.size } else null
        val body = small ?: text
        return ByteBuffer.allocate(5 + body.size).order(ByteOrder.LITTLE_ENDIAN).put(if (small == null) 0 else 1).putInt(text.size).put(body).array()
    }

    fun unsqueeze(payload: ByteArray): ByteArray? {
        if (payload.size < 5) return null
        val size = ByteBuffer.wrap(payload, 1, 4).order(ByteOrder.LITTLE_ENDIAN).getInt()
        if (size < 0 || size > 64 shl 20) return null
        val body = payload.copyOfRange(5, payload.size)
        return when (payload[0].toInt()) {
            0 -> body.takeIf { it.size == size }
            1 -> inflate(body, size)
            else -> null
        }
    }

    private fun deflate(data: ByteArray): ByteArray {
        val z = Deflater(Deflater.DEFAULT_COMPRESSION, true)
        try {
            z.setInput(data)
            z.finish()
            val out = ByteArrayOutputStream(data.size / 2)
            val part = ByteArray(1 shl 16)
            while (!z.finished()) out.write(part, 0, z.deflate(part))
            return out.toByteArray()
        } finally {
            z.end()
        }
    }

    private fun inflate(data: ByteArray, size: Int): ByteArray? {
        val z = Inflater(true)
        return try {
            z.setInput(data + 0)   // raw deflate may need one byte more at the end
            val out = ByteArray(size)
            var n = 0
            while (n < size) {
                val got = z.inflate(out, n, size - n)
                if (got == 0) break
                n += got
            }
            out.takeIf { n == size }
        } catch (_: java.util.zip.DataFormatException) {
            null
        } finally {
            z.end()
        }
    }
}

/** The sync password: 19 random letters and digits and one that checks them, so that a slip while
 *  copying it to another device shows at once. Kept without the dashes. */
object CloudPassword {
    private const val LENGTH = 20
    private const val LETTERS = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"   // no 0 1 I O

    private fun check(values: List<Int>): Int = values.withIndex().sumOf { (i, v) -> (2 * i + 1) * v } % LETTERS.length

    fun make(random: ByteArray = SyncCrypto.random(LENGTH - 1)): String {
        val values = random.take(LENGTH - 1).map { (it.toInt() and 0xff) % LETTERS.length }
        return (values + check(values)).map { LETTERS[it] }.joinToString("")
    }

    /** null if it cannot be one. */
    fun clean(typed: String): String? {
        val text = typed.uppercase().filter { it !in " -\t\r\n" }
        val values = text.map(LETTERS::indexOf)
        return text.takeIf { it.length == LENGTH && -1 !in values && values.last() == check(values.dropLast(1)) }
    }

    fun shown(password: String): String = password.chunked(5).joinToString("-")
}

/** The encryption of a file in the cloud: "AYW1", 4 bytes that tell whether the password is the
 *  right one, 12 random bytes, then AES-256-GCM. docs/CLOUD.md */
object CloudSeal {
    sealed interface Opened {
        class Plain(val data: ByteArray) : Opened
        data object OtherPassword : Opened
        data object Damaged : Opened
    }

    private val MAGIC = "AYW1".toByteArray()
    private val SALT = "AY-IME cloud v1".toByteArray()

    private fun key(password: String, what: String, length: Int) = SyncCrypto.hkdf(password.toByteArray(), SALT, what.toByteArray(), length)

    fun seal(payload: ByteArray, password: String, name: String, nonce: ByteArray = SyncCrypto.random(12)): ByteArray =
        MAGIC + key(password, "check", 4) + nonce + SyncCrypto.encrypt(payload, key(password, name, 32), nonce)

    fun open(file: ByteArray, password: String, name: String): Opened {
        if (file.size < 36 || !file.copyOf(4).contentEquals(MAGIC)) return Opened.Damaged
        if (!file.copyOfRange(4, 8).contentEquals(key(password, "check", 4))) return Opened.OtherPassword
        val plain = SyncCrypto.decrypt(file.copyOfRange(20, file.size), key(password, name, 32), file.copyOfRange(8, 20))
        return if (plain == null) Opened.Damaged else Opened.Plain(plain)
    }
}
