package com.atlanyuey.ayime.engine

import com.atlanyuey.ayime.sync.SyncCrypto
import java.io.File

/**
 * Turns AYSettings into Rime patch files (`*.custom.yaml`).
 *
 * Upstream scheme files are never edited: every AY change lives in these generated patches, so
 * replacing the 万象 data with a newer release keeps working. Must stay in sync with
 * ios/Shared/RimeConfigWriter.swift and windows/server/Settings.cpp, which say why each part is there.
 */
object RimeConfigWriter {
    private const val HEADER = "# 由 AY-IME 根据设置自动生成，手动修改会被覆盖。\n"

    class Output(val files: Map<String, String>, val hash: String)

    fun render(settings: AYSettings): Output {
        val files = sortedMapOf(
            "default.custom.yaml" to HEADER + """
                |patch:
                |  schema_list:
                |    - schema: wanxiang
                |    - schema: wanxiang_t9
                |  menu/page_size: ${settings.appearance.candidateCount}
                |""".trimMargin(),
            "wanxiang.custom.yaml" to HEADER + "patch:\n" + WORDS + BACKSPACE + CONTEXT + MODES + typos(settings.input.fixTypos) +
                symbols(settings.input.faces, modes = true) + fuzzy(settings.input.fuzzy),
            "wanxiang_t9.custom.yaml" to HEADER + "patch:\n" + WORDS + BACKSPACE + CONTEXT + symbols(settings.input.faces, modes = false),
        )
        return Output(files, SyncCrypto.hex(SyncCrypto.sha256(files.entries.joinToString("\n") { "${it.key}\n${it.value}" }.toByteArray())))
    }

    private val WORDS = """
        |  translator/packs/+:
        |    - ay_hot
        |    - ay_topics
        |""".trimMargin()

    private const val BACKSPACE = "  super_processor/enable_backspace_limit: false\n"

    private val CONTEXT = """
        |  engine/processors/@before 0: lua_processor@*ay_context
        |  engine/filters/@before 0: lua_filter@*ay_rank
        |  translator/contextual_suggestions: true
        |""".trimMargin()

    private val MODES = """
        |  engine/translators/+:
        |    - lua_translator@*ay_modes*T
        |  engine/processors/@before 1: lua_processor@*ay_modes*P
        |  recognizer/patterns/ay_v: "^v([-+(.0-9].*|[a-z]+[(].*|u[+]?[0-9a-f]*[0-9][0-9a-f]*|u[+])${'$'}"
        |""".trimMargin()

    private fun typos(on: Boolean): String = if (!on) "" else """
        |  engine/filters/@before 1: lua_filter@*ay_fix*F
        |  ay_fix:
        |    dictionary: wanxiang
        |    packs: [ay_hot, ay_topics]
        |    prism: wanxiang
        |    enable_user_dict: false
        |    contextual_suggestions: true
        |    max_homophones: 8
        |    initial_quality: 3
        |""".trimMargin()

    private fun symbols(faces: Boolean, modes: Boolean): String =
        "  engine/filters/+:\n    - lua_filter@*ay_symbols\n" + (if (modes) "    - lua_filter@*ay_modes*F\n" else "") +
            "  ay_symbols/faces: $faces\n  ay_symbols/face_at: 4\n"

    private fun fuzzyRules(f: AYSettings.Fuzzy): List<String> = buildList {
        fun pair(on: Boolean, a: String, b: String) {
            if (on) addAll(listOf("derive/^$a/$b/", "derive/^$b([^h])/$a\$1/"))
        }
        fun swap(on: Boolean, a: String, b: String) {
            if (on) addAll(listOf("derive/^$a/$b/", "derive/^$b/$a/"))
        }
        fun end(on: Boolean, a: String) {
            if (on) addAll(listOf("derive/${a}g(\\d?)\$/$a\$1/", "derive/$a(\\d?)\$/${a}g\$1/"))
        }
        pair(f.zhZ, "zh", "z")
        pair(f.chC, "ch", "c")
        pair(f.shS, "sh", "s")
        swap(f.nL, "n", "l")
        swap(f.fH, "f", "h")
        swap(f.rL, "r", "l")
        end(f.anAng, "an")
        end(f.enEng, "en")
        end(f.inIng, "in")
    }

    private fun fuzzy(f: AYSettings.Fuzzy): String {
        val rules = fuzzyRules(f)
        return if (rules.isEmpty()) "" else "  speller/algebra/+:\n" + rules.joinToString("") { "    - $it\n" }
    }

    /** Writes changed files into the Rime user directory. Returns the config hash. */
    fun write(settings: AYSettings, dir: File): String {
        val out = render(settings)
        dir.mkdirs()
        for ((name, content) in out.files) {
            val file = File(dir, name)
            if (!file.exists() || file.readText() != content) file.writeWhole(content.toByteArray())
        }
        return out.hash
    }
}

/** The whole file or nothing: another thread, or the next start, never sees half of it. */
fun File.writeWhole(data: ByteArray) = synchronized(path.intern()) {   // two that write the same file would take it from each other
    val temp = File(parentFile, ".$name.tmp")
    temp.writeBytes(data)
    if (!temp.renameTo(this)) {
        delete()
        check(temp.renameTo(this)) { "cannot write $name" }
    }
}
