// Tests of the parts that need no Apple framework. Runs on Linux too:
//   swiftc -swift-version 6 ios/CoreTests/main.swift ios/Shared/Predict/*.swift ios/Shared/Sync/LocalNetwork.swift \
//     ios/Shared/Sync/{Group,CloudWords,CloudSeal,SettingsLog}.swift \
//     -o /tmp/core && /tmp/core <folder with next_words.tsv and letters.bin> tools/cloud/cases.txt \
//     shared/typeset/cases.txt
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

var failures = 0
@MainActor func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if !ok { failures += 1 }
    print(ok ? "ok    " : "FAILED", name, ok ? "" : detail())
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let words = NextWords(url: folder.appendingPathComponent("next_words.tsv"))!
let letters = LetterModel(data: try! Data(contentsOf: folder.appendingPathComponent("letters.bin")))!

// MARK: next words

check("人工 → 智能", words.after("人工").first == "智能", "\(words.after("人工"))")
check("the longest known ending counts", words.after("我想学习人工").first == "智能", "\(words.after("我想学习人工"))")
check("今天", words.after("今天").contains("晚上"), "\(words.after("今天"))")
check("nothing after an unknown word", words.continuations(of: "囧囧囧").isEmpty)
check("nothing after nothing", words.after("").isEmpty)
check("first and last line", !words.continuations(of: "一").isEmpty && !words.continuations(of: "龙").isEmpty)

let merged = NextWords.merge(model: ["小", "累", "困"], table: ["困", "点", "小"])
check("model and table", merged == ["小", "困", "累", "点"], "\(merged)")
var history = WordHistory()
history.learn("开会", after: "明天", now: 1)
check("once is no habit", history.words(after: "明天").isEmpty && history.words(after: "明天", rest: true) == ["开会"])
history.learn("开会", after: "明天", now: 2)
history.learn("hello", after: "明天", now: 3)
check("twice is", history.words(after: "明天") == ["开会"], "\(history)")
for i in 0..<12 { history.learn(String(UnicodeScalar(0x4E00 + i)!), after: "明天", now: Double(10 + i)) }
check("eight are kept, the habit and the newest among them",
      history.after["明天"]!.count == 8 && history.words(after: "明天") == ["开会"]
          && history.words(after: "明天", rest: true).contains(String(UnicodeScalar(0x4E00 + 11)!)))
for i in 0..<1600 { history.learn("好", after: String(UnicodeScalar(0x5000 + i)!), now: Double(100 + i)) }
check("bounded", history.after.count <= WordHistory.maxWords && history.after["明天"] == nil, "\(history.after.count)")

// MARK: letters and touch areas

func cost(_ c: Character, after text: String, _ language: LetterModel.Language = .pinyin) -> Double {
    letters.costs(after: text, language)![Int(c.asciiValue!) - 97]
}
check("zh is followed by o, not by p", cost("o", after: "zh") + 2 < cost("p", after: "zh"))
check("the end of the text counts", cost("g", after: "woxiangzho", .pinyin) + 0 > cost("n", after: "woxiangzho"))
check("capitals and separators", letters.costs(after: "ZH", .pinyin)! == letters.costs(after: "'zh", .pinyin)!)
check("English", cost("h", after: "t", .words) + 1 < cost("x", after: "t", .words))
check("a letter is never impossible", (0..<26).allSatisfy { letters.costs(after: "zh", .pinyin)![$0] < 7 })

var keys: [KeyTargets.Key] = []
for (row, line) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
    let inset: Double = [0, 0.5, 1.5][row]
    for (i, c) in line.utf8.enumerated() {
        let x: Double = (Double(i) + inset) * 38 + 2.75, y: Double = Double(row) * 55 + 5
        keys.append(KeyTargets.Key(letter: Int(c) - 97, frame: CGRect(x: x, y: y, width: 32.5, height: 45)))
    }
}
@MainActor func hit(_ x: Double, _ y: Double, after text: String) -> Character? {
    KeyTargets.key(at: CGPoint(x: x, y: y), keys: keys, costs: letters.costs(after: text, .pinyin)!)
        .map { Character(UnicodeScalar(UInt8(keys[$0].letter + 97))) }
}
@MainActor func middle(_ c: Character) -> CGPoint {
    let f = keys.first { $0.letter == Int(c.asciiValue!) - 97 }!.frame
    return CGPoint(x: f.midX, y: f.midY)
}
let o = middle("o"), p = middle("p"), i = middle("i")
check("between o and p after zh: o", hit((o.x + p.x) / 2 + 2, o.y, after: "zh") == "o")
check("between i and o after d: i", hit((o.x + i.x) / 2, o.y, after: "d") == "i", "\(String(describing: hit((o.x + i.x) / 2, o.y, after: "d")))")
var strays = 0
for key in keys {
    let own = Character(UnicodeScalar(UInt8(key.letter + 97)))
    let x = Double(key.frame.midX), y = Double(key.frame.midY)
    for text in ["", "zh", "x", "ni", "shuan"] {
        for (dx, dy) in [(-7.0, -10.0), (7.0, 10.0), (0.0, 0.0)] where hit(x + dx, y + dy, after: text) != own { strays += 1 }
    }
}
check("the middle of a key always gives it", strays == 0, "\(strays)")

// MARK: symbols

