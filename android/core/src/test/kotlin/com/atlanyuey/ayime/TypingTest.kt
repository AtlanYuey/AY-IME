package com.atlanyuey.ayime

import com.atlanyuey.ayime.Checks.Companion.checks
import com.atlanyuey.ayime.predict.*
import org.junit.Test

/** The cases of ios/CoreTests/main.swift. */
class TypingTest {
    private val words by lazy { NextWords.open(Cases.table("next_words.tsv"))!! }
    private val letters by lazy { LetterModel.read(Cases.table("letters.bin").readBytes())!! }
    private val spanish by lazy { LatinWords(Cases.table("es_words.tsv").readBytes(), NextWords.open(Cases.table("es_next.tsv"))!!) }

    @Test fun nextWords() = checks {
        check("人工 → 智能", words.after("人工").first() == "智能") { words.after("人工") }
        check("the longest known ending counts", words.after("我想学习人工").first() == "智能") { words.after("我想学习人工") }
        check("今天", "晚上" in words.after("今天")) { words.after("今天") }
        check("nothing after an unknown word", words.continuations("囧囧囧").isEmpty())
        check("nothing after nothing", words.after("").isEmpty())
        check("first and last line", words.continuations("一").isNotEmpty() && words.continuations("龙").isNotEmpty())
        same("model and table", listOf("小", "困", "累", "点"), NextWords.merge(listOf("小", "累", "困"), listOf("困", "点", "小")))
    }

    @Test fun history() = checks {
        val history = WordHistory()
        history.learn("开会", "明天", 1.0)
        check("once is no habit", history.words("明天").isEmpty() && history.words("明天", rest = true) == listOf("开会"))
        history.learn("开会", "明天", 2.0)
        history.learn("hello", "明天", 3.0)
        same("twice is", listOf("开会"), history.words("明天"))
        for (i in 0 until 12) history.learn((0x4E00 + i).toChar().toString(), "明天", 10.0 + i)
        check("eight are kept, the habit and the newest among them",
            history.entries("明天").size == 8 && history.words("明天") == listOf("开会") && (0x4E00 + 11).toChar().toString() in history.words("明天", true))
        for (i in 0 until 1600) history.learn("好", (0x5000 + i).toChar().toString(), 100.0 + i)
        check("bounded", history.size <= WordHistory.MAX_WORDS && history.entries("明天").isEmpty()) { history.size }
    }

    private fun cost(c: Char, after: String, language: LetterModel.Language = LetterModel.Language.PINYIN) = letters.costs(after, language)!![c - 'a']

    @Test fun letterModel() = checks {
        check("zh is followed by o, not by p", cost('o', "zh") + 2 < cost('p', "zh"))
        check("the end of the text counts", cost('g', "woxiangzho") > cost('n', "woxiangzho"))
        check("capitals and separators", letters.costs("ZH", LetterModel.Language.PINYIN)!!.contentEquals(letters.costs("'zh", LetterModel.Language.PINYIN)))
        check("English", cost('h', "t", LetterModel.Language.WORDS) + 1 < cost('x', "t", LetterModel.Language.WORDS))
        check("a letter is never impossible", letters.costs("zh", LetterModel.Language.PINYIN)!!.all { it < 7 })
        val es = LetterModel.read(Cases.table("es_letters.bin").readBytes())!!.costs("q", LetterModel.Language.WORDS)!!
        check("Spanish", es[20] + 2 < es[23])
    }

    @Test fun touchAreas() = checks {
        val keys = listOf("qwertyuiop", "asdfghjkl", "zxcvbnm").flatMapIndexed { row, line ->
            line.mapIndexed { i, c -> KeyTargets.Key(c - 'a', (i + listOf(0.0, 0.5, 1.5)[row]) * 38 + 2.75, row * 55 + 5.0, 32.5, 45.0) }
        }
        fun hit(x: Double, y: Double, after: String) = KeyTargets.key(x, y, keys, letters.costs(after, LetterModel.Language.PINYIN)!!)?.let { 'a' + keys[it].letter }
        fun middle(c: Char) = keys.first { it.letter == c - 'a' }
        val (o, p, i) = listOf('o', 'p', 'i').map(::middle)
        same("between o and p after zh: o", 'o', hit((o.midX + p.midX) / 2 + 2, o.midY, "zh"))
        same("between i and o after d: i", 'i', hit((o.midX + i.midX) / 2, o.midY, "d"))
        for (key in keys) for (text in listOf("", "zh", "x", "ni", "shuan")) for ((dx, dy) in listOf(-7.0 to -10.0, 7.0 to 10.0, 0.0 to 0.0)) {
            same("the middle of a key always gives it", 'a' + key.letter, hit(key.midX + dx, key.midY + dy, text))
        }
    }

