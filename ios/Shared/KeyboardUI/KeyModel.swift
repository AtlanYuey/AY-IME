import UIKit

/// Which set of keys is showing.
enum KeyboardPage: Sendable, Equatable {
    case letters, numbers, symbols
}

enum ShiftState: Sendable, Equatable {
    case off, on, locked
}

/// What a key does. The controller decides how an action reaches Rime or the text field.
enum KeyAction: Sendable, Equatable {
    case character(String)      // letters, digits, punctuation
    case t9Digit(String)        // 九键 2…9
    case t9Separator            // 九键 "1 分词"
    case backspace
    case space
    case returnKey
    case shift
    case page(KeyboardPage)
    case toggleLanguage
    case nextKeyboard
    case reinput                // 九键 "重输": clear the composition
    case clearAll               // swipe up on delete: everything before the cursor
    case restoreDeleted         // swipe down on delete: bring back what was cleared
    case none
}

struct KeyModel: Sendable, Equatable {
    enum Role: Sendable, Equatable {
        case character, function, returnKey, space, language, t9
    }

    var action: KeyAction
    var title = ""
    var subtitle = ""           // small text: digit on 九键 keys, swipe-up hint
    var symbol: String?         // SF Symbol name
    var alternate: String?      // character produced by swiping up or down (shown as a hint)
    var role: Role = .character
    var callout = false         // balloon preview while pressed
    var repeats = false
    var accented = false
    var enabled = true
}

/// A key placed on a grid measured in "units"; the view maps units to points.
struct PlacedKey: Sendable, Equatable {
    var model: KeyModel
    var x: CGFloat
    var y: CGFloat              // row index
    var width: CGFloat
    var height: CGFloat = 1
}

struct KeyboardLayout: Sendable, Equatable {
    var columns: CGFloat
    var rows: Int
    var keys: [PlacedKey]
    /// Area (in units) occupied by the 九键 side list, if any.
    var sideList: CGRect?
    var isT9 = false
}

/// Context that changes what keys show.
struct LayoutContext: Sendable, Equatable {
    var chinese = true
    var page: KeyboardPage = .letters
    /// The page the symbols page's 返回 goes back to (the page whose 符 opened it).
    var symbolsReturn: KeyboardPage = .numbers
    var shift: ShiftState = .off
    var t9 = false
    var needsGlobe = false
    var keyboardType: UIKeyboardType = .default
    var returnTitle = "换行"
    var returnAccented = false
    var returnEnabled = true
}

enum KeyboardLayouts {
    // Every page is 10 units wide. Page-switch keys sit in fixed spots so that the
    // key that opens a page and the key that leaves it are in the same place:
    // 123 (letters) ↔ 返回 (numbers) in `switchSpot`, 符 (numbers, 九键) ↔ 返回
    // (symbols) in `symbolSpot`.
    static let switchSpot: (x: CGFloat, width: CGFloat) = (0, 2)
    static let symbolSpot: (x: CGFloat, width: CGFloat) = (2, 2.1)
    /// 九键 and number keypad columns: side list | three keys | function column.
    private static let padSide: CGFloat = 2
    private static let padKey: CGFloat = 2.1
    private static let padRight: CGFloat = 1.7
    private static var padRightX: CGFloat { padSide + 3 * padKey }

    static func make(_ c: LayoutContext) -> KeyboardLayout {
        switch c.page {
        case .letters: return (c.t9 && c.chinese) ? t9(c) : qwerty(c)
        case .numbers: return numbers(c)
        case .symbols: return symbols(c)
        }
    }

    // MARK: 26 键

