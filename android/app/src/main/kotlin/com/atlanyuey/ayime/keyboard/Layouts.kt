package com.atlanyuey.ayime.keyboard

import com.atlanyuey.ayime.engine.AYSettings.BottomRow

/** Which set of keys is showing. */
enum class Page { LETTERS, NUMBERS, SYMBOLS }

enum class Shift { OFF, ON, LOCKED }

/** What the letter keys write, and the sign for it on the language key. */
enum class Language(val title: String, val mark: String) {
    CHINESE("中文", "中"), ENGLISH("English", "英"), SPANISH("Español", "西")
}

/** What a text field is for. */
enum class FieldKind { TEXT, NUMBER, PHONE, EMAIL, URL, WEB_SEARCH, ASCII, NAME }

/** What a key does. [Controller] decides how that reaches the engine or the text. */
sealed interface KeyAction {
    data class Character(val text: String) : KeyAction

    /** 九键 2…9 */
    data class Digit(val digit: Char) : KeyAction

    /** 九键 1, 分词 */
    data object Separator : KeyAction
    data object Backspace : KeyAction
    data object Space : KeyAction
    data object Return : KeyAction
    data object Shift : KeyAction
    data class ToPage(val page: Page) : KeyAction
    data object ToggleLanguage : KeyAction

    /** Chosen above the language key. */
    data class Use(val language: Language) : KeyAction
    data object NextKeyboard : KeyAction

    /** 重输: away with what is being typed. */
    data object Reinput : KeyAction

    /** Swipe up on delete: everything before the caret. */
    data object ClearAll : KeyAction

    /** Swipe down on delete: brings back what was cleared. */
    data object Restore : KeyAction
    data object None : KeyAction
}

/** One of the things in the bubble above a key that is held, or pushed up if it has no [KeyModel.alternate]. */
data class KeyChoice(val title: String, val action: KeyAction)

data class KeyModel(
    val action: KeyAction,
    val title: String = "",
    /** Small: the digit on the nine keys, what a swipe gives. */
    val subtitle: String = "",
    val icon: Icon? = null,
    /** The character for a swipe up or down. */
    val alternate: String? = null,
    /** … another one for down. */
    val alternateDown: String? = null,
    val choices: List<KeyChoice> = emptyList(),
    val role: Role = Role.CHARACTER,
    /** Shows a balloon while it is pressed. */
    val callout: Boolean = false,
    val repeats: Boolean = false,
    val accented: Boolean = false,
) {
    enum class Role { CHARACTER, FUNCTION, RETURN, SPACE, LANGUAGE, NINE }

    /** What TalkBack says, and the tests look for. */
    val name: String
        get() = when (action) {
            KeyAction.Backspace -> "删除"
            KeyAction.Shift -> "Shift"
            KeyAction.Space -> "空格"
            KeyAction.NextKeyboard -> "下一个键盘"
            KeyAction.ToggleLanguage -> "切换语言，上滑选择"
            else -> title
        }
}

/** A key on a grid measured in units. */
data class PlacedKey(val model: KeyModel, val x: Float, val y: Float, val width: Float, val height: Float = 1f)

data class Layout(
    val keys: List<PlacedKey>,
    /** 九键 and the number keypad have a list at the left, [Layouts.PAD_SIDE] wide and three rows high. */
    val isPad: Boolean = false,
    val columns: Float = 10f,
    val rows: Int = 4,
) {
    fun sameShape(other: Layout): Boolean = isPad == other.isPad && keys.size == other.keys.size && keys.zip(other.keys).all { (a, b) ->
        a.x == b.x && a.y == b.y && a.width == b.width && a.height == b.height
    }
}

/** What changes what the keys show. */
data class LayoutContext(
    val language: Language = Language.CHINESE,
    val page: Page = Page.LETTERS,
    /** Where 返回 on the symbols page goes: to the page whose 符 opened it. */
    val symbolsReturn: Page = Page.NUMBERS,
    val shift: Shift = Shift.OFF,
    val nineKeys: Boolean = false,
    val bottomRow: BottomRow = BottomRow.NUMBERS,
    val needsGlobe: Boolean = false,
    val field: FieldKind = FieldKind.TEXT,
    val returnTitle: String = "换行",
    val returnAccented: Boolean = false,
) {
    val chinese: Boolean get() = language == Language.CHINESE
}

/**
 * Every page is 10 units wide. The key that opens a page and the key that leaves it are in the
 * same place:
 *  - [BottomRow.NUMBERS]: 123 | ， | space | 中英 | return. 123 (letters) ↔ 返回 (numbers) at the left,
 *    符号 (numbers, 九键) ↔ 返回 (symbols) next to it.
 *  - [BottomRow.SYMBOLS]: 符号 | 中英 | ， | space | 。 | 123 | return. 符号 ↔ 返回 (symbols) at the left,
 *    123 ↔ 返回 (numbers) near the right.
 */
