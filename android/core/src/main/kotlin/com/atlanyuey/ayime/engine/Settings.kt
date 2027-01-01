package com.atlanyuey.ayime.engine

import com.atlanyuey.ayime.sync.json
import com.atlanyuey.ayime.sync.leaves
import com.atlanyuey.ayime.sync.parseObject
import com.atlanyuey.ayime.sync.with
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject

/**
 * User settings. The JSON layout matches the other editions (docs/SETTINGS.md): devices give
 * each other the parts that they have in common (SettingsLog).
 */
@Serializable
data class AYSettings(
    val version: Int = 1,
    val appearance: Appearance = Appearance(),
    val input: Input = Input(),
    val keyboard: Keyboard = Keyboard(),
    val hotwords: Hotwords = Hotwords(),
    val sync: Sync = Sync(),
) {
    @Serializable
    data class Appearance(
        val theme: Theme = Theme.SYSTEM,
        /** "system" = AtlanYuey Sans, "rounded" = AtlanYuey Sans R, "os" for the font of Android, or
         *  the family name of an imported font. */
        val fontFamily: String = "system",
        /** Candidate text size (dp). */
        val fontSize: Double = 20.0,
        val fontWeight: Int = 400,
        /** Page size used by the engine. */
        val candidateCount: Int = 6,
        /** The pinyin being typed: true above the candidates, false in the text field. */
        val showPinyin: Boolean = true,
        /** "system" or #RRGGBB. */
        val accent: String = "system",
    )

    @Serializable
    data class Input(
        val fuzzy: Fuzzy = Fuzzy(),
        val defaultLayout: Layout = Layout.QWERTY,
        val spaceSelectsFirst: Boolean = true,
        /** 繁体输出 (toolbar 繁 button). */
        val traditional: Boolean = false,
        /** 联想: after a word, the words that often follow it. */
        val nextWords: Boolean = true,
        /** 《 gives 《》 with the caret in between. */
        val pairSymbols: Boolean = true,
        /** 自动排版: 我有 3 辆汽车 (Typeset). */
        val typeset: Boolean = true,
        /** 哈哈 also offers 😂 and (≧▽≦). */
        val faces: Boolean = true,
        /** nijao also offers 你好. */
        val fixTypos: Boolean = true,
        /** 理解前文: a small model reads the text in front of the caret. */
        val sense: Boolean = true,
    )

    @Serializable
    data class Fuzzy(
        @SerialName("zh_z") val zhZ: Boolean = false,
        @SerialName("ch_c") val chC: Boolean = false,
        @SerialName("sh_s") val shS: Boolean = false,
        @SerialName("n_l") val nL: Boolean = false,
        @SerialName("f_h") val fH: Boolean = false,
        @SerialName("r_l") val rL: Boolean = false,
        @SerialName("an_ang") val anAng: Boolean = false,
        @SerialName("en_eng") val enEng: Boolean = false,
        @SerialName("in_ing") val inIng: Boolean = false,
    )

    @Serializable
    data class Keyboard(
        /** 0.85…1.25 */
        val heightScale: Double = 1.0,
        val haptics: Boolean = true,
        val hapticStrength: HapticStrength = HapticStrength.LIGHT,
        val sound: Boolean = true,
        val keyPopup: Boolean = true,
        /** Likely letters reach further, unlikely ones less (KeyTargets). */
        val smartKeys: Boolean = true,
        /** Where the round toolbar buttons sit between the mark and the hide button. */
        val toolbarAlignment: ToolbarAlignment = ToolbarAlignment.CENTER,
        /** What is at the left of the row with the space bar. */
        val bottomRow: BottomRow = BottomRow.NUMBERS,
    )

    @Serializable
    data class Hotwords(val autoUpdate: Boolean = true)

    /** Sync with the other devices (docs/SYNC.md); only used once there are any. */
    @Serializable
    data class Sync(
        val enabled: Boolean = true,
        val clipboard: Boolean = true,
        val dictionary: Boolean = true,
        /** Texts copied here go to the other devices by themselves. */
        val sendCopies: Boolean = true,
        /** AI translation: services, keys and target language. */
        val ai: Boolean = true,
        /** Everything in this file but this part, also through the cloud. */
        val settings: Boolean = true,
    )

    @Serializable
    enum class Theme { @SerialName("system") SYSTEM, @SerialName("light") LIGHT, @SerialName("dark") DARK }

    @Serializable
    enum class Layout { @SerialName("qwerty") QWERTY, @SerialName("t9") T9 }

    @Serializable
    enum class HapticStrength { @SerialName("light") LIGHT, @SerialName("medium") MEDIUM, @SerialName("rigid") RIGID }

    @Serializable
    enum class ToolbarAlignment { @SerialName("leading") LEADING, @SerialName("center") CENTER, @SerialName("trailing") TRAILING }

    @Serializable
    enum class BottomRow { @SerialName("numbers") NUMBERS, @SerialName("symbols") SYMBOLS }

    fun sanitized(): AYSettings = copy(
        appearance = appearance.copy(
            fontSize = appearance.fontSize.coerceIn(14.0, 30.0),
            fontWeight = appearance.fontWeight.coerceIn(100, 900),
            candidateCount = appearance.candidateCount.coerceIn(3, 9),
        ),
        keyboard = keyboard.copy(heightScale = keyboard.heightScale.coerceIn(0.85, 1.25)),
    )

    fun tree(): JsonObject = json.encodeToJsonElement(this).jsonObject

    companion object {
        /** Takes what fits: a member that is missing or of another kind keeps its default, so files of
         *  older and newer versions go on working. */
        fun from(tree: JsonObject): AYSettings {
            var own = AYSettings().tree()
            val defaults = own.leaves()
            for ((path, value) in tree.leaves()) {
                val known = defaults[path] ?: continue
                if (kind(known) == kind(value)) own = own.with(path.split('.'), value)
            }
            return runCatching { json.decodeFromJsonElement<AYSettings>(own) }.getOrDefault(AYSettings()).sanitized()
        }

        fun parse(text: String): AYSettings = parseObject(text)?.let(::from) ?: AYSettings()

        private fun kind(v: Any): Int = when {
            v is JsonArray -> 0
            v !is JsonPrimitive -> 1
            v.isString -> 2
            v.booleanOrNull != null -> 3
            v.doubleOrNull != null -> 4
            else -> 5
        }
    }
}
