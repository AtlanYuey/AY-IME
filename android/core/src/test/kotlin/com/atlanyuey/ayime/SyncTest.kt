package com.atlanyuey.ayime

import com.atlanyuey.ayime.Checks.Companion.checks
import com.atlanyuey.ayime.engine.AYSettings
import com.atlanyuey.ayime.engine.RimeConfigWriter
import com.atlanyuey.ayime.sync.*
import java.io.File
import kotlin.math.abs
import kotlin.random.Random
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Test

/** The cases of ios/CoreTests/main.swift, and those in tools/cloud that all editions share. */
class SyncTest {
    private fun member(id: String, key: String = "K", joined: Long = 100, removed: Long = 0, updated: Long = 100, name: String = id) =
        Member(id, name = name, key = key, joined = joined, removed = removed, updated = updated)

    @Test fun members() = checks {
        var phone = member("phone").merge(member("phone", updated = 200, name = "My phone"), true)
        same("a device renames itself", "My phone", phone.name)
        phone = phone.merge(member("phone", removed = 300), false)
        check("removed", !phone.isActive)
        phone = phone.merge(member("phone", joined = 400), true)
        check("cannot bring itself back", !phone.isActive)
        phone = phone.merge(member("phone", "K2", joined = 400), false)
        check("paired again, with a new key", phone.isActive && phone.key == "K2")
        same("nobody replaces a key", phone, phone.merge(member("phone", "K1"), false))
        val earlier = Member("pc", joined = 1).merge(member("pc", "K9", joined = 500), true)
        check("a computer paired earlier brings its key", earlier.key == "K9" && earlier.joined == 1L)
        val wire = Member.from(json.parseToJsonElement("""{"id":"x","kind":"tv","key":"short","a":["10.0.0.2","evil.example"],"p":47321,"joined":1798424238000,"updated":-5}"""))!!
        check("a member as JSON", wire.kind == "pc" && wire.key.isEmpty() && wire.a == listOf("10.0.0.2") && wire.joined == 1798424238000 && wire.updated == 0L && wire.p == 47321)
        check("a bad id", Member.from(json.parseToJsonElement("""{"id":"../x"}""")) == null)
        same("there and back", wire, Member.from(json.parseToJsonElement(wire.toJson().toString())))
        check("times are whole numbers", "\"joined\":1798424238000," in wire.toJson().toString()) { wire.toJson() }
    }

    @Test fun groups() = checks {
        var pair = DeviceGroup(member("a1", joined = 100, name = "Pixel"))
            .hear(listOf(member("a3", joined = 300, name = "Pixel"), member("a2", joined = 200, name = "Pixel")), "a3")
        same("same names are numbered", mapOf("a1" to "Pixel", "a2" to "Pixel 2", "a3" to "Pixel 3"), pair.labels)
        var second = DeviceGroup(member("a2", joined = 200, name = "Pixel")).hear(pair.members, "a1")
        pair = pair.rename("a2", "工作手机", 5000)
        second = second.hear(pair.members, "a1")
        check("a name given on another device", second.me.shown == "工作手机" && pair.label("a2") == "工作手机" && pair.label("a3") == "Pixel 2" && second.labels == pair.labels) { second.labels }
        same("the device itself does not undo it", pair, pair.hear(second.members, "a2"))
        pair = pair.hear(second.rename("a2", "", 4000).members, "a2")
        same("its own name again, also when the clock is behind", "Pixel 2", pair.label("a2"))
        pair = pair.rename("a1", "Pixel 2", 6000)
        check("no number twice", pair.labels.values.toSet().size == 3) { pair.labels }

        var group = DeviceGroup(member("me", joined = 0)).add(member("pc", joined = 0), 1000)
            .hear(listOf(member("me", joined = 900), member("pc", joined = 1000), member("other")), "pc")
        check("introduced", group.peers.map { it.id } == listOf("pc", "other") && group.me.isActive)
        same("nothing new", group, group.hear(group.members, "pc"))
        group = group.remove("other", 2000)
        check("removed for all", group.peers.map { it.id } == listOf("pc") && group.members.any { it.id == "other" && !it.isActive })
        group = group.add(member("other", "K3", joined = 0), 1500)
        check("added again", group["other"]?.member?.joined == 2001L && group["other"]?.member?.key == "K3")
        same("kept as a file", group, DeviceGroup.from(parseObject(group.toJson().toString())!!)?.copy(all = group.all, me = group.me))

        var circle = DeviceGroup(Member("me", joined = 10)).add(Member("friend", key = "F", joined = 20), 20)
        val stranger = Member("stranger", key = "S")
        same("what is vouched for", "AY-IME intro v1|stranger|S|30", stranger.introduced(30).decodeToString())
        circle = circle.admit(stranger, 30)
        check("introduced by a letter", circle["stranger"]?.member?.isActive == true && circle.peers.size == 2)
        circle = circle.remove("stranger", 40).admit(stranger, 30)
        check("removed later: the introduction is worth nothing", circle["stranger"]?.member?.isActive == false)
        circle = circle.admit(stranger, 50)
        check("paired again", circle["stranger"]?.member?.isActive == true)
        circle = circle.hear(listOf(circle.me.copy(removed = 60)), "friend")
        check("this device was removed", !circle.me.isActive && circle.peers.size == 2)
    }

