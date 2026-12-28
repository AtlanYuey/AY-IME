import UIKit

/// Which set of keys is showing.
enum KeyboardPage: Sendable, Equatable {
    case letters, numbers, symbols
}

enum ShiftState: Sendable, Equatable {
    case off, on, locked
}

/// What the letter keys write.
enum Language: Sendable, Equatable {
    case chinese, english, spanish

    var name: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "English"
        case .spanish: return "Español"
        }
    }
    /// On the language key.
    var mark: String {
        switch self {
        case .chinese: return "中"
        case .english: return "英"
        case .spanish: return "西"
        }
    }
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
    case language(Language)     // chosen above the language key
    case nextKeyboard
    case reinput                // 九键 "重输": clear the composition
    case clearAll               // swipe up on delete: everything before the cursor
    case restoreDeleted         // swipe down on delete: bring back what was cleared
    case none
}

/// One of the things in the bubble above a key that is held, or pushed up if it has no `alternate`.
struct KeyChoice: Sendable, Equatable {
    var title: String
    var action: KeyAction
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
    var alternateDown: String?  // … another one for swiping down
    var choices: [KeyChoice] = []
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
    /// 九键 and the number keypad: the gaps between rows are as narrow as those between columns.
    var isPad = false
}

/// Context that changes what keys show.
struct LayoutContext: Sendable, Equatable {
    var language = Language.chinese
    var chinese: Bool {
        get { language == .chinese }
        set { language = newValue ? .chinese : .english }
    }
    var page: KeyboardPage = .letters
    /// The page the symbols page's 返回 goes back to (the page whose 符 opened it).
    var symbolsReturn: KeyboardPage = .numbers
    var shift: ShiftState = .off
    var t9 = false
    var bottomRow: AYSettings.BottomRow = .numbers
    var needsGlobe = false
    var keyboardType: UIKeyboardType = .default
    var returnTitle = "换行"
    var returnAccented = false
    var returnEnabled = true
}

enum KeyboardLayouts {
    // Every page is 10 units wide. Page-switch keys sit in fixed spots so that the
    // key that opens a page and the key that leaves it are in the same place.
    // `BottomRow.numbers`: 123 | ， | space | 中英 | return
    //   123 (letters) ↔ back (numbers) at the left, 符号 (numbers, 九键) ↔ 返回 (symbols) next to it.
    // `BottomRow.symbols`: 符号 | 中英 | ， | space | 。 | 123 | return
    //   符号 (letters, numbers, 九键) ↔ 返回 (symbols) at the left, 123 ↔ 返回 (numbers) near the right.
    static let switchSpot: (x: CGFloat, width: CGFloat) = (0, 2)
    static let symbolSpot: (x: CGFloat, width: CGFloat) = (2, 2.1)
    private static let leftSymbols: CGFloat = 1.25
    private static let rightSwitch: (x: CGFloat, width: CGFloat) = (7.2, 1.2)
    /// 九键 and number keypad columns: side list | three keys | function column, as wide as the list.
    private static let padSide: CGFloat = 1.83
    private static let padKey: CGFloat = (10 - 2 * padSide) / 3
    private static var padRightX: CGFloat { 10 - padSide }
    private static func pad(_ m: KeyModel, _ column: Int, _ row: Int, height: CGFloat = 1) -> PlacedKey {
        let x = column == 0 ? 0 : padSide + CGFloat(column - 1) * padKey
        return PlacedKey(model: m, x: x, y: CGFloat(row), width: column == 0 || column == 4 ? padSide : padKey, height: height)
    }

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

    /// Spanish: ñ has a key of its own, a swipe down gives a vowel its accent, and ¿ ¡ lie beside ? !.
    private static let spanishHints: [Character: String] = {
        let rows = [("qwertyuiop", "1234567890"), ("asdfghjklñ", "@/:;()¿?\"'"), ("zxcvbnm", "-€#+¡!…")]
        return Dictionary(uniqueKeysWithValues: rows.flatMap { zip($0.0, $0.1).map { ($0, String($1)) } })
    }()
    private static let accents: [Character: [String]] = [
        "a": ["á", "ª"], "e": ["é"], "i": ["í"], "o": ["ó", "º"], "u": ["ú", "ü"], "n": ["ñ"], "c": ["ç"],
    ]