    @Test fun pairs() = checks {
        fun plan(c: Char, text: String) = text.split('|').let { Pairs.plan(c, it[0], it[1]) }   // | is the caret
        val plain = Pairs.Edit.Plain
        val step = Pairs.Edit.Step
        fun pair(c: Char) = Pairs.Edit.Pair(c)
        check("an opening symbol brings its other half", plan('《', "我看过|") == pair('》') && plan('“', "|") == pair('”'))
        check("the closing one steps over", plan('》', "《红楼梦|》") == step && plan('”', "他说“好|”。") == step)
        check("a closing one alone stays alone", plan('）', "1|") == plain && plan('》', "|》") == plain)
        check("only the opening one is missing", plan('（', "见|上文）") == plain)
        check("a complete pair behind does not matter", plan('（', "见|（上文）") == pair('）'))
        check("pairs inside pairs", plan('《', "（见|）") == pair('》') && plan('（', "（见|）") == pair('）'))
        check("another line does not count", plan('（', "见|\n上文）") == pair('）') && plan('）', "（\n见|）") == plain)
        check("no pairs for the rest", plan('，', "a|") == plain && plan('A', "|") == plain)
        check("an empty pair", Pairs.isEmpty("看《", "》。") && !Pairs.isEmpty("《红", "》"))
    }

    private fun first(text: String, n: Int = 1, chinese: Boolean = true) = SymbolGuess.row(text, chinese, pairs = true).take(n)

    @Test fun symbols() = checks {
        for ((text, wanted) in listOf(
            "打了8" to "%", "3+5" to "=", "2026" to "年", "2026-12" to "-", "下午3" to "点", "12.5" to "%",
            "你好" to "，", "你在干什么" to "？", "今天天气不错，我们去公园" to "。", "太好啦" to "！", "他说" to "：",
            "苹果、香蕉" to "、", "（见上文" to "）", "《红楼梦" to "》", "他说：" to "“”", "" to "“”", "价格¥99" to ".",
            "me@example" to ".",
        )) same("after $text", listOf(wanted), first(text))
        check("English marks", first("hello", chinese = false) == listOf(",") && first("5", chinese = false) == listOf("%"))
        for (text in listOf("", "8", "你好", "abc", "你好。", "（")) {
            val row = SymbolGuess.row(text, chinese = true, pairs = false)
            check("every mark once after [$text]", row.toSet().size == row.size && row.all { it.length == 1 } && "？" in row && "》" in row) { row }
        }
        check("temperature", first("气温30") == listOf("℃") && first("30") == listOf("%") && first("30", chinese = false) == listOf("%"))
    }

    @Test fun units() = checks {
        same("temperature", listOf("℃", "度"), UnitGuess.after("今天气温30").take(2))
        same("alcohol", "°", UnitGuess.after("这个酒精是30").first())
        same("angle", "°", UnitGuess.after("向左旋转45").first())
        same("price", "元", UnitGuess.after("这件衣服卖120").first())
        check("the nearest word counts", UnitGuess.after("天气热，买了3").first() == "元" && UnitGuess.after("买了温度计，现在36.5").first() == "℃")
        check("year, month, day", UnitGuess.known("2026") == listOf("年") && UnitGuess.known("2026年12").first() == "月" && UnitGuess.known("12月5").first() == "日")
        check("only this sentence", UnitGuess.known("今天很热。我有3").isEmpty())
        check("no units", listOf("iPhone17", "度", "3+5", "13800138000").all { UnitGuess.after(it).isEmpty() })
        val faces = Faces("# x\n哈哈 笑死\t😂\t(≧▽≦)\n猫\t🐱")
        check("faces", faces.after("笑死") == listOf("😂", "(≧▽≦)") && faces.after("猫") == listOf("🐱") && faces.after("狗").isEmpty())
    }

