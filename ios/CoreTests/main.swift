// Tests of the parts that need no Apple framework. Runs on Linux too:
//   swiftc -swift-version 6 ios/CoreTests/main.swift ios/Shared/Predict/*.swift ios/Shared/Sync/LocalNetwork.swift \
//     -o /tmp/core && /tmp/core <folder with next_words.tsv and letters.bin>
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
check("English", cost("h", after: "t", .english) + 1 < cost("x", after: "t", .english))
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
for (text, wanted) in [("打了8", "%"), ("3+5", "="), ("2026", "-"), ("2026-12", "-"), ("下午3", ":"), ("12.5", "%"),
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
check("it stays until the finger returns", Flick.counts(dx: 20, dy: -22, keyHeight: 42, typing: false, active: true)
      && !Flick.counts(dx: 0, dy: -14, keyHeight: 42, typing: false, active: true))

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

print(failures == 0 ? "OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