    private val t0 = 1_798_424_238_000L
    private fun clip(text: String, time: Long, from: String) = Clip(text, text, time, from)

    /** [a] asks [b], as in the protocol. */
    private fun exchange(a: ClipLog, b: ClipLog, now: Long) {
        val have = a.have(now)
        val news = b.news(a.seen(now) + have, now)
        val wanted = b.wanted(have)
        a.take(news, now)
        b.take(a.give(wanted, now), now)
    }

    @Test fun clips() = checks {
        val (one, two, relay) = List(3) { ClipLog() }
        one.copied("hello", "hello", "one", true, t0)
        exchange(one, relay, t0)
        exchange(two, relay, t0)
        check("copied on a phone, seen on the other", two.items.map { it.text } == listOf("hello") && two.items[0].from == "one")
        check("it goes on the clipboard there, once", two.forBoard("two")?.text == "hello" && two.forBoard("two") == null)
        check("but not where it was copied", one.forBoard("one") == null && one.offer("one", t0) == null)
        check("nothing left to say", two.news(one.have(t0), t0).isEmpty() && two.wanted(one.have(t0)).isEmpty())
        check("offered", two.offer("two", t0 + 1000)?.text == "hello" && two.offer("two", t0 + 500_000)?.text == "hello")
        check("for ten minutes", two.offer("two", t0 + 700_000) == null)
        one.copied("world", "world", "one", true, t0 - 5000)
        check("a slow clock", one.items.map { it.text } == listOf("world", "hello"))
        exchange(two, one, t0)
        check("the next one is offered again", two.offer("two", t0 + 700_000)?.text == "world")
        two.endOffer()
        check("until used", two.offer("two", t0 + 700_000) == null)

        two.boardChanged(t0 + 1000)
        two.take(listOf(clip("late", t0 + 900, "one")), t0 + 2000)
        check("an older text does not replace a picture", two.forBoard("two") == null && two.items[0].text == "late")
        two.remove("late")
        exchange(two, one, t0 + 2000)
        one.take(listOf(clip("late", t0 + 900, "one")), t0 + 2000)
        exchange(two, one, t0 + 2000)
        check("deleted here, stays away", two.items.none { it.text == "late" } && one.news(two.seen(t0) + two.have(t0), t0).isEmpty())

        // Copied here at some time since yesterday; meanwhile, a minute ago, on the computer.
        var unsure = ClipLog()
        unsure.copied("mine", "mine", "me", true, t0, since = t0 - 86_000_000)
        unsure.take(listOf(clip("theirs", t0 - 60_000, "pc")), t0)
        check("the computer was last", unsure.items.map { it.text } == listOf("theirs", "mine") && unsure.offer("me", t0)?.text == "theirs")
        check("the clipboard here stays", unsure.forBoard("me") == null)
        unsure = ClipLog()
        unsure.copied("mine", "mine", "me", true, t0, since = t0 - 30_000)
        unsure.take(listOf(clip("theirs", t0 - 60_000, "pc")), t0)
        check("this device was last", unsure.items.map { it.text } == listOf("mine", "theirs") && unsure.offer("me", t0) == null)

        val (full, other) = List(2) { ClipLog() }
        for (i in 0 until 60) {
            full.copied("f$i", "f$i", "full", true, t0 + i * 2)
            other.copied("o$i", "o$i", "other", true, t0 + i * 2 + 1)
        }
        repeat(3) { exchange(full, other, t0); exchange(other, full, t0) }
        check("full lists settle", full.items.size == ClipLog.LIMIT && full.have(t0) == other.have(t0) &&
            other.news(full.seen(t0) + full.have(t0), t0).isEmpty() && other.wanted(full.have(t0)).isEmpty())
        full.take(listOf(clip("x".repeat(ClipLog.MAX_BYTES + 1), t0 + 9000, "other")), t0)
        check("a huge text is left out, once", full.items[0].text.length < 100 && t0 + 9000 in full.seen(t0).values)
        check("texts of yesterday stay here", full.have(t0 + 2 * ClipLog.MAX_AGE).isEmpty())
        full.leaveGroup("full")
        check("leaving the group", full.items.all { it.from == "full" && !it.shared } && full.have(t0).isEmpty())
        val kept = json.encodeToString(ClipLog.serializer(), full)
        same("kept as a file", kept, json.encodeToString(ClipLog.serializer(), json.decodeFromString(ClipLog.serializer(), kept)))
    }