    static func qwerty(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        let spanish = c.language == .spanish
        // Chinese shows capitals like the reference keyboards; English follows Shift.
        let upper = c.chinese || c.shift != .off
        let hints = spanish ? spanishHints : Self.hints(chinese: c.chinese)

        func letter(_ ch: Character, x: CGFloat, y: CGFloat) -> PlacedKey {
            let s = String(ch)
            let shown = upper ? s.uppercased() : s
            let hint = hints[ch]
            var model = KeyModel(action: .character(s), title: shown, subtitle: hint ?? "", alternate: hint, callout: true)
            if spanish, let more = accents[ch] {
                let written = more.map { upper && $0 != "ª" && $0 != "º" ? $0.uppercased() : $0 }
                model.choices = written.map { KeyChoice(title: $0, action: .character($0.lowercased())) }
                if "aeiou".contains(ch) {
                    model.alternateDown = more[0]
                    model.subtitle += " " + more[0]
                }
            }
            return PlacedKey(model: model, x: x, y: y, width: 1)
        }

        for (i, ch) in "qwertyuiop".enumerated() { keys.append(letter(ch, x: CGFloat(i), y: 0)) }
        let middle = spanish ? "asdfghjklñ" : "asdfghjkl"
        for (i, ch) in middle.enumerated() {
            keys.append(letter(ch, x: (spanish ? 0 : 0.5) + CGFloat(i), y: 1))
        }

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

        var x: CGFloat = 0
        func add(_ m: KeyModel, _ w: CGFloat) {
            keys.append(PlacedKey(model: m, x: x, y: 3, width: w)); x += w
        }
        let (comma, period) = punctuation(c)
        func alone(_ s: String) -> KeyModel { KeyModel(action: .character(s), title: s) }
        switch c.bottomRow {
        case .numbers:
            add(KeyModel(action: .page(.numbers), title: "123", role: .function), switchSpot.width)
            if c.needsGlobe { add(globe(), 1) }
            add(KeyModel(action: .character(comma), title: comma, subtitle: period, alternate: period), 1)
            let tail: CGFloat = c.needsGlobe ? 1 + 2.1 : 1.1 + 2.15
            add(space(c), 10 - x - tail)
            add(language(c), c.needsGlobe ? 1 : 1.1)
        case .symbols:
            add(symbolsKey, c.needsGlobe ? 1.15 : leftSymbols)
            if c.needsGlobe { add(globe(), 1) }
            add(language(c), c.needsGlobe ? 1 : 1.1)
            let w: CGFloat = c.needsGlobe ? 0.9 : 1
            add(alone(comma), w)
            add(space(c), rightSwitch.x - w - x)
            add(alone(period), w)
            add(KeyModel(action: .page(.numbers), title: "123", role: .function), rightSwitch.width)
        }
        add(returnKey(c), 10 - x)
        return KeyboardLayout(columns: 10, rows: 4, keys: keys)
    }

    /// The two punctuation marks beside the space bar.
    private static func punctuation(_ c: LayoutContext) -> (String, String) {
        if c.chinese { return ("，", "。") }
        switch c.keyboardType {
        case .emailAddress: return ("@", ".")
        case .URL, .webSearch: return c.bottomRow == .numbers ? (".", "/") : ("/", ".")
        default: return (",", ".")
        }
    }

    private static let symbolsKey = KeyModel(action: .page(.symbols), title: "符号", role: .function)

