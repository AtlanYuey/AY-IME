package com.atlanyuey.ayime

import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.Engine
import com.atlanyuey.ayime.keyboard.KeyboardSync
import com.atlanyuey.ayime.sync.Sync
import com.atlanyuey.ayime.sync.SyncNode
import com.atlanyuey.ayime.ui.MainActivity
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.regex.Pattern
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runners.MethodSorters

/** The pages of the app, and the other devices and storages that computer.py and cloud.py stand in for. */
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class AppTest {
    private val hand = Hand
    private val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())

    private fun open(link: String) {
        hand.context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link), hand.context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        device.wait(Until.hasObject(By.pkg(hand.context.packageName).depth(0)), 5000)
        Thread.sleep(1200)
    }

    private fun home() {
        hand.context.startActivity(
            Intent(hand.context, MainActivity::class.java).setAction(Intent.ACTION_MAIN).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        )
        device.wait(Until.hasObject(By.text("月影输入法")), 8000)
        Thread.sleep(1200)
    }

    private fun scroll(up: Boolean = false) {
        val x = device.displayWidth / 2
        val (a, b) = device.displayHeight * 3 / 4 to device.displayHeight / 4
        device.swipe(x, if (up) b else a, x, if (up) a else b, 25)
        Thread.sleep(500)
    }

    private fun look(text: String) = device.findObject(By.text(Pattern.compile(".*" + Pattern.quote(text) + ".*", Pattern.DOTALL)))

    /** Scrolls until it is there. */
    private fun find(text: String, seconds: Int = 6): UiObject2 {
        repeat(seconds * 2) { look(text)?.let { return it }; Thread.sleep(500) }
        repeat(8) { scroll(); look(text)?.let { return it } }
        repeat(8) { scroll(up = true); look(text)?.let { return it } }
        hand.picture("missing")
        throw AssertionError("'$text' is not on the page")
    }

    private fun tap(text: String, seconds: Int = 6) {
        find(text, seconds).click()
        Thread.sleep(600)
    }

    private fun appears(text: String, seconds: Int) {
        repeat(seconds * 4) { if (look(text) != null) return; Thread.sleep(250) }
        hand.picture("missing")
        throw AssertionError("'$text' did not appear in $seconds s")
    }

    /** Below the keyboard the field may be anywhere; text comes as if it was pasted. */
    private fun fill(label: String, text: String) {
        val field = device.findObjects(By.clazz("android.widget.EditText")).firstOrNull { f -> f.hasObject(By.textContains(label)) || f.text?.contains(label) == true || f.hint?.contains(label) == true }
            ?: throw AssertionError("no field '$label' among ${device.findObjects(By.clazz("android.widget.EditText")).map { it.text to it.hint }}").also { hand.picture("missing") }
        field.text = text
        Thread.sleep(300)
    }

    private val pages = listOf("look", "fonts", "typing", "feel", "ai", "devices", "clouds", "words", "about", "guide")

    @Test
    fun a_pages() {
        hand.start()
        hand.open()   // the keyboard is the one in use, and has compiled its dictionaries
        home()
        hand.picture("home")
        scroll()
        hand.picture("home-more")
        for (page in pages) {
            open("ayime://$page")
            hand.picture("app-$page")
            if (page in listOf("about", "guide")) continue
            scroll()
            hand.picture("app-$page-more")
        }
    }

    @Test
    fun b_dark() {
        hand.shell("cmd uimode night yes")
        try {
            home()
            hand.picture("dark-home")
            for (page in listOf("look", "typing", "devices", "clouds", "ai")) {
                open("ayime://$page")
                hand.picture("dark-$page")
            }
            hand.start()
            hand.open()
            hand.type("yueying")
            hand.picture("dark-keyboard")
        } finally {
            hand.shell("cmd uimode night no")
        }
    }

    @Test
    fun c_settings() {
        hand.main { Settings.change { AYSettings() } }
        open("ayime://typing")
        tap("九宫格")
        assertEquals(AYSettings.Layout.T9, Settings.now.input.defaultLayout)
        tap("全键盘（26 键）")
        assertEquals(AYSettings.Layout.QWERTY, Settings.now.input.defaultLayout)
        tap("成对输入符号")
        assertEquals(false, Settings.now.input.pairSymbols)
        tap("n = l")
        assertEquals(true, Settings.now.input.fuzzy.nL)
        hand.picture("changed")
        open("ayime://look")
        device.findObject(By.desc("橙色")).click()
        Thread.sleep(600)
        assertEquals("#FF9500", Settings.now.appearance.accent)
        tap("输入框")
        assertEquals(false, Settings.now.appearance.showPinyin)
        hand.picture("orange")
        open("ayime://fonts")
        tap("AtlanYuey Sans R")
        hand.log("font: ${Settings.now.appearance.fontFamily}")
        open("ayime://feel")
        tap("符号在左")
        assertEquals(AYSettings.BottomRow.SYMBOLS, Settings.now.keyboard.bottomRow)
        hand.picture("symbols-left")
        open("ayime://about")
        tap("开源许可")
        hand.picture("legal")
        device.pressBack()
        Thread.sleep(600)
        appears("由 librime", 3)
        hand.main { Settings.change { AYSettings() } }
    }

    @Test
    fun d_ai() {
        open("ayime://ai")
        tap("添加服务")
        hand.picture("providers")
        tap("DeepSeek")
        hand.picture("service")
        tap("保存并测试")
        appears("请填写 API Key", 3)
        fill("API Key", "sk-wrong")
        fill("模型", "deepseek-chat")
        hand.picture("service-filled")
        device.pressBack()
        device.pressBack()
        Thread.sleep(500)
        open("ayime://ai")
        tap("翻译成")
        hand.picture("languages")
        tap("日语")
        appears("日语", 3)
    }

    private fun given(name: String): String {
        val text = hand.shell("cat /data/local/tmp/$name")
        assumeTrue("nobody stands in for the others", text.isNotEmpty() && "No such file" !in text)
        return text
    }

    @Test
    fun e_devices() {
        val link = given("ayime-link")
        open(link)
        appears("进同一个组", 5)
        hand.picture("pairing")
        tap("加入")
        appears("已进组", 20)
        hand.picture("paired")
        tap("完成")
        open("ayime://devices")
        appears("书房电脑", 5)
        // It belongs to the group, but nobody has told it of this phone: 书房电脑 vouches for the phone.
        hand.waitFor("connected with both", 30) { Sync.node.status.value.values.count { it == SyncNode.Status.Online } == 2 }
        Thread.sleep(1000)
        hand.picture("devices")
        scroll()
        hand.picture("devices-more")
        scroll()
        hand.picture("devices-end")
        tap("书房电脑")
        hand.picture("device")
        open("ayime://devices")
        tap("添加设备")
        hand.picture("add-computer")
        tap("显示二维码")
        device.wait(Until.hasObject(By.desc("配对二维码")), 5000)
        hand.picture("add-phone")
        device.pressBack()
        open("ayime://clouds")
        appears("WebDAV", 10)
        hand.picture("cloud-taken-over")

        hand.start()
        hand.open()
        hand.waitFor("a text of the computer is offered", 15) { KeyboardSync.suggestion != null }
        hand.log("offered: ${hand.candidates()}")
        hand.picture("copied-elsewhere")
        hand.tap(hand.places().first { it.first.contains("电脑上刚复制") }.second)
        hand.waitFor("one tap types it", 5) { hand.text() == "电脑上刚复制的一句话" }
        val board = hand.context.getSystemService(ClipboardManager::class.java)
        assertEquals("电脑上刚复制的一句话", hand.main { board.primaryClip?.getItemAt(0)?.text?.toString() })
        // Copied in another app, as far as the keyboard knows; the keyboard is closed.
        device.pressBack()
        Thread.sleep(500)
        hand.main { board.setPrimaryClip(android.content.ClipData.newPlainText(null, "手机上复制的一句话")) }
        Thread.sleep(3000)
        hand.open()
        hand.tap("剪贴板")
        Thread.sleep(600)
        hand.picture("clipboard")
        hand.tap("收起剪贴板")
    }

    private fun ask(server: String, path: String): String = with(URL("$server/$path").openConnection() as HttpURLConnection) {
        connectTimeout = 3000
        readTimeout = 5000
        runCatching { inputStream.readBytes().decodeToString() }.getOrDefault("")
    }

    /** What cloud.py keeps belongs to 客厅 iPad: its words, its settings, and a second storage. */
    @Test
    fun f_cloud() {
        val (url, password) = given("ayime-cloud").split(' ')
        val server = url.substringBeforeLast('/')
        // Alone again: the computer of the other test uses the same storage and would hand over its password.
        hand.main { Settings.change { it.copy(sync = it.sync.copy(enabled = false)) } }
        Thread.sleep(1000)
        for (slot in Sync.clouds.now.live.map { it.slot }) hand.main { com.atlanyuey.ayime.ui.Desk.disconnect(slot) }
        Thread.sleep(1000)
        hand.main { Sync.clouds.update { it.copy(accounts = emptyList()) } }   // what was disconnected does not come back by itself
        open("ayime://clouds")
        tap("坚果云")
        fill("地址", url)
        fill("用户名", "ayu")
        fill("密码", "wrong")
        hand.picture("webdav")
        device.findObjects(By.text("连接")).last().click()
        appears("账号或密码不对", 10)
        hand.picture("webdav-refused")
        fill("密码", "gutes pass")
        device.findObjects(By.text("连接")).last().click()
        appears("输入同步密码", 10)
        fill("同步密码", password.lowercase())
        hand.picture("cloud-password")
        tap("继续")
        appears("已连接", 10)
        hand.waitFor("the second storage is taken over", 30) { Sync.clouds.now.live.size == 2 }
        hand.picture("clouds")
        hand.waitFor("its settings are taken over", 30) { !Settings.now.input.faces }
        hand.main { Settings.change { it.copy(input = it.input.copy(faces = true)) } }

        hand.start()
        hand.open()
        Thread.sleep(12000)   // the words come in the first pause
        hand.type("yueyingdieyi")
        hand.waitFor("its word is offered", 10) { "月颖蝶漪" in hand.candidatesNow() }
        hand.picture("cloud-word")
        hand.tap("空格")
        hand.type("mingtian")
        hand.tap("空格")
        var seconds = 0
        while ("明天" !in ask(server, "words") && seconds < 90) { Thread.sleep(2000); seconds += 2 }
        hand.log("told the storage after $seconds s")
        assertTrue("what was typed did not arrive there", "明天" in ask(server, "words"))
        fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")
        ask(server, "say?code=${enc("yuè yǐng chá shì ")}&word=${enc("月颖茶侍")}")
        Thread.sleep(45000)
        hand.open()
        hand.type("yueyingchashi")
        hand.waitFor("a new word of the other device", 10) { "月颖茶侍" in hand.candidatesNow() }
        hand.log("engine: ${Engine.status}")
        open("ayime://clouds")
        hand.picture("cloud-status")
        tap("127.0.0.1")
        hand.picture("cloud-detail")
        tap("断开网盘")
        hand.picture("cloud-disconnect")
        device.findObjects(By.text("断开")).last().click()
        hand.waitFor("one storage is left", 5) { Sync.clouds.now.live.size == 1 }
    }

    /** There is no account on this phone and its signature is unknown to Google; but it must say so. */
    @Test
    fun g_google() {
        open("ayime://clouds")
        tap("Google Drive")
        Thread.sleep(6000)
        hand.picture("google")
        if (device.currentPackageName != hand.context.packageName) device.pressBack()
        hand.waitFor("it is told how it ended", 20) { com.atlanyuey.ayime.ui.Desk.cloud.value.let { it.working == null && it.problem != null } }
        hand.log("google: ${com.atlanyuey.ayime.ui.Desk.cloud.value.problem}")
        hand.picture("google-answer")
    }
}