    @Test fun advice() = checks {
        fun advice(computer: List<String>, vararg here: Pair<String, String>) = LocalNetwork.advice(
            computer, here.map { LocalNetwork.Address(it.first, LocalNetwork.parse(it.second)!!, LocalNetwork.parse("255.255.255.0")!!) })
        check("same network: the firewall", "防火墙" in advice(listOf("10.0.0.2", "192.168.1.8"), "rmnet_data0" to "10.9.8.7", "wlan0" to "192.168.1.30"))
        check("another network: which ones", "192.168.1.30" in advice(listOf("10.0.0.2"), "wlan0" to "192.168.1.30"))
        check("no Wi-Fi", "没有连接 Wi-Fi" in advice(listOf("10.0.0.2"), "rmnet_data0" to "10.0.0.7"))
        check("a VPN is mentioned", "VPN" in advice(listOf("192.168.1.8"), "wlan0" to "192.168.1.30", "tun0" to "10.8.0.2"))
        check("who may connect", listOf("10.1.2.3", "172.16.0.1", "192.168.3.4", "100.64.0.1", "169.254.1.1").all { LocalNetwork.isPrivate(LocalNetwork.parse(it)!!) } &&
            listOf("8.8.8.8", "172.32.0.1", "100.128.0.1", "192.169.0.1").none { LocalNetwork.isPrivate(LocalNetwork.parse(it)!!) })
    }

    @Test fun crypto() = checks {
        val (a, b) = List(2) { SyncCrypto.newIdentity() }
        check("the key as the others want it", a.publicKey.length == 88 && a.publicKey.endsWith("=") && a.stored.size == 32)
        val ab = SyncCrypto.memberKey(a.stored, "a", Member("b", key = b.publicKey))
        check("both come to the same key", ab != null && ab.contentEquals(SyncCrypto.memberKey(b.stored, "b", Member("a", key = a.publicKey))))
        check("no key from nonsense", SyncCrypto.memberKey(a.stored, "a", Member("b", key = SyncCrypto.base64(ByteArray(65) { 4 }))) == null)
        // RFC 5869, test case 1
        same("HKDF", "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", SyncCrypto.hex(
            SyncCrypto.hkdf(ByteArray(22) { 11 }, ByteArray(13) { it.toByte() }, ByteArray(10) { (0xf0 + it).toByte() }, 42)))
        val secret = SyncCrypto.random(32)
        val link = PairingLink.parse(PairingLink.url("me-1", "我的 Pixel+", "phone", listOf("192.168.1.5", "10.0.0.2"), 40123, secret))!!
        check("a pairing link", link.name == "我的 Pixel+" && link.kind == "phone" && link.addresses.size == 2 && link.port == 40123 && link.secret.contentEquals(secret)) { link.name }
        val pc = PairingLink.parse("ayime://pair?v=1&id=abc&n=%E4%B9%A6%E6%88%BF&sn=x&a=192.168.1.2&p=47321&s=" + "A".repeat(43))
        check("from a computer", pc?.kind == "pc" && pc.name == "书房")
        check("no links", listOf("https://pair?v=1", "ayime://pair?v=2&id=a&p=1&s=", "ayime://pair?v=1&id=a&p=1&s=AAAA").all { PairingLink.parse(it) == null })
    }