    static func returnKey(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .returnKey, title: c.returnTitle, role: .returnKey,
                 accented: c.returnAccented, enabled: c.returnEnabled)
    }

    static func backspace() -> KeyModel {
        KeyModel(action: .backspace, symbol: "delete.left", role: .function, repeats: true)
    }

    private static func spaceTitle(_ c: LayoutContext) -> String {
        switch c.language {
        case .chinese: return "空格"
        case .english: return "space"
        case .spanish: return "espacio"
        }
    }

    private static func space(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .space, title: spaceTitle(c), role: .space)
    }

    private static func language(_ c: LayoutContext) -> KeyModel {
        KeyModel(action: .toggleLanguage, title: c.language.mark, subtitle: (c.chinese ? Language.english : .chinese).mark,
                 choices: [Language.spanish, .english, .chinese].map { KeyChoice(title: $0.name, action: .language($0)) },
                 role: .language)
    }

    private static func globe() -> KeyModel {
        KeyModel(action: .nextKeyboard, symbol: "globe", role: .function)
    }

    // MARK: 数字 / 符号

    /// 数字: a phone-style keypad with a scrolling symbol list on the left, shaped like 九键.
    /// The bar above it offers punctuation (`SymbolGuess`).
    static func numbers(_ c: LayoutContext) -> KeyboardLayout {
        func key(_ s: String) -> KeyModel { KeyModel(action: .character(s), title: s, role: .t9) }
        var keys = (0..<9).map { pad(key(String($0 + 1)), $0 % 3 + 1, $0 / 3) }
        keys.append(pad(backspace(), 4, 0))
        keys.append(pad(KeyModel(action: .space, title: spaceTitle(c), role: .function), 4, 1))
        keys.append(pad(c.needsGlobe ? globe() : KeyModel(action: .character("@"), title: "@", role: .function), 4, 2))
        keys.append(pad(returnKey(c), 4, 3))
        keys.append(pad(key("0"), 2, 3))
        switch c.bottomRow {
        case .numbers:   // back where 123 was
            keys.append(pad(KeyModel(action: .page(.letters), title: "返回", symbol: "arrow.left", role: .function,
                                     accented: true), 0, 3))
            keys.append(pad(KeyModel(action: .page(.symbols), title: "符号", role: .t9), 1, 3))
            keys.append(pad(key("."), 3, 3))
        case .symbols:
            keys.append(pad(symbolsKey, 0, 3))
            keys.append(pad(key("."), 1, 3))
            keys.append(pad(KeyModel(action: .page(.letters), title: "返回", role: .t9), 3, 3))
        }
        return KeyboardLayout(columns: 10, rows: 4, keys: keys,
                              sideList: CGRect(x: 0, y: 0, width: padSide, height: 3), isPad: true)
    }

    /// Symbols listed beside the number keypad: what goes with numbers.
    static func numberSymbols(chinese: Bool) -> [String] {
        chinese
            ? ["%", "+", "-", "*", "/", "=", "×", "÷", "#", "¥", "$", "~", "^", "_", "&", "°", "℃"]
            : ["%", "+", "-", "*", "/", "=", "#", "$", "€", "£", "¥", "~", "^", "_", "&", "°"]
    }

    static func symbols(_ c: LayoutContext) -> KeyboardLayout {
        let row1 = c.chinese
            ? ["【", "】", "｛", "｝", "#", "%", "^", "*", "+", "="]
            : ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
        let spanish = c.language == .spanish
        let row2 = spanish ? ["_", "\\", "|", "~", "«", "»", "€", "$", "º", "ª"] : c.chinese
            ? ["_", "—", "\\", "|", "～", "《", "》", "€", "&", "·"]
            : ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]
        let row3 = spanish ? [".", ",", "¿", "?", "¡", "!", "\"", "@"] : c.chinese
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

        var x: CGFloat = 0
        func add(_ m: KeyModel, _ w: CGFloat) {
            keys.append(PlacedKey(model: m, x: x, y: 3, width: w)); x += w
        }
        let back: KeyboardPage = c.symbolsReturn == .symbols ? .numbers : c.symbolsReturn
        let letters = KeyModel(action: .page(.letters), title: c.chinese ? "拼音" : "ABC", role: .function)
        let returns = KeyModel(action: .page(back), title: "返回", role: .function)
        switch c.bottomRow {
        case .numbers:   // 拼音 where 123 was; 返回 where the 符号 that opened this page was
            add(letters, switchSpot.width)
            add(returns, symbolSpot.width)
            if c.needsGlobe {
                add(globe(), 1)
                add(space(c), 10 - x - 2.15)
            } else {
                add(space(c), 10 - x - 1.1 - 2.15)
                add(language(c), 1.1)
            }
        case .symbols:
            add(returns, leftSymbols)
            add(c.needsGlobe ? globe() : language(c), 1.1)
            add(space(c), rightSwitch.x - x)
            add(back == .letters ? KeyModel(action: .page(.numbers), title: "123", role: .function) : letters, rightSwitch.width)
        }
        add(returnKey(c), 10 - x)
        return KeyboardLayout(columns: 10, rows: 4, keys: keys)
    }

    // MARK: 九键

    static func t9(_ c: LayoutContext) -> KeyboardLayout {
        var keys: [PlacedKey] = []
        let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"]
        for i in 0..<9 {
            let digit = String(i + 1)
            let model = i == 0
                ? KeyModel(action: .t9Separator, title: "分词", subtitle: digit, alternate: digit, role: .t9)
                : KeyModel(action: .t9Digit(digit), title: letters[i], subtitle: digit, alternate: digit, role: .t9)
            keys.append(pad(model, i % 3 + 1, i / 3))
        }
        keys.append(pad(backspace(), 4, 0))
        keys.append(pad(KeyModel(action: .reinput, title: "重输", role: .function), 4, 1))
        keys.append(pad(returnKey(c), 4, 2, height: 2))

        // Bottom row, aligned with the columns above; 符号 stays reachable when the globe is shown.
        let numbers = KeyModel(action: .page(.numbers), title: "123", role: .function)
        let left = c.bottomRow == .numbers ? [numbers, symbolsKey] : [symbolsKey, language(c)]
        if c.needsGlobe {
            for (i, (m, w)) in zip([left[0], globe(), left[1]], [1.4, 1.25, padSide + padKey - 2.65]).enumerated() {
                keys.append(PlacedKey(model: m, x: [0, 1.4, 2.65][i], y: 3, width: w))
            }
        } else {
            keys.append(pad(left[0], 0, 3))
            keys.append(pad(left[1], 1, 3))
        }
        keys.append(pad(KeyModel(action: .space, title: "空格", role: .space), 2, 3))
        keys.append(pad(c.bottomRow == .numbers ? language(c) : numbers, 3, 3))
        return KeyboardLayout(columns: 10, rows: 4, keys: keys,
                              sideList: CGRect(x: 0, y: 0, width: padSide, height: 3), isT9: true, isPad: true)
    }
}

/// Return-key titles that follow the text field's `returnKeyType`.
enum ReturnKeyTitle {
    static func title(for type: UIReturnKeyType, language: Language) -> (title: String, accented: Bool) {
        let found = title(for: type, chinese: language == .chinese)
        guard language == .spanish else { return found }
        let words = ["go": "ir", "search": "buscar", "join": "unirse", "next": "siguiente", "route": "ruta", "send": "enviar",
                     "done": "OK", "continue": "continuar", "return": "intro"]
        return (words[found.title] ?? found.title, found.accented)
    }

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