    /// Characters typed by swiping a letter key up or down, shown small above the letter.
    static func hints(chinese: Bool) -> [Character: String] {
        let rows: [(String, [String])] = [
            ("qwertyuiop", ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]),
            ("asdfghjkl", chinese
                ? ["-", "/", "：", "；", "（", "）", "～", "“", "”"]
                : ["-", "/", ":", ";", "(", ")", "~", "\"", "'"]),
            ("zxcvbnm", chinese
                ? ["@", "·", "#", "`", "？", "！", "…"]
                : ["@", "&", "#", "`", "?", "!", "…"]),
        ]
        var map: [Character: String] = [:]
        for (letters, symbols) in rows {
            for (ch, sym) in zip(letters, symbols) { map[ch] = sym }
        }
        return map
    }

    static func qwerty(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        // Chinese shows capitals like the reference keyboards; English follows Shift.
        let upper = c.chinese || c.shift != .off
        let hints = Self.hints(chinese: c.chinese)

        func letter(_ ch: Character, x: CGFloat, y: CGFloat) -> PlacedKey {
            let s = String(ch)
            let shown = upper ? s.uppercased() : s
            let hint = hints[ch]
            return PlacedKey(model: KeyModel(action: .character(s), title: shown, subtitle: hint ?? "",
                                             alternate: hint, callout: true),
                             x: x, y: y, width: 1)
        }

        for (i, ch) in "qwertyuiop".enumerated() { keys.append(letter(ch, x: CGFloat(i), y: 0)) }
        for (i, ch) in "asdfghjkl".enumerated() { keys.append(letter(ch, x: 0.5 + CGFloat(i), y: 1)) }

        let shiftSymbol: String
        switch c.shift {
        case .off: shiftSymbol = "shift"
        case .on: shiftSymbol = "shift.fill"
        case .locked: shiftSymbol = "capslock.fill"
        }
        keys.append(PlacedKey(model: KeyModel(action: .shift, symbol: shiftSymbol, role: .function),
                              x: 0, y: 2, width: 1.3))
        for (i, ch) in "zxcvbnm".enumerated() { keys.append(letter(ch, x: 1.5 + CGFloat(i), y: 2)) }
        keys.append(PlacedKey(model: backspace(), x: 8.7, y: 2, width: 1.3))

        // 123 | ， | space | 中英 | return, as on the reference keyboard.
        var x: CGFloat = 0
        func add(_ m: KeyModel, _ w: CGFloat) {
            keys.append(PlacedKey(model: m, x: x, y: 3, width: w)); x += w
        }
        add(KeyModel(action: .page(.numbers), title: "123", role: .function), switchSpot.width)
        if c.needsGlobe { add(globe(), 1) }
        let punctKey: KeyModel
        if c.chinese {
            punctKey = KeyModel(action: .character("，"), title: "，", subtitle: "。", alternate: "。")
        } else {
            switch c.keyboardType {
            case .emailAddress:
                punctKey = KeyModel(action: .character("@"), title: "@", subtitle: ".", alternate: ".")
            case .URL, .webSearch:
                punctKey = KeyModel(action: .character("."), title: ".", subtitle: "/", alternate: "/")
            default:
                punctKey = KeyModel(action: .character(","), title: ",", subtitle: ".", alternate: ".")
            }
        }
        add(punctKey, 1)
        let tail: CGFloat = c.needsGlobe ? 1 + 2.1 : 1.1 + 2.15
        add(space(c), 10 - x - tail)
        add(language(c), c.needsGlobe ? 1 : 1.1)
        add(returnKey(c), 10 - x)
        return KeyboardLayout(columns: 10, rows: 4, keys: keys)
    }

    static func returnKey(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .returnKey, title: c.returnTitle, role: .returnKey,
                 accented: c.returnAccented, enabled: c.returnEnabled)
    }

    static func backspace() -> KeyModel {
        KeyModel(action: .backspace, symbol: "delete.left", role: .function, repeats: true)
    }

    private static func space(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .space, title: c.chinese ? "空格" : "space", role: .space)
    }

    private static func language(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .toggleLanguage, title: c.chinese ? "中" : "英", subtitle: c.chinese ? "英" : "中",
                 role: .language)
    }

    private static func globe() -> KeyModel {
        KeyModel(action: .nextKeyboard, symbol: "globe", role: .function)
    }

    // MARK: 数字 / 符号

    /// 数字: a phone-style keypad with a scrolling symbol list on the left, shaped like 九键.
    static func numbers(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        func digit(_ s: String, col: Int, row: Int) -> PlacedKey {
            PlacedKey(model: KeyModel(action: .character(s), title: s, role: .t9),
                      x: padSide + CGFloat(col) * padKey, y: CGFloat(row), width: padKey)
        }
        for i in 0..<9 { keys.append(digit(String(i + 1), col: i % 3, row: i / 3)) }
        keys.append(PlacedKey(model: backspace(), x: padRightX, y: 0, width: padRight))
        keys.append(PlacedKey(model: KeyModel(action: .character("."), title: ".", role: .t9),
                              x: padRightX, y: 1, width: padRight))
        keys.append(PlacedKey(model: returnKey(c), x: padRightX, y: 2, width: padRight, height: 2))

        if c.needsGlobe {
            keys.append(PlacedKey(model: KeyModel(action: .page(.letters), title: "返回", role: .function),
                                  x: 0, y: 3, width: 1.55))
            keys.append(PlacedKey(model: globe(), x: 1.55, y: 3, width: 1.35))
            keys.append(PlacedKey(model: KeyModel(action: .page(.symbols), title: "符", role: .function),
                                  x: 2.9, y: 3, width: 1.2))
            keys.append(digit("0", col: 1, row: 3))
            keys.append(PlacedKey(model: space(c), x: padSide + 2 * padKey, y: 3, width: padKey))
        } else {
            // 返回 where 123 was; 符 where 九键 has it.
            keys.append(PlacedKey(model: KeyModel(action: .page(.letters), title: "返回", role: .function),
                                  x: switchSpot.x, y: 3, width: switchSpot.width))
            keys.append(PlacedKey(model: KeyModel(action: .page(.symbols), title: "符", role: .function),
                                  x: symbolSpot.x, y: 3, width: symbolSpot.width))
            keys.append(digit("0", col: 1, row: 3))
            keys.append(PlacedKey(model: space(c), x: padSide + 2 * padKey, y: 3, width: padKey))
        }
        return KeyboardLayout(columns: 10, rows: 4, keys: keys,
                              sideList: CGRect(x: 0, y: 0, width: padSide, height: 3), isT9: false)
    }

    /// Symbols listed beside the number keypad.
    static func numberSymbols(chinese: Bool) -> [String] {
        chinese
            ? ["+", "-", "×", "÷", "=", "%", "@", "，", "。", "：", "/", "（", "）", "#", "*", "¥", "~"]
            : ["+", "-", "*", "/", "=", "%", "@", ",", ":", "(", ")", "#", "$", "&", "~"]
    }

    static func symbols(_ c: LayoutContext) -> KeyboardLayout {
        let row1 = c.chinese
            ? ["【", "】", "｛", "｝", "#", "%", "^", "*", "+", "="]
            : ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
        let row2 = c.chinese
            ? ["_", "—", "\\", "|", "～", "《", "》", "€", "&", "·"]
            : ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]
        let row3 = c.chinese
            ? ["…", "、", "^_^", "？", "！", "‘", "’", "@"]
            : [".", ",", "?", "!", "'", "\"", "@", "$"]

        var keys: [PlacedKey] = []
        func ch(_ s: String) -> KeyModel { KeyModel(action: .character(s), title: s, callout: true) }
        for (i, s) in row1.enumerated() { keys.append(PlacedKey(model: ch(s), x: CGFloat(i), y: 0, width: 1)) }
        for (i, s) in row2.enumerated() { keys.append(PlacedKey(model: ch(s), x: CGFloat(i), y: 1, width: 1)) }
        let w = 8.5 / CGFloat(row3.count)
        for (i, s) in row3.enumerated() {
            keys.append(PlacedKey(model: ch(s), x: CGFloat(i) * w, y: 2, width: w))
        }
        keys.append(PlacedKey(model: backspace(), x: 8.5, y: 2, width: 1.5))

        // 拼音 where 123 was; 返回 where the 符 that opened this page was.
        var x: CGFloat = 0
        func add(_ m: KeyModel, _ w: CGFloat) {
            keys.append(PlacedKey(model: m, x: x, y: 3, width: w)); x += w
        }
        add(KeyModel(action: .page(.letters), title: c.chinese ? "拼音" : "ABC", role: .function),
            switchSpot.width)
        let back: KeyboardPage = c.symbolsReturn == .symbols ? .numbers : c.symbolsReturn
        add(KeyModel(action: .page(back), title: "返回", role: .function), symbolSpot.width)
        if c.needsGlobe {
            add(globe(), 1)
            add(space(c), 10 - x - 2.15)
        } else {
            add(space(c), 10 - x - 1.1 - 2.15)
            add(language(c), 1.1)
        }
        add(returnKey(c), 10 - x)
        return KeyboardLayout(columns: 10, rows: 4, keys: keys)
    }

    // MARK: 九键

    static func t9(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"]
        for i in 0..<9 {
            let col = CGFloat(i % 3), row = CGFloat(i / 3)
            let digitStr = String(i + 1)
            let model: KeyModel
            if i == 0 {
                model = KeyModel(action: .t9Separator, title: "分词", subtitle: digitStr,
                                 alternate: digitStr, role: .t9)
            } else {
                model = KeyModel(action: .t9Digit(digitStr), title: letters[i],
                                 subtitle: digitStr, alternate: digitStr, role: .t9)
            }
            keys.append(PlacedKey(model: model, x: padSide + col * padKey, y: row, width: padKey))
        }
        keys.append(PlacedKey(model: backspace(), x: padRightX, y: 0, width: padRight))
        keys.append(PlacedKey(model: KeyModel(action: .reinput, title: "重输", role: .function),
                              x: padRightX, y: 1, width: padRight))
        keys.append(PlacedKey(model: returnKey(c), x: padRightX, y: 2, width: padRight, height: 2))

        // Bottom row, aligned with the columns above; keep 符 reachable even when Globe is shown.
        if c.needsGlobe {
            keys.append(PlacedKey(model: KeyModel(action: .page(.numbers), title: "123", role: .function),
                                  x: 0, y: 3, width: 1.55))
            keys.append(PlacedKey(model: globe(), x: 1.55, y: 3, width: 1.35))
            keys.append(PlacedKey(model: KeyModel(action: .page(.symbols), title: "符", role: .function),
                                  x: 2.9, y: 3, width: 1.2))
        } else {
            keys.append(PlacedKey(model: KeyModel(action: .page(.numbers), title: "123", role: .function),
                                  x: switchSpot.x, y: 3, width: switchSpot.width))
            keys.append(PlacedKey(model: KeyModel(action: .page(.symbols), title: "符", role: .function),
                                  x: symbolSpot.x, y: 3, width: symbolSpot.width))
        }
        keys.append(PlacedKey(model: KeyModel(action: .space, title: "空格", role: .space),
                              x: padSide + padKey, y: 3, width: padKey))
        keys.append(PlacedKey(model: language(c), x: padSide + 2 * padKey, y: 3, width: padKey))
        return KeyboardLayout(columns: 10, rows: 4, keys: keys,
                              sideList: CGRect(x: 0, y: 0, width: padSide, height: 3), isT9: true)
    }
}

/// Return-key titles that follow the text field's `returnKeyType`.
enum ReturnKeyTitle {
    static func title(for type: UIReturnKeyType, chinese: Bool) -> (title: String, accented: Bool) {
        switch type {
        case .go: return (chinese ? "前往" : "go", true)
        case .google, .yahoo, .search: return (chinese ? "搜索" : "search", true)
        case .join: return (chinese ? "加入" : "join", true)
        case .next: return (chinese ? "下一项" : "next", false)
        case .route: return (chinese ? "路线" : "route", true)
        case .send: return (chinese ? "发送" : "send", true)
        case .done: return (chinese ? "完成" : "done", true)
        case .emergencyCall: return (chinese ? "紧急" : "SOS", true)
        case .continue: return (chinese ? "继续" : "continue", true)
        default: return (chinese ? "换行" : "return", false)
        }
    }
}