    private val parts: Map<String, String> by lazy {
        val out = LinkedHashMap<String, StringBuilder>()
        var part: StringBuilder? = null
        for (line in File(Cases.repo, "tools/cloud/cases.txt").readText().split('\n')) {
            if (line.startsWith("== ")) part = out.getOrPut(line.drop(3)) { StringBuilder() } else part?.append(line)?.append('\n')
        }
        out.mapValues { it.value.toString() }
    }
    private fun text(name: String) = parts[name].orEmpty()
    private fun lines(name: String) = text(name).split('\n').filter(String::isNotEmpty)
    private fun uses(rows: List<CloudRow>) = rows.joinToString("") { "${it.key}\t${it.commits}\n" }

    @Test fun cloudWords() = checks {
        var own = CloudWords.fromSnapshot(text("snapshot").toByteArray())!!
        check("snapshot", own.rows.size == 5 && own.tick == 1000.0)
        val woken = CloudWords.woken(text("snapshot").toByteArray())
        same("woken", text("woken"), woken?.decodeToString())
        check("then awake", CloudWords.woken(woken!!) == null && CloudWords.woken(own.snapshot("x")) == null)
        own = own.copy(name = "书房的\"电脑\"", time = 1_767_000_000_000)
        same("written", text("written"), own.written().decodeToString())
        val read = CloudWords.fromWritten(text("written").toByteArray())!!
        check("read", read.name == own.name && read.time == own.time && uses(read.rows) == uses(own.rows))
        val known = CloudKnown()
        known.remember(lines("known").map { CloudRow(it.substringBeforeLast('\t'), it.substringAfterLast('\t').toInt()) })
        check("known is kept", CloudKnown.from(known.bytes())?.uses == known.uses && known.uses.size == 5)
        same("changed", text("changed"), uses(own.changed(known)))
        same("news", text("news"), uses(read.news(known)))
        check("junk", CloudWords.fromWritten("x".toByteArray()) == null && CloudWords.fromWritten("{\"v\":2}\n".toByteArray()) == null && CloudKnown.from(byteArrayOf(1, 2)) == null)
        for ((value, wanted) in listOf(1e-9 to "1e-09", 0.368 to "0.368", 123456789.0 to "1.23457e+08", 0.00012345678 to "0.000123457", 100000.0 to "100000", 1.5e-200 to "1.5e-200")) {
            same("as C writes it", wanted, CloudWords.general(value, 6))
        }
    }