object Layouts {
    private const val SWITCH = 2f
    private const val SYMBOLS = 2.1f
    private const val LEFT_SYMBOLS = 1.25f
    private const val RIGHT_SWITCH = 7.2f
    private const val RIGHT_SWITCH_WIDTH = 1.2f

    /** 九键 and number keypad: list | three keys | function column, as wide as the list. */
    const val PAD_SIDE = 1.83f
    private const val PAD_KEY = (10 - 2 * PAD_SIDE) / 3

    private fun pad(m: KeyModel, column: Int, row: Int, height: Float = 1f) = PlacedKey(
        m, if (column == 0) 0f else PAD_SIDE + (column - 1) * PAD_KEY, row.toFloat(), if (column == 0 || column == 4) PAD_SIDE else PAD_KEY, height,
    )

    fun make(c: LayoutContext): Layout = when (c.page) {
        Page.LETTERS -> if (c.nineKeys && c.chinese) nineKeys(c) else letters(c)
        Page.NUMBERS -> numbers(c)
        Page.SYMBOLS -> symbols(c)
    }

    // ---- 26 键

    private fun hints(vararg rows: Pair<String, String>): Map<Char, String> =
        rows.flatMap { (letters, signs) -> letters.zip(signs) { a, b -> a to b.toString() } }.toMap()

    /** What swiping a letter up or down types, shown small above it. */
    private val chineseHints = hints("qwertyuiop" to "1234567890", "asdfghjkl" to "-/：；（）～“”", "zxcvbnm" to "@·#`？！…")
    private val englishHints = hints("qwertyuiop" to "1234567890", "asdfghjkl" to "-/:;()~\"'", "zxcvbnm" to "@&#`?!…")

    /** ñ has a key of its own, a swipe down gives a vowel its accent, and ¿ ¡ lie beside ? !. */
    private val spanishHints = hints("qwertyuiop" to "1234567890", "asdfghjklñ" to "@/:;()¿?\"'", "zxcvbnm" to "-€#+¡!…")
    private val accents = mapOf(
        'a' to listOf("á", "ª"), 'e' to listOf("é"), 'i' to listOf("í"), 'o' to listOf("ó", "º"), 'u' to listOf("ú", "ü"),
        'n' to listOf("ñ"), 'c' to listOf("ç"),
    )

    private fun letters(c: LayoutContext): Layout {
        val keys = ArrayList<PlacedKey>()
        val spanish = c.language == Language.SPANISH
        // Chinese shows capitals; English follows Shift.
        val upper = c.chinese || c.shift != Shift.OFF
        val hints = if (spanish) spanishHints else if (c.chinese) chineseHints else englishHints

        fun letter(ch: Char, x: Float, y: Int) {
            val hint = hints[ch]
            var model = KeyModel(
                KeyAction.Character(ch.toString()), if (upper) ch.uppercase() else ch.toString(), hint.orEmpty(),
                alternate = hint, callout = true,
            )
            val more = accents[ch]
            if (spanish && more != null) {
                model = model.copy(choices = more.map { s ->
                    KeyChoice(if (upper && s != "ª" && s != "º") s.uppercase() else s, KeyAction.Character(s))
                })
                if (ch in "aeiou") model = model.copy(alternateDown = more[0], subtitle = "${model.subtitle} ${more[0]}")
            }
            keys += PlacedKey(model, x, y.toFloat(), 1f)
        }

        "qwertyuiop".forEachIndexed { i, ch -> letter(ch, i.toFloat(), 0) }
        (if (spanish) "asdfghjklñ" else "asdfghjkl").forEachIndexed { i, ch -> letter(ch, i + if (spanish) 0f else 0.5f, 1) }
        val shift = when (c.shift) {
            Shift.OFF -> Icon.SHIFT
            Shift.ON -> Icon.SHIFT_ON
            Shift.LOCKED -> Icon.CAPS_LOCK
        }
        keys += PlacedKey(KeyModel(KeyAction.Shift, icon = shift, role = KeyModel.Role.FUNCTION), 0f, 2f, 1.3f)
        "zxcvbnm".forEachIndexed { i, ch -> letter(ch, 1.5f + i, 2) }
        keys += PlacedKey(backspace, 8.7f, 2f, 1.3f)

        val row = Row(keys)
        val (comma, period) = punctuation(c)
        val globe = c.needsGlobe
        when (c.bottomRow) {
            BottomRow.NUMBERS -> {
                row.add(toNumbers, SWITCH)
                if (globe) row.add(globeKey, 1f)
                row.add(KeyModel(KeyAction.Character(comma), comma, period, alternate = period), 1f)
                row.add(space(c), 10 - row.x - if (globe) 3.1f else 3.25f)
                row.add(language(c), if (globe) 1f else 1.1f)
            }
            BottomRow.SYMBOLS -> {
                row.add(toSymbols, if (globe) 1.15f else LEFT_SYMBOLS)
                if (globe) row.add(globeKey, 1f)
                row.add(language(c), if (globe) 1f else 1.1f)
                val w = if (globe) 0.9f else 1f
                row.add(KeyModel(KeyAction.Character(comma), comma), w)
                row.add(space(c), RIGHT_SWITCH - w - row.x)
                row.add(KeyModel(KeyAction.Character(period), period), w)
                row.add(toNumbers, RIGHT_SWITCH_WIDTH)
            }
        }
        row.add(returnKey(c), 10 - row.x)
        return Layout(keys)
    }

