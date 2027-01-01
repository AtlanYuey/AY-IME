package com.atlanyuey.ayime.keyboard

import android.content.Context
import android.content.res.AssetManager
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import com.atlanyuey.ayime.engine.Folders
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer

/** A font in the package; [family] is the value in settings.json. */
enum class BuiltInFont(val family: String, val title: String, val subtitle: String, internal val file: String) {
    SANS("system", "AtlanYuey Sans", "黑体 · 默认", "AtlanYueySansSCVariable.ttf"),
    ROUNDED("rounded", "AtlanYuey Sans R", "圆体", "AtlanYueySansRSCVariable.ttf"),
}

/** The fonts for the candidates: two of ours, that of the phone, and what the user imports. */
object Fonts {
    /** The font that comes with the phone. */
    const val OS = "os"
    val types = setOf("ttf", "otf", "ttc", "otc")
    private const val LARGEST = 64L shl 20

    data class Imported(val file: File, val families: List<String>)

    private lateinit var assets: AssetManager
    private val made = HashMap<Pair<String, Int>, Typeface>()

    fun init(context: Context) {
        assets = context.assets
    }

    fun title(family: String): String = when {
        family.isEmpty() -> BuiltInFont.SANS.title
        family == OS -> "系统字体"
        else -> BuiltInFont.entries.firstOrNull { it.family == family }?.title ?: family
    }

    /** The font at an exact weight, 100…900; the font of the phone if it is missing. */
    fun get(family: String, weight: Int): Typeface = synchronized(made) {
        made.getOrPut(family to weight) {
            val builtIn = BuiltInFont.entries.firstOrNull { it.family == family } ?: BuiltInFont.SANS.takeIf { family.isEmpty() }
            when {
                builtIn != null -> runCatching {
                    Typeface.Builder(assets, "fonts/${builtIn.file}").setFontVariationSettings("'wght' $weight").setWeight(weight).build()
                }.getOrNull()
                family == OS -> null
                else -> imported().firstOrNull { font -> font.families.any { it.equals(family, true) } }?.let { load(it.file, family, weight) }
            } ?: system(weight)
        }
    }

    /** The font of the phone. */
    fun system(weight: Int): Typeface =
        if (Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.DEFAULT, weight, false)
        else Typeface.create(if (weight >= 500) "sans-serif-medium" else if (weight < 350) "sans-serif-light" else "sans-serif", if (weight >= 650) Typeface.BOLD else Typeface.NORMAL)

    private fun load(file: File, family: String, weight: Int): Typeface? = runCatching {
        val index = FontNames.families(file).indexOfFirst { it.equals(family, true) }.coerceAtLeast(0)
        val builder = Typeface.Builder(file).setTtcIndex(index)
        // Only a variable font has the weight; others come as they are, made bolder when that is asked for.
        if (FontNames.isVariable(file, index)) builder.setFontVariationSettings("'wght' $weight").setWeight(weight).build()
        else builder.build()?.let { if (Build.VERSION.SDK_INT >= 28 && weight >= 600) Typeface.create(it, weight, false) else it }
    }.getOrNull()

    private fun changed() = synchronized(made) { made.clear() }

    fun imported(): List<Imported> = Folders.fonts.listFiles { f: File -> f.extension.lowercase() in types }.orEmpty()
        .sortedBy { it.name }.map { Imported(it, FontNames.families(it).distinct()) }

    /** Copies a font into the app; returns the names of its families. */
    fun import(context: Context, uri: Uri): List<String> {
        val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: uri.lastPathSegment.orEmpty()
        val safe = name.substringAfterLast('/').replace(Regex("[\\x00-\\x1f:*?\"<>|\\\\]"), "_").trimStart('.')
        require(safe.substringAfterLast('.', "").lowercase() in types) { "不支持这种字体格式" }
        val temp = File(Folders.cache, "font.tmp")
        try {
            context.contentResolver.openInputStream(uri)!!.use { input ->
                temp.outputStream().use { output ->
                    val buffer = ByteArray(1 shl 16)
                    var total = 0L
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        total += n
                        require(total <= LARGEST) { "字体文件过大（上限 64 MB）" }
                        output.write(buffer, 0, n)
                    }
                }
            }
            val families = FontNames.families(temp).distinct()
            require(families.isNotEmpty() && runCatching { Typeface.Builder(temp).build() }.getOrNull() != null) { "无法识别这个字体文件" }
            val target = File(Folders.fonts, safe)
            target.delete()
            temp.copyTo(target)
            changed()
            return families
        } finally {
            temp.delete()
        }
    }

    fun remove(font: Imported) {
        font.file.delete()
        changed()
    }
}

/** Reads the names of the families in a font file, which Android does not tell. */
internal object FontNames {
    private fun starts(f: RandomAccessFile): List<Long> {
        f.seek(0)
        if (f.readInt() != 0x74746366) return listOf(0L)   // "ttcf"
        f.readInt()
        return List(f.readInt().coerceIn(0, 64)) { f.readInt().toLong() and 0xffffffffL }
    }

    private fun tables(f: RandomAccessFile, start: Long): Map<Int, Pair<Long, Int>> {
        f.seek(start + 4)
        val count = f.readUnsignedShort()
        f.seek(start + 12)
        return (0 until count).associate {
            val tag = f.readInt()
            f.readInt()
            tag to ((f.readInt().toLong() and 0xffffffffL) to f.readInt())
        }
    }

    private fun tag(s: String) = s.fold(0) { n, c -> n shl 8 or c.code }

    fun isVariable(file: File, index: Int): Boolean = runCatching {
        RandomAccessFile(file, "r").use { f -> tag("fvar") in tables(f, starts(f)[index]) }
    }.getOrDefault(false)

    /** One name for each font in the file, in Chinese if it has one. */
    fun families(file: File): List<String> = runCatching {
        RandomAccessFile(file, "r").use { f ->
            starts(f).mapNotNull { start ->
                val (at, size) = tables(f, start)[tag("name")] ?: return@mapNotNull null
                val b = ByteArray(size.coerceIn(0, 1 shl 20))
                f.seek(at)
                f.readFully(b)
                name(ByteBuffer.wrap(b))
            }
        }
    }.getOrDefault(emptyList())

    private fun name(b: ByteBuffer): String? {
        val count = b.getShort(2).toInt()
        val texts = b.getShort(4).toInt() and 0xffff
        var best: String? = null
        var rank = 0
        for (i in 0 until count) {
            val at = 6 + i * 12
            val platform = b.getShort(at).toInt()
            val language = b.getShort(at + 4).toInt() and 0xffff
            val id = b.getShort(at + 6).toInt()
            if (platform != 3 || (id != 1 && id != 16)) continue
            val length = b.getShort(at + 8).toInt() and 0xffff
            val offset = texts + (b.getShort(at + 10).toInt() and 0xffff)
            val mine = when (language) { 0x804 -> 4; 0x404, 0xc04 -> 3; 0x409 -> 2; else -> 1 } * 2 + if (id == 16) 1 else 0
            if (mine <= rank || offset + length > b.limit()) continue
            val bytes = ByteArray(length)
            for (k in 0 until length) bytes[k] = b.get(offset + k)
            best = String(bytes, Charsets.UTF_16BE)
            rank = mine
        }
        return best
    }
}