    @Test fun cloudFiles() = checks {
        val shown = lines("password").first()
        val password = CloudPassword.clean(shown).orEmpty()
        check("password", lines("password").size == 2 && lines("password").all { CloudPassword.clean(it) == password } && CloudPassword.shown(password) == shown &&
            lines("no password").all { CloudPassword.clean(it) == null })
        val made = CloudPassword.make(ByteArray(19) { (it * 13).toByte() })
        same("made password", made, CloudPassword.clean(made))
        val text = ByteArray(4000) { (97 + it % 7).toByte() }
        check("packed", CloudPack.squeeze(text).size < 200 && CloudPack.unsqueeze(CloudPack.squeeze(text))!!.contentEquals(text) && CloudPack.unsqueeze(byteArrayOf(1, 9, 0, 0, 0, 1)) == null)
        check("packed: small and empty", listOf(0, 1, 64, 65).all { n -> CloudPack.unsqueeze(CloudPack.squeeze(ByteArray(n) { it.toByte() }))?.size == n })
        val sealed = lines("sealed")
        fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        same("sealed", sealed[3], SyncCrypto.hex(CloudSeal.seal(hex(sealed[2]), password, sealed[0], hex(sealed[1]))))
        val opened = CloudSeal.open(hex(sealed[3]), password, sealed[0])
        check("opened", opened is CloudSeal.Opened.Plain && opened.data.contentEquals(hex(sealed[2])))
        check("not opened", CloudSeal.open(hex(sealed[3]), password, "x") == CloudSeal.Opened.Damaged && CloudSeal.open(hex(sealed[3]), made, sealed[0]) == CloudSeal.Opened.OtherPassword)
    }

    @Test fun settings() = checks {
        fun tree(name: String) = parseObject(text(name))!!
        fun settings(name: String): Map<String, JsonElement> =
            tree(name).leaves().mapNotNull { (path, value) -> SettingsLog.key(path, "phone")?.let { it to value } }.toMap()
        fun entries(name: String) = SettingsLog.entries(tree(name))
        fun alike(a: Map<String, SettingsLog.Entry>, b: Map<String, SettingsLog.Entry>) =
            a.keys == b.keys && a.all { (k, v) -> v.t == b[k]!!.t && plain(v.v) == plain(b[k]!!.v) }
        val log = SettingsLog()
        val defaults = settings("settings defaults")
        val here = settings("settings here")
        log.note(here, defaults, 1000)
        check("told", alike(log.shared, entries("settings told"))) { log.shared }
        check("heard", log.merge(entries("settings heard"), 100_000) && !log.merge(entries("settings heard"), 100_000))
        val due = log.due(here)
        check("due", due.mapValues { plain(it.value) } == tree("settings due").mapValues { plain(it.value) }) { due }
        log.note(here, defaults, 5000)
        check("what is due is no change of this device", log.due(here) == due && alike(log.shared, entries("settings told then"))) { log.shared }
        var written = tree("settings here")
        for ((key, value) in due) written = written.with(SettingsLog.path(key, "phone")!!.split('.'), value)
        val leaves = written.leaves()
        check("written", leaves["input.fuzzy.zh_z"] == JsonPrimitive(false) && leaves["input.fuzzy.n_l"] == JsonPrimitive(false) && leaves["appearance.accent"] == JsonPrimitive("#112233")) { leaves }
        var now = here + due
        log.written(due.keys, now)
        log.note(now, defaults, 6000)
        check("then nothing is due", log.due(now).isEmpty() && alike(log.shared, entries("settings told then")))
        now = now + ("input.fuzzy.zh_z" to JsonPrimitive(true))
        log.note(now, defaults, 1500)
        same("a change counts, also with a slow clock", SettingsLog.Entry(JsonPrimitive(true), 2001), log.shared["input.fuzzy.zh_z"])
        same("kept", log, SettingsLog.from(parseObject(log.toJson().toString())!!))
    }

    private fun plain(e: JsonElement): Any = (e as? JsonPrimitive)?.let { if (it.isString) "'" + it.content else it.content.toDoubleOrNull() ?: it.content } ?: e.toString()