    /** The row with the space bar, filled from the left. */
    private class Row(private val keys: MutableList<PlacedKey>) {
        var x = 0f
            private set

        fun add(m: KeyModel, width: Float) {
            keys += PlacedKey(m, x, 3f, width)
            x += width
        }
    }

    /** The two marks beside the space bar. */
    private fun punctuation(c: LayoutContext): Pair<String, String> = when {
        c.chinese -> "，" to "。"
        c.field == FieldKind.EMAIL -> "@" to "."
        c.field == FieldKind.URL || c.field == FieldKind.WEB_SEARCH -> if (c.bottomRow == BottomRow.NUMBERS) "." to "/" else "/" to "."
        else -> "," to "."
    }

    private val backspace = KeyModel(KeyAction.Backspace, icon = Icon.DELETE, role = KeyModel.Role.FUNCTION, repeats = true)
    private val globeKey = KeyModel(KeyAction.NextKeyboard, icon = Icon.GLOBE, role = KeyModel.Role.FUNCTION)
    private val toSymbols = KeyModel(KeyAction.ToPage(Page.SYMBOLS), "符号", role = KeyModel.Role.FUNCTION)
    private val toNumbers = KeyModel(KeyAction.ToPage(Page.NUMBERS), "123", role = KeyModel.Role.FUNCTION)

    private fun returnKey(c: LayoutContext) =
        KeyModel(KeyAction.Return, c.returnTitle, role = KeyModel.Role.RETURN, accented = c.returnAccented)

    private fun spaceTitle(c: LayoutContext) = when (c.language) {
        Language.CHINESE -> "空格"
        Language.ENGLISH -> "space"
        Language.SPANISH -> "espacio"
    }

    private fun space(c: LayoutContext) = KeyModel(KeyAction.Space, spaceTitle(c), role = KeyModel.Role.SPACE)

    private fun language(c: LayoutContext) = KeyModel(
        KeyAction.ToggleLanguage, c.language.mark, (if (c.chinese) Language.ENGLISH else Language.CHINESE).mark,
        choices = listOf(Language.SPANISH, Language.ENGLISH, Language.CHINESE).map { KeyChoice(it.title, KeyAction.Use(it)) },
        role = KeyModel.Role.LANGUAGE,
    )

    // ---- 数字 / 符号

    /** A keypad as on a phone, shaped like 九键; the bar above it offers punctuation. */
    private fun numbers(c: LayoutContext): Layout {
        fun key(s: String) = KeyModel(KeyAction.Character(s), s, role = KeyModel.Role.NINE)
        val keys = (0..8).mapTo(ArrayList()) { pad(key("${it + 1}"), it % 3 + 1, it / 3) }
        keys += pad(backspace, 4, 0)
        keys += pad(KeyModel(KeyAction.Space, spaceTitle(c), role = KeyModel.Role.FUNCTION), 4, 1)
        keys += pad(if (c.needsGlobe) globeKey else KeyModel(KeyAction.Character("@"), "@", role = KeyModel.Role.FUNCTION), 4, 2)
        keys += pad(returnKey(c), 4, 3)
        keys += pad(key("0"), 2, 3)
        when (c.bottomRow) {
            BottomRow.NUMBERS -> {   // back where 123 was
                keys += pad(KeyModel(KeyAction.ToPage(Page.LETTERS), "返回", icon = Icon.BACK, role = KeyModel.Role.FUNCTION, accented = true), 0, 3)
                keys += pad(toSymbols.copy(role = KeyModel.Role.NINE), 1, 3)
                keys += pad(key("."), 3, 3)
            }
            BottomRow.SYMBOLS -> {
                keys += pad(toSymbols, 0, 3)
                keys += pad(key("."), 1, 3)
                keys += pad(KeyModel(KeyAction.ToPage(Page.LETTERS), "返回", role = KeyModel.Role.NINE), 3, 3)
            }
        }
        return Layout(keys, isPad = true)
    }