    @Test fun spanish() = checks {
        for ((typed, wanted) in listOf(
            "tambien" to "también", "espana" to "España", "Espana" to "España", "ano" to "año", "verguenza" to "vergüenza",
            "TAMBIEN" to "TAMBIÉN", "numero" to "número", "aqui" to "aquí", "madrid" to "Madrid",
        )) {
            val offer = spanish.offer(typed, "")
            check("accents of $typed", offer.replaces && offer.items.take(2) == listOf(wanted, typed)) { offer }
        }
        for (typed in listOf("esta", "si", "que", "hacia", "papa", "canción", "mi", "Atlan", "xqzt", "hola")) {
            val offer = spanish.offer(typed, "")
            check("$typed stays", !offer.replaces && offer.items.first() == typed) { offer }
        }
        check("slips", "gracias" in spanish.offer("graicas", "").items && "gracias" in spanish.offer("grcias", "").items)
        check("á was typed", spanish.offer("está", "").items.all { it.startsWith("está") })
        check("the word before counts", "días" in spanish.offer("d", "buenos ").items.take(3))
        check("no more than nine", spanish.offer("c", "").items.size == 9)
        check("what follows", spanish.follow("Buenos ").first() == "días" && "mucho" in spanish.follow("me gusta "))
        check("a sentence begins", spanish.follow("Hola. ").all { it[0].isUpperCase() } && spanish.follow("Hola. ").isNotEmpty())
        check("nothing follows", listOf("uno, ", "hol", "30 ").all { spanish.follow(it).isEmpty() })
        for (line in Cases.lines("tools/latin/cases.txt").filter(String::isNotEmpty)) {
            val (asked, wanted) = line.split('\t')
            val (front, typed) = asked.split('|')
            val offer = spanish.offer(typed, front)
            val mark = if (typed.isEmpty()) "→" else if (offer.replaces) "!" else " "
            same("all editions: $asked", wanted, (listOf(mark) + if (typed.isEmpty()) spanish.follow(front) else offer.items).joinToString(" "))
        }
    }

    @Test fun touches() = checks {
        check("a tap that slips up is the letter", !Flick.counts(3.0, -26.0, 42.0, typing = false))
        check("more so while typing", !Flick.counts(3.0, -36.0, 42.0, typing = true))
        check("a real flick", Flick.counts(6.0, -34.0, 42.0, typing = false) && Flick.counts(6.0, 46.0, 42.0, typing = true))
        check("diagonal is no flick", !Flick.counts(26.0, -36.0, 42.0, typing = false))
        check("it stays until the finger returns", Flick.counts(20.0, -22.0, 42.0, typing = false, active = true) && !Flick.counts(0.0, -14.0, 42.0, typing = false, active = true))
        check("a quick tap that slips is a tap", Tap.counts(18.0, 6.0, 0.09) && Tap.counts(4.0, 30.0, 0.12))
        check("a slow one that lies still, too", Tap.counts(6.0, 3.0, 1.5))
        check("scrolling is not", !Tap.counts(40.0, 5.0, 0.1) && !Tap.counts(20.0, 2.0, 0.4))
        check("a letter whose touch the system takes away", Tap.survivesCancel(5.0, 0.08) && !Tap.survivesCancel(40.0, 0.08) && !Tap.survivesCancel(2.0, 2.0))
        check("a space that slips is no caret", !Tap.dragsCaret(24.0, 0.09) && Tap.dragsCaret(18.0, 0.3) && Tap.dragsCaret(60.0, 0.1))
        check("a slow space is a space", Tap.isSlowSpace(false, 0.45) && !Tap.isSlowSpace(true, 0.45) && !Tap.isSlowSpace(false, 1.0))
        check("a little above the first row", Tap.reachesKeys(5.0, false, false, true) && Tap.reachesKeys(12.0, true, false, true) && Tap.reachesKeys(12.0, false, true, false))
        check("but not on a candidate or a button", !Tap.reachesKeys(12.0, false, true, true) && !Tap.reachesKeys(12.0, false, false, false) && !Tap.reachesKeys(18.0, true, true, false))
    }

    @Test fun modes() = checks {
        for ((input, text, key) in listOf(
            Triple("v", "1", '1'), Triple("v", "-", '-'), Triple("v", "，", null), Triple("v123", "×", '*'), Triple("v123", "÷", '/'),
            Triple("v12", "：", ':'), Triple("v12", "=", '='), Triple("v12", "，", null), Triple("video", "1", null), Triple("nihao", "1", null),
            Triple("vu", "4", '4'), Triple("vu4", "e", 'e'), Triple("vue", "1", null), Triple("vsqrt(", "2", '2'), Triple("v12", "12", null),
        )) same("v mode: $input + $text", key, ModeKeys.key(text, input))
    }

    @Test fun nineKeys() = checks {
        check("every syllable", PinyinSyllables.all.size == 413 && PinyinSyllables.all.all { s -> T9Pinyin.code(s).length == s.length })
        val choices = T9Pinyin.choices("64426")
        check("longest first", "ni" in choices && "mi" in choices && choices.indexOf("ni") < choices.indexOf("n")) { choices }
        check("the first digit alone", choices.takeLast(1) == listOf("o") || "o" in choices) { choices }
        same("a choice", "ni426", T9Pinyin.apply("ni", "64426"))
        same("the next one is kept apart", "ni'hao", T9Pinyin.apply("hao", "ni426"))
        same("too long", null, T9Pinyin.apply("zhuang", "64"))
    }

