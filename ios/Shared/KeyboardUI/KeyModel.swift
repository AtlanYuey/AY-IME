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
    var shift: ShiftState = .off
    var t9 = false
    var needsGlobe = false
    var returnTitle = "换行"
    var returnAccented = false
    var returnEnabled = true
}

enum KeyboardLayouts {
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
        var shiftKey = KeyModel(action: .shift, symbol: shiftSymbol, role: .function)
        shiftKey.accented = false
        keys.append(PlacedKey(model: shiftKey, x: 0, y: 2, width: 1.3))
        for (i, ch) in "zxcvbnm".enumerated() { keys.append(letter(ch, x: 1.5 + CGFloat(i), y: 2)) }
        keys.append(PlacedKey(model: backspace(), x: 8.7, y: 2, width: 1.3))

        keys += bottomRow(c, leading: KeyModel(action: .page(.numbers), title: "123", role: .function),
                          comma: true)
        return KeyboardLayout(columns: 10, rows: 4, keys: keys)
    }

    /// 123 / 中英 / ， / space / return. Widths add up to 10 units.
    private static func bottomRow(_ c: LayoutContext, leading: KeyModel, comma: Bool) -> [PlacedKey] {
        var row: [PlacedKey] = []
        var x: CGFloat = 0
        func add(_ m: KeyModel, _ w: CGFloat) {
            row.append(PlacedKey(model: m, x: x, y: 3, width: w)); x += w
        }
        let returnWidth: CGFloat = 2.25
        add(leading, 1.25)
        if c.needsGlobe {
            add(KeyModel(action: .nextKeyboard, symbol: "globe", role: .function), 1.25)
        }
        add(KeyModel(action: .toggleLanguage, title: c.chinese ? "中" : "英",
                     subtitle: c.chinese ? "英" : "中", role: .language), 1.25)
        if comma {
            let m = c.chinese
                ? KeyModel(action: .character("，"), title: "，", subtitle: "。", alternate: "。", role: .character)
                : KeyModel(action: .character(","), title: ",", subtitle: ".", alternate: ".", role: .character)
            add(m, 1)
        }
        let spaceWidth = 10 - x - returnWidth
        add(KeyModel(action: .space, title: c.chinese ? "空格" : "space", role: .space), spaceWidth)
        add(returnKey(c), returnWidth)
        return row
    }

    static func returnKey(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .returnKey, title: c.returnTitle, role: .returnKey,
                 accented: c.returnAccented, enabled: c.returnEnabled)
    }

    static func backspace() -> KeyModel {
        KeyModel(action: .backspace, symbol: "delete.left", role: .function, repeats: true)
    }

    // MARK: 数字 / 符号

    /// 数字: a phone-style keypad with a scrolling symbol list on the left (like 九键).
    static func numbers(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        let d: CGFloat = 1.25
        let right: CGFloat = 1 + 3 * d
        func digit(_ s: String, col: Int, row: Int) -> PlacedKey {
            PlacedKey(model: KeyModel(action: .character(s), title: s, role: .t9), x: 1 + CGFloat(col) * d,
                      y: CGFloat(row), width: d)
        }
        for i in 0..<9 { keys.append(digit(String(i + 1), col: i % 3, row: i / 3)) }
        keys.append(PlacedKey(model: backspace(), x: right, y: 0, width: 1))
        keys.append(PlacedKey(model: KeyModel(action: .character("."), title: ".", role: .t9), x: right, y: 1, width: 1))
        keys.append(PlacedKey(model: returnKey(c), x: right, y: 2, width: 1, height: 2))

        keys.append(PlacedKey(model: KeyModel(action: .page(.symbols), title: "符", role: .function),
                              x: 0, y: 3, width: 1))
        let back = KeyModel(action: .page(.letters), title: "返回", role: .function)
        keys.append(PlacedKey(model: back, x: 1, y: 3, width: d))
        keys.append(digit("0", col: 1, row: 3))
        keys.append(PlacedKey(model: KeyModel(action: .space, title: c.chinese ? "空格" : "space", role: .space),
                              x: 1 + 2 * d, y: 3, width: d))
        return KeyboardLayout(columns: 2 + 3 * d, rows: 4, keys: keys,
                              sideList: CGRect(x: 0, y: 0, width: 1, height: 3), isT9: false)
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
            ? ["…", "，", "^_^", "？", "！", "‘", "’"]
            : [".", ",", "?", "!", "'"]
        return symbolGrid(c, row1: row1, row2: row2, row3: row3,
                          switchKey: KeyModel(action: .page(.numbers), title: "123", role: .function))
    }

    private static func symbolGrid(_ c: LayoutContext, row1: [String], row2: [String], row3: [String],
                                   switchKey: KeyModel) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        func ch(_ s: String) -> KeyModel { KeyModel(action: .character(s), title: s, callout: true) }
        for (i, s) in row1.enumerated() { keys.append(PlacedKey(model: ch(s), x: CGFloat(i), y: 0, width: 1)) }
        for (i, s) in row2.enumerated() { keys.append(PlacedKey(model: ch(s), x: CGFloat(i), y: 1, width: 1)) }
        keys.append(PlacedKey(model: switchKey, x: 0, y: 2, width: 1.3))
        let w = 7 / CGFloat(row3.count)
        for (i, s) in row3.enumerated() {
            keys.append(PlacedKey(model: ch(s), x: 1.5 + CGFloat(i) * w, y: 2, width: w))
        }
        keys.append(PlacedKey(model: backspace(), x: 8.7, y: 2, width: 1.3))
        let back = KeyModel(action: .page(.letters), title: c.chinese ? "拼音" : "ABC", role: .function)
        keys += bottomRow(c, leading: back, comma: false)
        return KeyboardLayout(columns: 10, rows: 4, keys: keys)
    }

    // MARK: 九键

    /// Column widths: side list 1 | three digit columns 1.25 | right column 1.
    static func t9(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        let d: CGFloat = 1.25
        let right: CGFloat = 1 + 3 * d
        let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"]
        for i in 0..<9 {
            let col = CGFloat(i % 3), row = CGFloat(i / 3)
            let model: KeyModel
            if i == 0 {
                model = KeyModel(action: .t9Separator, title: "分词", subtitle: "1", role: .t9)
            } else {
                model = KeyModel(action: .t9Digit(String(i + 1)), title: letters[i],
                                 subtitle: String(i + 1), role: .t9)
            }
            keys.append(PlacedKey(model: model, x: 1 + col * d, y: row, width: d))
        }
        keys.append(PlacedKey(model: backspace(), x: right, y: 0, width: 1))
        keys.append(PlacedKey(model: KeyModel(action: .reinput, title: "重输", role: .function),
                              x: right, y: 1, width: 1))
        keys.append(PlacedKey(model: returnKey(c), x: right, y: 2, width: 1, height: 2))

        // Bottom row, aligned with the columns above.
        keys.append(PlacedKey(model: KeyModel(action: .page(.numbers), title: "123", role: .function),
                              x: 0, y: 3, width: 1))
        if c.needsGlobe {
            keys.append(PlacedKey(model: KeyModel(action: .nextKeyboard, symbol: "globe", role: .function),
                                  x: 1, y: 3, width: d))
        } else {
            keys.append(PlacedKey(model: KeyModel(action: .page(.symbols), title: "符", role: .function),
                                  x: 1, y: 3, width: d))
        }
        keys.append(PlacedKey(model: KeyModel(action: .space, title: "空格", role: .space),
                              x: 1 + d, y: 3, width: d))
        keys.append(PlacedKey(model: KeyModel(action: .toggleLanguage, title: "中", subtitle: "英", role: .language),
                              x: 1 + 2 * d, y: 3, width: d))
        return KeyboardLayout(columns: 2 + 3 * d, rows: 4, keys: keys,
                              sideList: CGRect(x: 0, y: 0, width: 1, height: 3), isT9: true)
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
