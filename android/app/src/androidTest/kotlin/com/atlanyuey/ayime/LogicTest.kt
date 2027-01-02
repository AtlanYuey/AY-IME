package com.atlanyuey.ayime

import androidx.test.platform.app.InstrumentationRegistry
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.DataInstaller
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.EngineState
import com.atlanyuey.ayime.engine.Folders
import com.atlanyuey.ayime.keyboard.Language
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters
import java.io.File

/** What the keyboard makes of the keys, as on iOS (ScreensTests.swift). */
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class LogicTest {
    private val hand = Hand
    private val languageKey = "切换语言，上滑选择"

    private fun expect(text: String, what: String) = hand.waitFor("$what: '$text'", 5) { hand.text() == text }
    private fun offers(word: String) = hand.waitFor("$word is offered", 6) { word in hand.candidatesNow() }
    private fun choose(word: String) { offers(word); hand.tap(word) }
    private fun digit(key: String) = hand.flick(key, -44)
    private fun uses(language: Language, what: String) = hand.waitFor("$what: $language", 3) { hand.language() == language }

    @Before
    fun before() {
        hand.start()
        hand.main { Settings.change { AYSettings(input = AYSettings.Input(sense = false)) } }
    }

    @Test
    fun a_spanish() {
        hand.open()
        hand.tap(languageKey)
        uses(Language.ENGLISH, "a tap")
        hand.type("hello")
        hand.tap("空格")
        hand.log("english: '${hand.text()}'")
        hand.open()
        hand.tap(languageKey)
        uses(Language.CHINESE, "back")
        hand.flick(languageKey, -44)
        uses(Language.SPANISH, "up")
        hand.picture("spanish-empty")
        hand.type("tambien")
        hand.picture("spanish-typing")
        hand.tap("空格")
        expect("También ", "the accent was missing")
        hand.type("me")
        hand.tap("空格")
        choose("gusta")
        expect("También me gusta ", "a word that follows")
        hand.picture("spanish-next")
        hand.tap(",")
        expect("También me gusta,", "no space in front of a comma")
        hand.tap("空格")
        hand.type("ano")
        hand.tap("空格")
        expect("También me gusta, año ", "ñ")
        hand.tap("删除")
        expect("También me gusta, ano", "taken back")
        hand.tap("空格")
        expect("También me gusta, ano ", "and it stays")
        hand.flick("E", 44)
        hand.log("down on e: '${hand.text()}'")
        hand.flick("E", -44)
        hand.log("up on e: '${hand.text()}'")
        hand.tap(languageKey)
        uses(Language.CHINESE, "back to Chinese")
    }

    @Test
    fun b_edit() {
        hand.open()
        hand.chinese()
        hand.type("nihao")
        hand.tap("空格")
        expect("你好", "typed")
        if (hand.has("关闭联想")) hand.tap("关闭联想")
        hand.tap("文字编辑")
        Thread.sleep(300)
        hand.tap("光标左移", 200)
        hand.tap("删除", 200)
        expect("好", "left, then deleted")
        hand.tap("行尾", 200)
        hand.tap("选择", 200)
        hand.tap("光标左移", 200)
        hand.picture("edit-selection")
        hand.tap("剪切", 300)
        expect("", "cut")
        hand.tap("粘贴", 300)
        expect("好", "and back")
        hand.tap("返回键盘")
    }

    @Test
    fun c_signs() {
        hand.open()
        hand.chinese()
        hand.type("qiwen")
        choose("气温")
        hand.flick("E", -44)
        digit("P")
        hand.log("number: '${hand.text()}'")
        hand.type("du")
        offers("℃")
        hand.picture("sign")
        hand.tap("℃")
        expect("气温 30℃", "the sign")
        hand.tap("，")
        hand.type("haha")
        hand.tap("空格")
        choose("😂")
        expect("气温 30℃，哈哈😂", "a face behind the word")
    }

    @Test
    fun d_typesetting() {
        hand.open()
        hand.chinese()
        hand.type("wo"); hand.tap("空格")
        hand.type("you"); choose("有")
        digit("E")
        expect("我有 3", "a space in front of the number")
        hand.type("liang"); choose("辆")
        hand.type("qiche"); hand.tap("空格")
        expect("我有 3 辆汽车", "and behind it")
        repeat(3) { hand.tap("删除", 120) }
        expect("我有 3", "the space goes with the last character behind it")
        hand.tap("删除", 120)
        expect("我有", "the one before as well")
        hand.open()
        hand.type("yueying"); hand.tap("空格")
        hand.tap("Shift")
        hand.type("a")
        expect("月影A", "the name of this keyboard")
        hand.open()
        hand.type("hao"); choose("好")
        hand.tap("Shift")
        hand.type("a")
        expect("好 A", "any other word")
    }

    @Test
    fun e_pairs() {
        hand.open()
        hand.chinese()
        hand.tap("123"); hand.tap("符号")
        hand.log("symbols: ${hand.places().map { it.first }}")
        hand.tap("《", 200)
        expect("《》", "both at once")
        assertEquals("between them", 1, hand.caret())
        hand.tap("删除", 200)
        expect("", "an empty pair goes as a whole")
        hand.tap("《", 200)
        hand.tap("返回"); hand.tap("返回")
        hand.type("yueying"); hand.tap("空格")
        expect("《月影》", "typed between them")
        hand.moveCaret(4)
        hand.tap("删除", 200)
        expect("《月影", "behind the right one only that goes")
    }

    @Test
    fun f_capitals() {
        hand.open()
        hand.chinese()
        hand.tap("Shift")
        hand.type("a")
        expect("A", "a capital is in the text at once")
        hand.type("ni")
        hand.tap("空格")
        hand.log("after a capital: '${hand.text()}'")
        hand.open()
        hand.type("nihao")
        digit("Q")
        expect("你好 1", "a number comes behind the word")
    }

    @Test
    fun g_traditional() {
        hand.open()
        hand.chinese()
        hand.tap("繁体输出")
        hand.type("yueying")
        hand.log("traditional: ${hand.candidates()}")
        hand.type("shurufa")
        offers("月影輸入法")
        hand.picture("traditional")
        hand.tap("空格")
        hand.main { Settings.change { it.copy(input = it.input.copy(traditional = false)) } }
    }

    @Test
    fun h_nine() {
        hand.open()
        hand.chinese()
        hand.tap("切换到九键")
        Thread.sleep(300)
        for (key in listOf("MNO", "GHI", "GHI", "ABC", "MNO")) hand.tap(hand.places().first { it.first.uppercase() == key || key in it.first.uppercase() }.second).also { Thread.sleep(90) }
        offers("你好")
        hand.picture("nine-nihao")
        assertEquals("only the pinyin above the candidates", "ni hao", hand.main { com.atlanyuey.ayime.engine.Engine.snapshot().preedit })
        hand.tap("你好")
        expect("你好", "with nine keys")
        hand.tap("关闭联想")
        hand.tap("切换到全键盘")
    }

    @Test
    fun i_delete() {
        hand.open(with = "月影输入法真好用")
        hand.chinese()
        hand.hold("删除", 1200)
        Thread.sleep(200)
        val left = hand.text()
        hand.log("held: '$left'")
        assertTrue("holding deletes more than one", left.length < 7)
        hand.open()
        hand.type("nihaoshijie")
        hand.tap("删除")
        hand.log("one letter less: ${hand.main { com.atlanyuey.ayime.engine.Engine.snapshot().input }}")
        hand.tap("展开候选", 300)
        hand.picture("panel")
        hand.tap("重输")
        hand.waitFor("nothing is being typed", 3) { !com.atlanyuey.ayime.engine.Engine.snapshot().isComposing }
        expect("", "all gone")
    }

    @Test
    fun j_translate() {
        hand.open()
        hand.chinese()
        hand.tap("AI 翻译")
        Thread.sleep(500)
        hand.picture("translate")
        hand.log("translate: ${hand.places().map { it.first }.takeLast(20)}")
        hand.tap("AI 翻译")
    }

    /** A word that 万象 has taken out and one that it has added, as an update brings them. */
    @Test
    fun k_changedWords() {
        val changes = File(Folders.rimeUser, "ay_main.txt")
        val list = File(Folders.rimeUser, "dicts/jichu.dict.yaml")
        val before = changes.takeIf(File::exists)?.readBytes()
        fun compile() {
            val last = EngineState.load().deployed
            hand.main { Deployer.run() }
            hand.waitFor("compiled", 240) { EngineState.load().deployed > last && Deployer.state.value == Deployer.State.Idle }
            hand.open()
            hand.chinese()
            hand.type("tushuguan")
            Thread.sleep(600)
            hand.log("candidates: ${hand.candidates()}, list of its own: ${list.exists()}")
        }
        try {
            changes.writeText("AYW1 v99.1\n=jichu\n-图书馆\ttú shū guǎn\n+图蔬管\ttú shū guǎn\t900000\n")
            compile()
            offers("图蔬管")
            hand.picture("changed-words")
            assertEquals("the version that is shown", "99.1", DataInstaller.wanxiangVersion(InstrumentationRegistry.getInstrumentation().targetContext))
        } finally {
            if (before != null) changes.writeBytes(before) else changes.delete()
        }
        compile()
        offers("图书馆")
        assertTrue("the old word is back, the new one gone", "图蔬管" !in hand.candidatesNow())
        hand.tap("重输".takeIf(hand::has) ?: "空格")
    }
}