func plan(_ c: Character, _ text: String) -> Pairs.Edit {   // | is the caret
    let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    return Pairs.plan(c, before: parts[0], after: parts[1])
}
check("an opening symbol brings its other half", plan("《", "我看过|") == .pair("》") && plan("“", "|") == .pair("”"))
check("the closing one steps over", plan("》", "《红楼梦|》") == .step && plan("”", "他说“好|”。") == .step)
check("a closing one alone stays alone", plan("）", "1|") == .plain && plan("》", "|》") == .plain)
check("only the opening one is missing", plan("（", "见|上文）") == .plain)
check("a complete pair behind does not matter", plan("（", "见|（上文）") == .pair("）"))
check("pairs inside pairs", plan("《", "（见|）") == .pair("》") && plan("（", "（见|）") == .pair("）"))
check("another line does not count", plan("（", "见|\n上文）") == .pair("）") && plan("）", "（\n见|）") == .plain)
check("no pairs for the rest", plan("，", "a|") == .plain && plan("A", "|") == .plain)
check("an empty pair", Pairs.isEmpty(before: "看《", after: "》。") && !Pairs.isEmpty(before: "《红", after: "》"))

func first(_ text: String, _ n: Int = 1, chinese: Bool = true) -> [String] {
    Array(SymbolGuess.row(before: text, chinese: chinese, pairs: true).prefix(n))
}
for (text, wanted) in [("打了8", "%"), ("3+5", "="), ("2026", "年"), ("2026-12", "-"), ("下午3", "点"), ("12.5", "%"),
                       ("你好", "，"), ("你在干什么", "？"), ("今天天气不错，我们去公园", "。"), ("太好啦", "！"), ("他说", "："),
                       ("苹果、香蕉", "、"), ("（见上文", "）"), ("《红楼梦", "》"), ("他说：", "“”"), ("", "“”"), ("价格¥99", "."),
                       ("me@example", ".")] {
    check("after \(text)", first(text) == [wanted], "\(first(text, 5))")
}
check("English marks", first("hello", chinese: false) == [","] && first("5", chinese: false) == ["%"])
for text in ["", "8", "你好", "abc", "你好。", "（"] {
    let row = SymbolGuess.row(before: text, chinese: true, pairs: false)
    check("every mark once after [\(text)]", Set(row).count == row.count && row.allSatisfy { $0.count == 1 } && row.contains("？") && row.contains("》"))
}

// MARK: the caret

/// An app that tells about its text late.
struct SlowApp {
    var text: [Character]
    var caret: Int
    var told: [(Double, String, String)] = []
    init(_ text: String, caret: Int) { self.text = Array(text); self.caret = caret; tell(-9) }
    mutating func tell(_ now: Double) { told.append((now, String(text[..<caret].suffix(20)), String(text[caret...].prefix(20)))) }
    mutating func move(_ n: Int, _ now: Double) { caret = min(max(0, caret + n), text.count); tell(now) }
    func context(_ now: Double) -> (String, String) { let t = told.last { $0.0 + 0.12 <= now }!; return (t.1, t.2) }
}

let long = "第一行有八个字呢\n第二行\n" + String(repeating: "一二三四五六七八九十", count: 9)
var app = SlowApp(long, caret: long.count), mirror = TextMirror(), chosen = TextSelection(), now = 0.0
for _ in 0..<60 {   // faster than the app
    let (b, a) = app.context(now)
    mirror.sync(before: b, after: a, now: now)
    let passed = mirror.move(-1, now: now)
    chosen.moved(over: passed, left: true)
    app.move(-passed.count, now)
    now += 0.07
}
check("every quick press counts", app.caret == long.count - 60, "\(long.count - app.caret)")
check("60 characters chosen backwards", chosen.text == String(long.suffix(60)) && chosen.caretIsInFront, chosen.text)
for _ in 0..<65 {
    let (b, a) = app.context(now)
    mirror.sync(before: b, after: a, now: now)
    let passed = mirror.move(1, now: now)
    chosen.moved(over: passed, left: false)
    app.move(passed.count, now)
    now += 0.07
}
check("back again: nothing chosen", chosen.isEmpty && chosen.text.isEmpty && app.caret == long.count, "\(chosen)")

// The same with text that repeats itself, where the app's answer fits several moves: slower, never wrong.
app = SlowApp(String(repeating: "哈", count: 90), caret: 90); mirror = TextMirror(); chosen = TextSelection(); now = 5000
for _ in 0..<200 {
    let (b, a) = app.context(now)
    mirror.sync(before: b, after: a, now: now)
    let passed = mirror.move(-1, now: now)
    chosen.moved(over: passed, left: true)
    app.move(-passed.count, now)
    now += 0.07
}
check("repeating text", app.caret == 90 + chosen.position && chosen.characters.count == -chosen.position, "\(app.caret) \(chosen.position)")

var both = TextSelection()
both.moved(over: Array("bc"), left: true)
both.moved(over: Array("bcd"), left: false)
check("across the start", both.text == "d" && !both.caretIsInFront && both.position == 1)
both.moved(over: Array("abcd"), left: true)
check("and back", both.text == "abc" && both.caretIsInFront && both.position == -3, both.text)

mirror.reset()
mirror.sync(before: "第一行有八个字呢\n第二", after: "行\n三", now: 1000)
check("up: same column", mirror.vertical(up: true) == -(2 + 1 + 6), "\(mirror.vertical(up: true))")
check("down: a shorter line", mirror.vertical(up: false) == 3, "\(mirror.vertical(up: false))")
check("line ends", mirror.toLineStart == -2 && mirror.toLineEnd == 1)
_ = mirror.move(mirror.vertical(up: true), now: 1000.1)
check("up on the first line: its start", mirror.vertical(up: true) == -2)
mirror.reset()
mirror.sync(before: "abc\n", after: "", now: 2000)
check("up from an empty line", mirror.vertical(up: true) == -4, "\(mirror.vertical(up: true))")
check("down on the last line: its end", mirror.vertical(up: false) == 0)
mirror.movedBlindly(now: 2001)
mirror.sync(before: "abc\n", after: "", now: 2001.05)
check("an app that tells nothing", mirror.before.isEmpty)
mirror.sync(before: "ab", after: "c\n", now: 2001.1)
check("until it does", mirror.before == Array("ab"))