    /** Three devices, typing and deleting at the same time, often without the storage. */
    @Test fun threeDevices() = checks {
        class Device {
            val words = HashMap<String, Int>()
            var tick = 0.0
            val known = CloudKnown()
            var mine = CloudWords()
            var hasBase = false
            val have = HashMap<String, Int>()
            val own get() = CloudWords(words.entries.sortedBy { it.key }.map { CloudRow(it.key, it.value) }, tick)
        }
        var storage = HashMap<String, Pair<Int, ByteArray>>()
        var sent = 0
        fun round(d: Device, id: String, upload: Boolean) {
            for ((name, file) in storage.toMap()) {
                if (name.startsWith(id) || d.have[name] == file.first) continue
                val theirs = CloudWords.fromWritten(file.second)!!
                for (row in CloudWords.fromSnapshot(theirs.copy(rows = theirs.news(d.known)).snapshot("x"))!!.rows) {
                    if (abs(row.commits) > abs(d.words[row.key] ?: 0)) d.words[row.key] = row.commits
                }
                d.tick = maxOf(d.tick, theirs.tick)
                d.known.remember(theirs.rows)
                d.have[name] = file.first
            }
            if (!upload) return
            fun put(kind: String, words: CloudWords) {
                storage[id + kind] = ((storage[id + kind]?.first ?: 0) + 1) to words.written()
                sent++
            }
            val own = d.own
            val changed = own.changed(d.known)
            if (!d.hasBase || d.mine.rows.size > 40) {
                put(".all", own.full(d.mine, changed))
                d.mine = CloudWords(tick = own.tick)
                put(".new", d.mine)
                d.hasBase = true
            } else if (changed.isNotEmpty()) {
                d.mine = d.mine.overlay(changed, own.tick)
                put(".new", d.mine)
            }
            d.known.remember(changed)
        }
        repeat(12) {
            val devices = List(3) { Device() }
            val most = HashMap<String, Int>()
            storage = HashMap()
            repeat(400) {
                val who = Random.nextInt(3)
                val d = devices[who]
                val key = "code${Random.nextInt(90)} \tw"
                when (val what = Random.nextInt(20)) {
                    in 0..12 -> {
                        d.words[key] = abs(d.words[key] ?: 0) + 1
                        d.tick++
                        most[key] = maxOf(most[key] ?: 0, d.words[key]!!)
                    }
                    13 -> d.words[key]?.let { n -> d.words[key] = minOf(-1, -abs(n)) }
                    else -> round(d, "abc"[who].toString(), what < 19)
                }
            }
            repeat(12) { i -> round(devices[i % 3], "abc"[i % 3].toString(), true) }
            val before = sent
            repeat(6) { i -> round(devices[i % 3], "abc"[i % 3].toString(), true) }
            check("then quiet", sent == before)
            for (d in devices) check("three devices agree", d.words.size == devices[0].words.size && d.words.all { (k, v) -> (v < 0) == ((devices[0].words[k] ?: 0) < 0) })
            for ((key, n) in most) check("no use of a word is lost", devices.maxOf { abs(it.words[key] ?: 0) } >= n)
        }
    }

    @Test fun ownSettings() = checks {
        val odd = AYSettings.parse("""{"appearance":{"theme":"dark","fontSize":99,"accent":5,"candidateCount":7},"input":{"defaultLayout":"no such","fuzzy":{"zh_z":true}},"keyboard":"x","new":{"a":1}}""")
        check("takes what fits", odd.appearance.theme == AYSettings.Theme.DARK && odd.appearance.fontSize == 30.0 && odd.appearance.accent == "system" &&
            odd.appearance.candidateCount == 7 && odd.input.defaultLayout == AYSettings.Layout.QWERTY && odd.input.fuzzy.zhZ && odd.keyboard == AYSettings.Keyboard()) { odd }
        check("nonsense", AYSettings.parse("x") == AYSettings())
        same("there and back", odd, AYSettings.parse(odd.tree().toString()))
        val files = RimeConfigWriter.render(odd).files
        val schema = files["wanxiang.custom.yaml"]!!
        check("fuzzy", "    - derive/^zh/z/\n    - derive/^z([^h])/zh\$1/\n" in schema && "page_size: 7" in files["default.custom.yaml"]!!) { schema }
        check("endings", "    - derive/ang(\\d?)\$/an\$1/\n    - derive/an(\\d?)\$/ang\$1/\n" in RimeConfigWriter.render(AYSettings(input = AYSettings.Input(fuzzy = AYSettings.Fuzzy(anAng = true)))).files["wanxiang.custom.yaml"]!!)
    }
}