    /** Listed beside the number keypad: what goes with numbers. */
    fun numberSymbols(chinese: Boolean): List<String> =
        if (chinese) listOf("%", "+", "-", "*", "/", "=", "×", "÷", "#", "¥", "$", "~", "^", "_", "&", "°", "℃")
        else listOf("%", "+", "-", "*", "/", "=", "#", "$", "€", "£", "¥", "~", "^", "_", "&", "°")

    private fun symbols(c: LayoutContext): Layout {
        val spanish = c.language == Language.SPANISH
        val row1 = (if (c.chinese) "【 】 ｛ ｝ # % ^ * + =" else "[ ] { } # % ^ * + =").split(' ')
        val row2 = when {
            spanish -> "_ \\ | ~ « » € $ º ª"
            c.chinese -> "_ — \\ | ～ 《 》 € & ·"
            else -> "_ \\ | ~ < > € £ ¥ •"
        }.split(' ')
        val row3 = when {
            spanish -> ". , ¿ ? ¡ ! \" @"
            c.chinese -> "… 、 ^_^ ？ ！ ‘ ’ @"
            else -> ". , ? ! ' \" @ $"
        }.split(' ')

        val keys = ArrayList<PlacedKey>()
        fun sign(s: String) = KeyModel(KeyAction.Character(s), s, callout = true)
        row1.forEachIndexed { i, s -> keys += PlacedKey(sign(s), i.toFloat(), 0f, 1f) }
        row2.forEachIndexed { i, s -> keys += PlacedKey(sign(s), i.toFloat(), 1f, 1f) }
        val w = 8.5f / row3.size
        row3.forEachIndexed { i, s -> keys += PlacedKey(sign(s), i * w, 2f, w) }
        keys += PlacedKey(backspace, 8.5f, 2f, 1.5f)

        val row = Row(keys)
        val back = if (c.symbolsReturn == Page.SYMBOLS) Page.NUMBERS else c.symbolsReturn
        val letters = KeyModel(KeyAction.ToPage(Page.LETTERS), if (c.chinese) "拼音" else "ABC", role = KeyModel.Role.FUNCTION)
        val returns = KeyModel(KeyAction.ToPage(back), "返回", role = KeyModel.Role.FUNCTION)
        when (c.bottomRow) {
            BottomRow.NUMBERS -> {   // 拼音 where 123 was; 返回 where the 符号 that opened this page was
                row.add(letters, SWITCH)
                row.add(returns, SYMBOLS)
                if (c.needsGlobe) {
                    row.add(globeKey, 1f)
                    row.add(space(c), 10 - row.x - 2.15f)
                } else {
                    row.add(space(c), 10 - row.x - 3.25f)
                    row.add(language(c), 1.1f)
                }
            }
            BottomRow.SYMBOLS -> {
                row.add(returns, LEFT_SYMBOLS)
                row.add(if (c.needsGlobe) globeKey else language(c), 1.1f)
                row.add(space(c), RIGHT_SWITCH - row.x)
                row.add(if (back == Page.LETTERS) toNumbers else letters, RIGHT_SWITCH_WIDTH)
            }
        }
        row.add(returnKey(c), 10 - row.x)
        return Layout(keys)
    }

    // ---- 九键

    private fun nineKeys(c: LayoutContext): Layout {
        val letters = listOf("", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ")
        val keys = (0..8).mapTo(ArrayList()) { i ->
            val digit = '1' + i
            val action = if (i == 0) KeyAction.Separator else KeyAction.Digit(digit)
            pad(KeyModel(action, if (i == 0) "分词" else letters[i], "$digit", alternate = "$digit", role = KeyModel.Role.NINE), i % 3 + 1, i / 3)
        }
        keys += pad(backspace, 4, 0)
        keys += pad(KeyModel(KeyAction.Reinput, "重输", role = KeyModel.Role.FUNCTION), 4, 1)
        keys += pad(returnKey(c), 4, 2, 2f)
        // In line with the columns above; 符号 stays when there is a globe.
        val left = if (c.bottomRow == BottomRow.NUMBERS) listOf(toNumbers, toSymbols) else listOf(toSymbols, language(c))
        if (c.needsGlobe) {
            keys += PlacedKey(left[0], 0f, 3f, 1.4f)
            keys += PlacedKey(globeKey, 1.4f, 3f, 1.25f)
            keys += PlacedKey(left[1], 2.65f, 3f, PAD_SIDE + PAD_KEY - 2.65f)
        } else {
            keys += pad(left[0], 0, 3)
            keys += pad(left[1], 1, 3)
        }
        keys += pad(space(c), 2, 3)
        keys += pad(if (c.bottomRow == BottomRow.NUMBERS) language(c) else toNumbers, 3, 3)
        return Layout(keys, isPad = true)
    }
}