// MARK: flicks

check("a tap that slips up is the letter", !Flick.counts(dx: 3, dy: -26, keyHeight: 42, typing: false))
check("more so while typing", !Flick.counts(dx: 3, dy: -36, keyHeight: 42, typing: true))
check("a real flick", Flick.counts(dx: 6, dy: -34, keyHeight: 42, typing: false) && Flick.counts(dx: 6, dy: 46, keyHeight: 42, typing: true))
check("diagonal is no flick", !Flick.counts(dx: 26, dy: -36, keyHeight: 42, typing: false))
check("a quick tap that slips is a tap", Tap.counts(along: 18, across: 6, seconds: 0.09) && Tap.counts(along: 4, across: 30, seconds: 0.12))
check("a slow one that lies still, too", Tap.counts(along: 6, across: 3, seconds: 1.5))
check("scrolling is not", !Tap.counts(along: 40, across: 5, seconds: 0.1) && !Tap.counts(along: 20, across: 2, seconds: 0.4))
check("a letter whose touch the system takes away", Tap.survivesCancel(moved: 5, seconds: 0.08)
      && !Tap.survivesCancel(moved: 40, seconds: 0.08) && !Tap.survivesCancel(moved: 2, seconds: 2))
check("a space that slips is no caret", !Tap.dragsCaret(moved: 24, seconds: 0.09) && Tap.dragsCaret(moved: 18, seconds: 0.3)
      && Tap.dragsCaret(moved: 60, seconds: 0.1))
check("a slow space is a space", Tap.isSlowSpace(caretMoved: false, seconds: 0.45) && !Tap.isSlowSpace(caretMoved: true, seconds: 0.45)
      && !Tap.isSlowSpace(caretMoved: false, seconds: 1))
check("a little above the first row", Tap.reachesKeys(above: 5, free: false, typing: false, candidates: true)
      && Tap.reachesKeys(above: 12, free: true, typing: false, candidates: true)
      && Tap.reachesKeys(above: 12, free: false, typing: true, candidates: false))
check("but not on a candidate or a button", !Tap.reachesKeys(above: 12, free: false, typing: true, candidates: true)
      && !Tap.reachesKeys(above: 12, free: false, typing: false, candidates: false)
      && !Tap.reachesKeys(above: 18, free: true, typing: true, candidates: false))
check("it stays until the finger returns", Flick.counts(dx: 20, dy: -22, keyHeight: 42, typing: false, active: true)
      && !Flick.counts(dx: 0, dy: -14, keyHeight: 42, typing: false, active: true))

// MARK: the group of devices

func member(_ id: String, _ key: String = "K", joined: Double = 100, removed: Double = 0, updated: Double = 100, name: String = "") -> Member {
    var m = Member(id: id)
    (m.key, m.joined, m.removed, m.updated, m.name) = (key, joined, removed, updated, name.isEmpty ? id : name)
    return m
}
var phone = member("phone")
check("a device renames itself", phone.merge(member("phone", updated: 200, name: "My iPhone"), fromItself: true) && phone.name == "My iPhone")
check("removed", phone.merge(member("phone", removed: 300), fromItself: false) && !phone.isActive)
check("cannot bring itself back", !phone.merge(member("phone", joined: 400), fromItself: true) && !phone.isActive)
check("paired again, with a new key", phone.merge(member("phone", "K2", joined: 400), fromItself: false) && phone.isActive && phone.key == "K2")
check("nobody replaces a key", !phone.merge(member("phone", "K1"), fromItself: false) && phone.key == "K2")
var earlier = Member(id: "pc")
earlier.joined = 1
check("a computer paired earlier brings its key", earlier.merge(member("pc", "K9", joined: 500), fromItself: true) && earlier.key == "K9" && earlier.joined == 1)
var pair = DeviceGroup(me: member("a1", joined: 100, name: "iPhone 17 Pro"))
_ = pair.hear([member("a3", joined: 300, name: "iPhone 17 Pro"), member("a2", joined: 200, name: "iPhone 17 Pro")], from: "a3")
check("same names are numbered", pair.labels == ["a1": "iPhone 17 Pro", "a2": "iPhone 17 Pro 2", "a3": "iPhone 17 Pro 3"], "\(pair.labels)")
var second = DeviceGroup(me: member("a2", joined: 200, name: "iPhone 17 Pro"))
_ = second.hear(pair.members, from: "a1")
pair.rename("a2", "工作手机", now: 5000)
check("a name given on another device", second.hear(pair.members, from: "a1") && second.me.shown == "工作手机" && pair.label("a2") == "工作手机"
      && pair.label("a3") == "iPhone 17 Pro 2" && second.labels == pair.labels, "\(second.labels)")
