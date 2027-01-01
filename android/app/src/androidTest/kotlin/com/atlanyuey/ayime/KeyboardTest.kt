package com.atlanyuey.ayime

import android.os.SystemClock
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Deployer
import com.atlanyuey.ayime.engine.Engine
import com.atlanyuey.ayime.engine.EngineState
import com.atlanyuey.ayime.engine.Folders
import com.atlanyuey.ayime.engine.Sense
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters

/** The real keyboard in a real text field. */
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class KeyboardTest {
    private val hand = Hand

    private fun expect(what: String, text: String) {
        hand.waitFor("$what: '$text'", 6) { hand.text() == text }
    }

    private fun expectCandidate(word: String) = hand.waitFor("$word is offered", 6) { word in hand.view!!.bar.spots().map { it.name } }

    @Before
    fun before() {
        hand.start()
        hand.main { Settings.change { AYSettings(input = AYSettings.Input(sense = false)) } }
    }

    @Test
    fun a_firstStart() {
        val start = SystemClock.elapsedRealtime()
        hand.open()
        hand.picture("first")
        hand.log("keys: ${hand.places().map { it.first }}")
        hand.waitFor("the dictionaries are compiled", 400) { Deployer.state.value == Deployer.State.Idle && EngineState.load().deployed > 0 && Engine.isReady }
        hand.log("compiled after ${(SystemClock.elapsedRealtime() - start) / 1000} s")
        hand.picture("ready")
    }

    @Test
    fun b_typing() {
        hand.open()
        hand.type("nihao")
        expectCandidate("你好")
        hand.picture("nihao")
        hand.tap("空格")
        expect("space takes the first", "你好")
        hand.type("shijie")
        expectCandidate("世界")
        hand.tap("世界")
        expect("a candidate is tapped", "你好世界")
        hand.tap("，")
        expect("comma", "你好世界，")
        hand.tap("删除")
        expect("delete", "你好世界")
        hand.type("nijao")
        expectCandidate("你好")
        hand.picture("nijao")
        repeat(5) { hand.tap("删除") }
        expect("nothing is left of it", "你好世界")
        hand.flick("Q", -34)
        expect("a flick up gives the digit", "你好世界 1")
        hand.picture("flick")
    }

    @Test
    fun c_pages() {
        for (dark in listOf(false, true)) {
            val name = if (dark) "dark" else "light"
            hand.main { Settings.change { s -> s.copy(appearance = s.appearance.copy(theme = if (dark) AYSettings.Theme.DARK else AYSettings.Theme.LIGHT)) } }
            hand.open()
            hand.picture("letters-$name")
            hand.type("yueying")
            hand.picture("candidates-$name")
            hand.tap("展开候选")
            Thread.sleep(400)
            hand.picture("panel-$name")
            hand.tap("收起候选")
            Thread.sleep(300)
            repeat(7) { hand.tap("删除") }
            hand.tap("123")
            hand.picture("numbers-$name")
            hand.tap("符号")
            hand.picture("symbols-$name")
            hand.tap("返回")
            hand.tap("返回")
            hand.tap("文字编辑")
            Thread.sleep(400)
            hand.picture("edit-$name")
            hand.tap("返回键盘")
            hand.tap("剪贴板")
            Thread.sleep(400)
            hand.picture("clipboard-$name")
            hand.log("clipboard: ${hand.places().map { it.first }}")
            hand.tap("收起剪贴板")
            hand.tap("切换到九键")
            hand.picture("nine-$name")
            hand.log("nine: ${hand.places().map { it.first }}")
            hand.tap("切换到全键盘")
        }
    }

    @Test
    fun d_fields() {
        for (name in listOf("send", "search", "password", "pin", "number", "phone", "email", "url")) {
            hand.open(name)
            hand.picture("field-$name")
            hand.log("$name: ${hand.places().map { it.first }}")
        }
        hand.open("password")
        hand.type("abc")
        expect("a password is typed as it is", "abc")
        hand.open("send")
        hand.tap("123")
        hand.tap("5")
        hand.tap("3")
        expect("digits are in the text at once", "53")
        hand.tap("发送")
        hand.waitFor("return sends") { hand.action == android.view.inputmethod.EditorInfo.IME_ACTION_SEND }
    }

    @Test
    fun e_fast() {
        hand.open()
        hand.main { Settings.change { s -> s.copy(input = s.input.copy(fixTypos = false)) } }
        Thread.sleep(500)
        hand.waitFor("the engine is ready", 200) { Engine.isReady && Deployer.state.value == Deployer.State.Idle }
        val words = "jintiantianqizhenhao"
        for ((apart, length) in listOf(120L to 70L, 80L to 90L, 50L to 80L, 35L to 70L)) {
            hand.open()
            hand.roll(words, apart, length)
            Thread.sleep(500)
            val input = hand.main { Engine.snapshot().input }
            hand.log("apart $apart, $length long: $input")
            assertEquals("every letter arrives, $apart ms apart", words, input)
            hand.tap("空格")
            expect("the sentence", "今天天气真好")
        }
    }

    @Test
    fun f_modes() {
        hand.open()
        hand.type("v")
        hand.flick("Q", -34); hand.flick("W", -34)
        hand.picture("v")
        val calculated = hand.candidates()
        hand.open()
        hand.type("ushuishuishui")
        hand.picture("u")
        hand.log("v: $calculated, u: ${hand.candidates()}")
        assertTrue("v writes numbers", calculated.any { "十二" in it })
        assertTrue("u puts characters together", hand.candidates().any { "淼" in it })
        hand.open()
        hand.type("irq")
        hand.picture("i")
        assertTrue("dates are offered: ${hand.candidates()}", hand.candidates().any { "年" in it })
        hand.open()
        hand.type("wo")
        hand.tap("空格")
        hand.type("you")
        hand.tap("空格")
        hand.flick("E", -34)
        hand.type("liang")
        hand.tap("空格")
        assertTrue("spaces around a number: '${hand.text()}'", hand.text().startsWith("我有 3 ") && hand.text().length == 6)
        hand.picture("typeset")
    }

    @Test
    fun g_sense() {
        hand.main { Settings.change { s -> s.copy(input = s.input.copy(sense = true)) } }
        hand.open(with = "今天下班以后我们一起去")
        hand.waitFor("the small model is there", 60) { Sense.isOpen }
        hand.type("chifan")
        Thread.sleep(600)
        hand.log("sense ${Sense.time()} ms: ${hand.candidates()}")
        hand.picture("sense")
        hand.tap("空格")
        expect("with the model", "今天下班以后我们一起去吃饭")
        Thread.sleep(800)
        hand.log("next: ${hand.candidates()}")
        hand.picture("next")
    }

    /** librime reads the large model where it lies in the package. */
    @Test
    fun h_grammar() {
        hand.open()
        hand.type("womendou")
        val place = File(Folders.rimeShared, "wanxiang-lts-zh-hans.gram")
        assertTrue("only its place is a file", place.length() in 20..4095)
        val told = Folders.logs.listFiles().orEmpty().filter(File::isFile).flatMap { it.readLines() }.filter { "gram" in it || "metadata" in it }
        assertEquals("what librime says about it", emptyList<String>(), told)
    }

    @Test
    fun i_side() {
        hand.open()
        hand.type("yue")
        hand.turn(true)
        try {
            hand.picture("side-turned")
            hand.open()
            hand.type("yueying")
            expectCandidate("月影")
            hand.picture("side-candidates")
            hand.tap("展开候选", 400)
            hand.picture("side-panel")
            hand.tap("收起候选", 300)
            hand.tap("空格")
            expect("typed on the side", "月影")
            hand.tap("123")
            hand.picture("side-numbers")
            hand.tap("返回")
            if (hand.has("关闭联想")) hand.tap("关闭联想")
            hand.tap("文字编辑", 400)
            hand.picture("side-edit")
            hand.tap("返回键盘")
        } finally {
            hand.turn(false)
        }
        hand.open()
        hand.type("yueying")
        expectCandidate("月影")
        hand.picture("upright-again")
    }
}