    @Test fun typesetting() = checks {
        var count = 0
        for (row in Cases.lines("shared/typeset/cases.txt")) {
            if (row.isEmpty() || row.startsWith("#")) continue
            val part = row.split('\t').map { it.replace("\\n", "\n") }
            check("four columns: $row", part.size == 4)
            val written = Typeset.fit(part[2], part[0], Typeset.Kind.valueOf(part[1].uppercase()))
            same(row, part[3], written.replace(Typeset.MARK, '_').replace(Typeset.BACK, '<'))
            count++
        }
        check("$count examples", count > 90)
        same("several at once", "等等…… 3", Typeset.plain("等等。。${Typeset.BACK}${Typeset.BACK}……${Typeset.MARK}3"))
    }

    /** Types and deletes like the keyboard does. */
    private class Page(var text: String = "") {
        val spaces = AddedSpaces()
        fun type(s: String, kind: Typeset.Kind = Typeset.Kind.WORD) {
            val settled = Typeset.settle(Typeset.fit(s, text, kind, spaces.wanted(text)))
            repeat(settled.backs) {
                text = text.dropLast(1)
                spaces.deleted()
            }
            text += spaces.take(settled.text)
        }

        fun delete() {
            val also = spaces.deleted()
            if (!also && text.endsWith(' ')) spaces.decline(text.dropLast(1))
            text = text.dropLast(if (also) 2 else 1)
        }
    }

    @Test fun addedSpaces() = checks {
        val page = Page()
        page.type("我有"); page.type("3", Typeset.Kind.KEY); page.type("辆汽车")
        same("我有 3 辆汽车", "我有 3 辆汽车", page.text)
        repeat(3) { page.delete() }
        same("the space goes with the last character behind it", "我有 3", page.text)
        page.delete()
        same("also the one before", "我有", page.text)
        page.type("5", Typeset.Kind.KEY)
        same("it comes again", "我有 5", page.text)
        page.text = "我有 "   // the caret behind the space, one deletion: gone, and it stays away
        page.spaces.forget()
        page.delete()
        page.type("5", Typeset.Kind.KEY)
        same("a space that was deleted does not come back", "我有5", page.text)
        page.type("辆")
        same("elsewhere it does", "我有5 辆", page.text)
        page.text = ""
        page.type("我有"); page.type("5", Typeset.Kind.KEY)
        same("a new text begins anew", "我有 5", page.text)
        repeat(3) { page.type("。") }
        same("。。。 is ……", "我有 5……", page.text)
        repeat(3) { page.delete() }
        same("counted right behind an ellipsis", "我有", page.text)
    }

    @Test fun mirror() = checks {
        val m = TextMirror()
        m.told("今天我们", "。", 4)
        m.wrote("一起")
        m.wrote("吃饭")
        check("ahead of the app", m.chinese == "今天我们一起吃饭" && m.caret == 8)
        check("the app catches up", m.reported(6) && m.reported(8) && !m.reported(3))
        m.told("今天，", "", 3)
        check("nothing behind a comma", m.chinese.isEmpty())
        m.wrote("你好")
        same("only what is behind it", "你好", m.chinese)
        m.deletedBefore(1)
        check("deleted", m.chinese == "你" && m.reported(5) && m.reported(4))
        check("an app that skips reports", m.also { it.wrote("a"); it.wrote("b") }.reported(6) && !m.reported(5))
        m.told("第一行有八个字呢\n第二", "行\n三", 11)
        same("up: same column", -(2 + 1 + 6), m.vertical(up = true))
        same("down: a shorter line", 3, m.vertical(up = false))
        check("line ends", m.toLineStart == -2 && m.toLineEnd == 1)
        m.moved(m.vertical(up = true))
        check("up on the first line: its start", m.vertical(up = true) == -2 && m.before == "第一")
        m.told("abc\n", "", 4)
        check("from an empty line", m.vertical(up = true) == -4 && m.vertical(up = false) == 0)
        m.told("家👨‍👩‍👧", "😀a", 9)
        check("one person's character at a time", m.step(right = false) == -8 && m.step(right = true) == 2) { "${m.step(false)} ${m.step(true)}" }
        m.told("Hola tam", "", 8)
        check("words", m.word == "tam" && m.front == "Hola ")
    }
}