check("the device itself does not undo it", !pair.hear(second.members, from: "a2"))
second.rename("a2", "", now: 4000)
check("its own name again, also when the clock is behind", pair.hear(second.members, from: "a2") && pair.label("a2") == "iPhone 17 Pro 2")
pair.rename("a1", "iPhone 17 Pro 2", now: 6000)
check("no number twice", Set(pair.labels.values).count == 3, "\(pair.labels)")
var group = DeviceGroup(me: member("me", joined: 0))
group.add(member("pc", joined: 0), now: 1000)
check("introduced", group.hear([member("me", joined: 900), member("pc", joined: 1000), member("other")], from: "pc")
      && group.peers.map(\.id) == ["pc", "other"] && group.me.isActive)
check("nothing new", !group.hear(group.members, from: "pc"))
group.remove("other", now: 2000)
check("removed for all", group.peers.map(\.id) == ["pc"] && group.members.contains { $0.id == "other" && !$0.isActive })
group.add(member("other", "K3", joined: 0), now: 1500)
check("added again", group["other"]?.member.joined == 2001 && group["other"]?.member.key == "K3")
let wire = try! JSONDecoder().decode(Member.self, from: Data(#"{"id":"x","kind":"tv","key":"short","a":["10.0.0.2","evil.example"],"p":47321,"joined":1798424238000,"updated":-5}"#.utf8))
check("a member as JSON", wire.kind == "pc" && wire.key.isEmpty && wire.a == ["10.0.0.2"] && wire.joined == 1798424238000 && wire.updated == 0)
check("a bad id", (try? JSONDecoder().decode(Member.self, from: Data(#"{"id":"../x"}"#.utf8))) == nil)

// MARK: copied texts

func clip(_ text: String, _ time: Double, _ from: String) -> Clip { Clip(id: text, text: text, time: time, from: from) }
/// `a` asks `b`, as in the protocol.
func exchange(_ a: inout ClipLog, _ b: inout ClipLog, now: Double) {
    let have = a.have(now: now)
    let news = b.news(for: have.merging(a.seen(now: now)) { $1 }, now: now)
    let wanted = b.wanted(from: have)
    a.take(news, now: now)
    b.take(a.give(wanted, now: now), now: now)
}
let t0 = 1_798_424_238_000.0
var (one, two, relay) = (ClipLog(), ClipLog(), ClipLog())
one.copied(id: "hello", text: "hello", by: "one", shared: true, now: t0)
exchange(&one, &relay, now: t0)
exchange(&two, &relay, now: t0)
check("copied on a phone, seen on the other", two.items.map(\.text) == ["hello"] && two.items[0].from == "one")
check("it goes on the clipboard there, once", two.forBoard(me: "two")?.text == "hello" && two.forBoard(me: "two") == nil)
check("but not where it was copied", one.forBoard(me: "one") == nil && one.offer(me: "one", now: t0) == nil)
check("nothing left to say", two.news(for: one.have(now: t0), now: t0).isEmpty && two.wanted(from: one.have(now: t0)).isEmpty)
check("offered", two.offer(me: "two", now: t0 + 1000)?.text == "hello" && two.offer(me: "two", now: t0 + 500_000)?.text == "hello")
check("for ten minutes", two.offer(me: "two", now: t0 + 700_000) == nil)
one.copied(id: "world", text: "world", by: "one", shared: true, now: t0 - 5000)
check("a slow clock", one.items.map(\.text) == ["world", "hello"])
exchange(&two, &one, now: t0)
check("the next one is offered again", two.offer(me: "two", now: t0 + 700_000)?.text == "world")
two.endOffer()
check("until used", two.offer(me: "two", now: t0 + 700_000) == nil)

two.boardChanged(now: t0 + 1000)
two.take([clip("late", t0 + 900, "one")], now: t0 + 2000)
check("an older text does not replace a picture", two.forBoard(me: "two") == nil && two.items[0].text == "late")
two.remove("late")
exchange(&two, &one, now: t0 + 2000)
one.take([clip("late", t0 + 900, "one")], now: t0 + 2000)
exchange(&two, &one, now: t0 + 2000)
check("deleted here, stays away", !two.items.contains { $0.text == "late" } && one.news(for: two.have(now: t0).merging(two.seen(now: t0)) { $1 }, now: t0).isEmpty)

// Copied here at some time since yesterday; meanwhile, a minute ago, on the computer.
var unsure = ClipLog()
unsure.copied(id: "mine", text: "mine", by: "me", shared: true, since: t0 - 86_000_000, now: t0)
unsure.take([clip("theirs", t0 - 60_000, "pc")], now: t0)
check("the computer was last", unsure.items.map(\.text) == ["theirs", "mine"] && unsure.offer(me: "me", now: t0)?.text == "theirs")
check("the clipboard here stays", unsure.forBoard(me: "me") == nil)
unsure = ClipLog()
unsure.copied(id: "mine", text: "mine", by: "me", shared: true, since: t0 - 30_000, now: t0)
unsure.take([clip("theirs", t0 - 60_000, "pc")], now: t0)
check("this device was last", unsure.items.map(\.text) == ["mine", "theirs"] && unsure.offer(me: "me", now: t0) == nil)

var (full, other) = (ClipLog(), ClipLog())
for i in 0..<60 {
    full.copied(id: "f\(i)", text: "f\(i)", by: "full", shared: true, now: t0 + Double(i) * 2)
    other.copied(id: "o\(i)", text: "o\(i)", by: "other", shared: true, now: t0 + Double(i) * 2 + 1)
}
for _ in 0..<3 { exchange(&full, &other, now: t0); exchange(&other, &full, now: t0) }
check("full lists settle", full.items.count == ClipLog.limit && full.have(now: t0) == other.have(now: t0)
      && other.news(for: full.have(now: t0).merging(full.seen(now: t0)) { $1 }, now: t0).isEmpty && other.wanted(from: full.have(now: t0)).isEmpty)
full.take([clip(String(repeating: "x", count: ClipLog.maxBytes + 1), t0 + 9000, "other")], now: t0)
check("a huge text is left out, once", full.items[0].text.count < 100 && full.seen(now: t0).values.contains(t0 + 9000))
check("texts of yesterday stay here", full.have(now: t0 + 2 * ClipLog.maxAge).isEmpty)
full.leaveGroup(me: "full")
check("leaving the group", full.items.allSatisfy { $0.from == "full" && !$0.shared } && full.have(now: t0).isEmpty)
check("kept as a file", (try? JSONDecoder().decode(ClipLog.self, from: JSONEncoder().encode(full))) == full)

// MARK: why the computer does not answer

@MainActor func advice(_ computer: [String], _ here: [(String, String)]) -> String {
    LocalNetwork.advice(computer: computer, here: here.map {
        .init(interface: $0.0, ip: LocalNetwork.parse($0.1)!, mask: LocalNetwork.parse("255.255.255.0")!)
    })
}
check("same network: the firewall", advice(["10.0.0.2", "192.168.1.8"], [("pdp_ip0", "10.9.8.7"), ("en0", "192.168.1.30")]).contains("防火墙"))
check("another network: which ones", advice(["10.0.0.2"], [("en0", "192.168.1.30")]).contains("192.168.1.30"))
check("no Wi-Fi", advice(["10.0.0.2"], [("pdp_ip0", "10.0.0.7")]).contains("没有连接 Wi-Fi"))
check("a VPN is mentioned", advice(["192.168.1.8"], [("en0", "192.168.1.30"), ("utun4", "10.8.0.2")]).contains("VPN"))

// MARK: what the next word follows on

var front = Preceding()
check("the text of the app", front.begin(told: "今天我们", now: 10) == "今天我们")
front.wrote("一起", now: 11)
check("the app has not heard of the last word yet", front.begin(told: "今天我们", now: 11.1) == "今天我们一起")
front.wrote("吃饭", now: 11.4)
check("nor of the last two", front.begin(told: "今天我们", now: 11.5) == "今天我们一起吃饭")
check("now it has", front.begin(told: "今天我们一起吃饭", now: 11.6) == "今天我们一起吃饭")
check("the caret was put elsewhere", front.begin(told: "今天", now: 20) == "今天")
front.wrote("，", now: 21)
check("nothing behind a comma", front.begin(told: "今天", now: 21.1).isEmpty)
front.wrote("你好", now: 21.3)
check("only what is behind it", front.begin(told: "今天，", now: 21.4) == "你好")
front.reset()
check("deleted: as the app says", front.begin(told: "今天，你", now: 21.5) == "你")
check("no more than the model reads", front.begin(told: "一二三四五六七八九十", now: 30) == "三四五六七八九十")
check("numbers and Latin letters end it", front.begin(told: "第3个", now: 40) == "个" && front.begin(told: "用iPhone", now: 41).isEmpty)
check("nothing there", front.begin(told: nil, now: 50).isEmpty)


// MARK: units behind numbers

check("temperature", UnitGuess.after("今天气温30").prefix(2) == ["℃", "度"])
check("alcohol", UnitGuess.after("这个酒精是30").first == "°")
check("angle", UnitGuess.after("向左旋转45").first == "°")
check("price", UnitGuess.after("这件衣服卖120").first == "元")
check("the nearest word counts", UnitGuess.after("天气热，买了3").first == "元" && UnitGuess.after("买了温度计，现在36.5").first == "℃")
check("year, month, day", UnitGuess.known("2026") == ["年"] && UnitGuess.known("2026年12").first == "月" && UnitGuess.known("12月5").first == "日")
check("only this sentence", UnitGuess.known("今天很热。我有3").isEmpty)
check("no units", UnitGuess.after("iPhone17").isEmpty && UnitGuess.after("度").isEmpty && UnitGuess.after("3+5").isEmpty && UnitGuess.after("13800138000").isEmpty)
check("number page", first("气温30") == ["℃"] && first("30") == ["%"] && first("30", chinese: false) == ["%"])
let faces = Faces(text: "# x\n哈哈 笑死\t😂\t(≧▽≦)\n猫\t🐱")
check("faces", faces.after("笑死") == ["😂", "(≧▽≦)"] && faces.after("猫") == ["🐱"] && faces.after("狗").isEmpty)

// MARK: Spanish

let spanish = LatinWords(words: folder.appendingPathComponent("es_words.tsv"), next: folder.appendingPathComponent("es_next.tsv"))!
for (typed, wanted) in [("tambien", "también"), ("espana", "España"), ("Espana", "España"), ("ano", "año"), ("verguenza", "vergüenza"),
                        ("TAMBIEN", "TAMBIÉN"), ("numero", "número"), ("aqui", "aquí"), ("madrid", "Madrid")] {
    let offer = spanish.offer(for: typed, after: "")
    check("accents of \(typed)", offer.replaces && offer.items.prefix(2) == [wanted, typed], "\(offer)")
}
for typed in ["esta", "si", "que", "hacia", "papa", "canción", "mi", "Atlan", "xqzt", "hola"] {
    let offer = spanish.offer(for: typed, after: "")
    check("\(typed) stays", !offer.replaces && offer.items.first == typed, "\(offer)")
}
check("slips", spanish.offer(for: "graicas", after: "").items.contains("gracias") && spanish.offer(for: "grcias", after: "").items.contains("gracias"))
check("á was typed", spanish.offer(for: "está", after: "").items.allSatisfy { $0.hasPrefix("está") })
check("the word before counts", spanish.offer(for: "d", after: "buenos ").items.prefix(3).contains("días"))
check("no more than nine", spanish.offer(for: "c", after: "").items.count == 9)
check("what follows", spanish.follow("Buenos ").first == "días" && spanish.follow("me gusta ").contains("mucho"))
check("a sentence begins", spanish.follow("Hola. ").allSatisfy { $0.first!.isUppercase } && !spanish.follow("Hola. ").isEmpty)
check("nothing follows", spanish.follow("uno, ").isEmpty && spanish.follow("hol").isEmpty && spanish.follow("30 ").isEmpty)
let lettersES = LetterModel(data: try! Data(contentsOf: folder.appendingPathComponent("es_letters.bin")))!
check("letters", lettersES.costs(after: "q", .words)![20] + 2 < lettersES.costs(after: "q", .words)![23])

// v and a calculation, from any page of the keyboard
for (input, text, key) in [("v", "1", "1"), ("v", "-", "-"), ("v", "，", nil), ("v123", "×", "*"), ("v123", "÷", "/"), ("v12", "：", ":"), ("v12", "=", "="),
                           ("v12", "，", nil), ("video", "1", nil), ("nihao", "1", nil), ("vu", "4", "4"), ("vu4", "e", "e"), ("vue", "1", nil),
                           ("vsqrt(", "2", "2"), ("v12", "12", nil)] as [(String, String, Character?)] {
    check("v mode: \(input) + \(text)", ModeKeys.key(for: text, after: input) == key, "\(String(describing: ModeKeys.key(for: text, after: input)))")
}

// What the Windows side offers for the same text (windows/tests/LatinTest.cpp).
let cases = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../tools/latin/cases.txt")
for line in (try! String(contentsOf: cases, encoding: .utf8)).split(separator: "\n") {
    let parts = line.split(separator: "\t").map(String.init), asked = parts[0].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    let offer = spanish.offer(for: asked[1], after: asked[0])
    let mark = asked[1].isEmpty ? "→" : offer.replaces ? "!" : " "
    let got = ([mark] + (asked[1].isEmpty ? spanish.follow(asked[0]) : offer.items)).joined(separator: " ")
    check("both sides: \(asked[0])|\(asked[1])", got == parts[1], got)
}

var typing = LatinTyping()
typing.told("Hola ", now: 0)
for (i, c) in "tambin".enumerated() { typing.typed(String(c), now: 1 + Double(i) / 10) }
typing.deleted(now: 1.6)
check("ahead of the app", typing.word == "tambi" && typing.front == "Hola ")
typing.told("Hola tam", now: 1.7)
check("the app is late", typing.word == "tambi")
typing.told("Otra cos", now: 3)
check("the app is right in the end", typing.word == "cos" && typing.front == "Otra ")
typing.reset()
typing.told("a", now: 3.1)
check("moved", typing.line == "a")

// MARK: into the group without its own QR code

var circle = DeviceGroup(me: Member(id: "me"))
circle.me.joined = 10
var friend = Member(id: "friend"), stranger = Member(id: "stranger")
(friend.key, friend.joined, stranger.key) = ("F", 20, "S")
circle.add(friend, now: 20)
check("what is vouched for", String(decoding: stranger.introduced(30), as: UTF8.self) == "AY-IME intro v1|stranger|S|30")
circle.admit(stranger, joined: 30)
check("introduced", circle["stranger"]?.member.isActive == true && circle.peers.count == 2)
circle.remove("stranger", now: 40)
circle.admit(stranger, joined: 30)
check("removed later: the introduction is worth nothing", circle["stranger"]?.member.isActive == false)
circle.admit(stranger, joined: 50)
check("paired again", circle["stranger"]?.member.isActive == true)
var gone = circle.me
gone.removed = 60
circle.hear([gone], from: "friend")
check("this device was removed", !circle.me.isActive && circle.peers.count == 2)

// MARK: the personal words in cloud storage (docs/CLOUD.md), with the cases of windows/tests/CloudTest.cpp

if CommandLine.arguments.count > 2 {
    var cases: [String: String] = [:], part = ""
    for line in try! String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8).components(separatedBy: "\n") {
        if line.hasPrefix("== ") { part = String(line.dropFirst(3)) } else if !part.isEmpty { cases[part, default: ""] += line + "\n" }
    }
    func lines(_ name: String) -> [String] { (cases[name] ?? "").split(separator: "\n").map(String.init) }
    func bytes(_ name: String) -> Data { Data((cases[name] ?? "").utf8) }
    func uses(_ rows: [CloudRow]) -> String { rows.map { "\($0.key)\t\($0.commits)\n" }.joined() }

    var own = CloudWords(snapshot: bytes("snapshot"))!
    check("cloud: snapshot", own.rows.count == 5 && own.tick == 1000)
    let woken = CloudWords.woken(bytes("snapshot")) ?? Data()
    check("cloud: woken", woken == bytes("woken"), String(decoding: woken, as: UTF8.self))
    check("cloud: then awake", CloudWords.woken(woken) == nil && CloudWords.woken(own.snapshot(from: "x")) == nil)
    (own.name, own.time) = ("书房的\"电脑\"", 1_767_000_000_000)
    check("cloud: written", own.written() == bytes("written"), String(decoding: own.written(), as: UTF8.self))
    let read = CloudWords(written: bytes("written"))!
    check("cloud: read", read.name == own.name && read.time == own.time && uses(read.rows) == uses(own.rows))
    var known = CloudKnown()
    known.remember(lines("known").map { line in
        let end = line.lastIndex(of: "\t")!
        return CloudRow(key: String(line[..<end]), commits: Int(line[line.index(after: end)...])!)
    })
    check("cloud: known is kept", CloudKnown(known.data) == known && known.uses.count == 5)
    check("cloud: changed", uses(own.changed(against: known)) == cases["changed"], uses(own.changed(against: known)))
    check("cloud: news", uses(read.news(against: known)) == cases["news"], uses(read.news(against: known)))
    check("cloud: junk", CloudWords(written: Data("x".utf8)) == nil && CloudWords(written: Data("{\"v\":2}\n".utf8)) == nil && CloudKnown(Data([1, 2])) == nil)

    let shown = lines("password").first ?? ""
    let password = CloudPassword.clean(shown) ?? ""
    check("cloud: password", lines("password").count == 2 && lines("password").allSatisfy { CloudPassword.clean($0) == password }
        && CloudPassword.shown(password) == shown && lines("no password").allSatisfy { CloudPassword.clean($0) == nil })
    let made = CloudPassword.make((0..<19).map { UInt8($0 * 13) })
    check("cloud: made password", CloudPassword.clean(made) == made)

    let text = own.written() + Data((0..<4000).map { UInt8(97 + $0 % 7) })
    check("cloud: packed", CloudPack.unsqueeze(CloudPack.squeeze(text)) == text && CloudPack.unsqueeze(Data([1, 9, 0, 0, 0, 1])) == nil)
    #if canImport(CryptoKit)
    let sealed = lines("sealed")
    func hex(_ s: String) -> Data { Data(stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }) }
    check("cloud: sealed", CloudSeal.seal(hex(sealed[2]), password: password, name: sealed[0], nonce: hex(sealed[1])) == hex(sealed[3]))
    check("cloud: opened", CloudSeal.open(hex(sealed[3]), password: password, name: sealed[0]) == .opened(hex(sealed[2])))
    check("cloud: not opened", CloudSeal.open(hex(sealed[3]), password: password, name: "x") == .damaged
        && CloudSeal.open(hex(sealed[3]), password: made, name: sealed[0]) == .otherPassword)
    #endif

    // The settings, with the cases of windows/tests/GroupTest.cpp
    func parsed<T: Decodable>(_ name: String, _ type: T.Type) -> T { try! JSONDecoder().decode(type, from: bytes(name)) }
    func settings(_ name: String) -> [String: SettingValue] {
        var out: [String: SettingValue] = [:]
        for (path, value) in parsed(name, SettingTree.self).leaves { if let key = SettingsLog.key(path, kind: "phone") { out[key] = value } }
        return out
    }
    var log = SettingsLog()
    let (defaults, here) = (settings("settings defaults"), settings("settings here"))
    log.note(here, defaults: defaults, when: 1000)
    check("settings: told", log.shared == parsed("settings told", SharedSettings.self), "\(log.shared)")
    check("settings: heard", log.merge(parsed("settings heard", SharedSettings.self), now: 100_000) && !log.merge(parsed("settings heard", SharedSettings.self), now: 100_000))
    let due = log.due(here)
    check("settings: due", due == parsed("settings due", [String: SettingValue].self), "\(due)")
    log.note(here, defaults: defaults, when: 5000)
    check("settings: what is due is no change of this device", log.due(here) == due && log.shared == parsed("settings told then", SharedSettings.self), "\(log.shared)")
    var tree = parsed("settings here", SettingTree.self)
    for (key, value) in due { tree.set(SettingsLog.path(key, kind: "phone")!.split(separator: "."), value) }
    var now = here.merging(due) { $1 }
    check("settings: written", tree.leaves["input.fuzzy.zh_z"] == .flag(false) && tree.leaves["input.fuzzy.n_l"] == .flag(false) && tree.leaves["appearance.accent"] == .text("#112233"))
    log.written(due.keys, now: now)
    log.note(now, defaults: defaults, when: 6000)
    check("settings: then nothing is due", log.due(now).isEmpty && log.shared == parsed("settings told then", SharedSettings.self))
    now["input.fuzzy.zh_z"] = .flag(true)
    log.note(now, defaults: defaults, when: 1500)
    check("settings: a change counts, also with a slow clock", log.shared.entries["input.fuzzy.zh_z"] == .init(v: .flag(true), t: 2001))
    check("settings: kept", (try? JSONDecoder().decode(SettingsLog.self, from: JSONEncoder().encode(log))) == log)

    // Three devices, typing and deleting at the same time, often without the storage.
    struct Device {
        var words: [String: Int] = [:], tick = 0.0, known = CloudKnown(), mine = CloudWords(), hasBase = false, have: [String: Int] = [:]
        var own: CloudWords {
            var w = CloudWords()
            w.tick = tick
            w.rows = words.sorted { $0.key < $1.key }.map { CloudRow(key: $0.key, commits: $0.value) }
            return w
        }
    }
    var storage: [String: (version: Int, data: Data)] = [:], sent = 0
    func round(_ d: inout Device, _ id: String, upload: Bool) {
        for (name, file) in storage where !name.hasPrefix(id) && d.have[name] != file.version {
            var theirs = CloudWords(written: file.data)!
            let all = theirs.rows
            theirs.rows = theirs.news(against: d.known)
            for row in CloudWords(snapshot: theirs.snapshot(from: "x"))!.rows where abs(row.commits) > abs(d.words[row.key] ?? 0) { d.words[row.key] = row.commits }
            d.tick = max(d.tick, theirs.tick)
            d.known.remember(all)
            d.have[name] = file.version
        }
        guard upload else { return }
        func put(_ kind: String, _ words: CloudWords) {
            storage[id + kind] = ((storage[id + kind]?.version ?? 0) + 1, words.written())
            sent += 1
        }
        let own = d.own, changed = own.changed(against: d.known)
        if !d.hasBase || d.mine.rows.count > 40 {
            put(".all", own.full(with: d.mine, changed))
            d.mine = CloudWords()
            d.mine.tick = own.tick
            put(".new", d.mine)
            d.hasBase = true
        } else if !changed.isEmpty {
            d.mine.overlay(changed, tick: own.tick)
            put(".new", d.mine)
        }
        d.known.remember(changed)
    }
    var random = SystemRandomNumberGenerator()
    var (agree, counts) = (true, true)
    for _ in 0..<12 {
        var devices = [Device(), Device(), Device()], most: [String: Int] = [:]
        storage = [:]
        for _ in 0..<400 {
            let who = Int.random(in: 0..<3, using: &random), key = "code\(Int.random(in: 0..<90, using: &random)) \tw"
            switch Int.random(in: 0..<20, using: &random) {
            case 0..<13:
                devices[who].words[key] = abs(devices[who].words[key] ?? 0) + 1
                devices[who].tick += 1
                most[key] = max(most[key] ?? 0, devices[who].words[key]!)
            case 13: if let n = devices[who].words[key] { devices[who].words[key] = min(-1, -abs(n)) }
            case let what: round(&devices[who], "abc".map(String.init)[who], upload: what < 19)
            }
        }
        for i in 0..<12 { round(&devices[i % 3], "abc".map(String.init)[i % 3], upload: true) }
        let before = sent
        for i in 0..<6 { round(&devices[i % 3], "abc".map(String.init)[i % 3], upload: true) }
        agree = agree && sent == before
        for d in devices { agree = agree && d.words.count == devices[0].words.count && d.words.allSatisfy { ($0.value < 0) == (devices[0].words[$0.key] ?? 0 < 0) } }
        for (key, n) in most { counts = counts && devices.map { abs($0.words[key] ?? 0) }.max()! >= n }
    }
    check("cloud: three devices agree, then stay quiet", agree)
    check("cloud: no use of a word is lost", counts)
}

// MARK: typesetting

if CommandLine.arguments.count > 3 {
    let marks = [Typeset.mark: "_", Typeset.back: "<"]
    var count = 0
    for row in try! String(contentsOfFile: CommandLine.arguments[3], encoding: .utf8).split(separator: "\n") where !row.hasPrefix("#") {
        let part = row.split(separator: "\t", omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "\\n", with: "\n") }
        guard part.count == 4, let kind = ["key": Typeset.Kind.key, "word": .word, "raw": .raw][part[1]] else {
            check("typesetting: a line of the examples", false, String(row))
            continue
        }
        let written = Typeset.fit(part[2], after: part[0], kind).map { marks[$0] ?? String($0) }.joined()
        count += 1
        if written != part[3] { check("typesetting: \(row)", false, written) }
    }
    check("typesetting: \(count) examples", count > 90)
}
do {
    /// Types and deletes like the keyboard does.
    struct Page {
        var text = "", spaces = AddedSpaces()
        mutating func type(_ s: String, _ kind: Typeset.Kind = .word) {
            let fitted = Typeset.fit(s, after: text, kind, gap: spaces.wanted(after: text))
            let (backs, new) = Typeset.settle(fitted)
            for _ in 0..<backs { text.removeLast(); _ = spaces.deleted() }
            text += spaces.take(new)
        }
        mutating func delete() {
            let also = spaces.deleted()
            if !also, text.last == " " { spaces.decline(after: String(text.dropLast())) }
            text.removeLast(also ? 2 : 1)
        }
    }
    let marks = "等等。。\(Typeset.back)\(Typeset.back)……\(Typeset.mark)3"
    check("typesetting: several at once", Typeset.plain(marks) == "等等…… 3", Typeset.plain(marks))
    var page = Page()
    page.type("我有"); page.type("3", .key); page.type("辆汽车")
    check("typesetting: 我有 3 辆汽车", page.text == "我有 3 辆汽车", page.text)
    for _ in 0..<3 { page.delete() }
    check("typesetting: the space goes with the last character behind it", page.text == "我有 3", page.text)
    page.delete()
    check("typesetting: also the one before", page.text == "我有", page.text)
    page.type("5", .key)
    check("typesetting: it comes again", page.text == "我有 5", page.text)
    // The caret behind the space, one deletion: gone, and it stays away.
    page.text = "我有 "; page.spaces.forget()
    page.delete()
    page.type("5", .key)
    check("typesetting: a space that was deleted does not come back", page.text == "我有5", page.text)
    page.type("辆")
    check("typesetting: elsewhere it does", page.text == "我有5 辆", page.text)
    page.text = ""
    page.type("我有"); page.type("5", .key)
    check("typesetting: a new text begins anew", page.text == "我有 5", page.text)
    for _ in 0..<3 { page.type("。") }
    check("typesetting: 。。。 is ……", page.text == "我有 5……", page.text)
    for _ in 0..<2 { page.delete() }
    page.delete()
    check("typesetting: counted right behind an ellipsis", page.text == "我有", page.text)
}

print(failures == 0 ? "OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
