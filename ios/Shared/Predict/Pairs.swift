import Foundation

/// Paired symbols: 《 gives 《》 with the caret in between, 》 in front of a 》 steps over it, and
/// deleting in an empty pair takes both halves. The Windows edition (windows/common/Pairs.h) has
/// one key for both quotes and has to guess which one is meant; here every symbol has its own key.
enum Pairs {
    static let table: [(open: Character, close: Character)] = [
        ("“", "”"), ("‘", "’"), ("《", "》"), ("〈", "〉"), ("（", "）"), ("【", "】"),
        ("「", "」"), ("『", "』"), ("〔", "〕"), ("〖", "〗"), ("［", "］"), ("｛", "｝"),
        ("(", ")"), ("[", "]"), ("{", "}"), ("\"", "\""),
    ]

    static func close(of open: Character) -> Character? { table.first { $0.open == open }?.close }
    static func open(of close: Character) -> Character? { table.first { $0.close == close }?.open }

    enum Edit: Equatable {
        case plain            // the symbol alone
        case pair(Character)  // the symbol and this one behind the caret
        case step             // over the closing symbol that is already there
    }

    /// `before` and `after`: the text around the caret; only its own line counts.
    static func plan(_ symbol: Character, before: String, after: String) -> Edit {
        let line = before.reversed().prefix { !$0.isNewline }, rest = after.prefix { !$0.isNewline }
        if let open = open(of: symbol), open != symbol {
            guard rest.first == symbol else { return .plain }
            return balance(line.reversed(), open, symbol) > 0 ? .step : .plain
        }
        guard let close = close(of: symbol) else { return .plain }
        // More closed than opened: only the opening one was missing.
        let closes = max(0, -lowest(Array(rest), symbol, close))
        return closes > max(0, balance(line.reversed(), symbol, close)) ? .plain : .pair(close)
    }

    /// The caret is between the halves of an empty pair.
    static func isEmpty(before: String, after: String) -> Bool {
        guard let open = before.last, let close = after.first else { return false }
        return self.close(of: open) == close
    }

    /// A text such as （） that is typed as a whole, with the caret going into it.
    static func isPair(_ text: String) -> Bool {
        text.count == 2 && close(of: text.first!) == text.last
    }

    /// How many `open` are open at the end of `text`.
    private static func balance(_ text: [Character], _ open: Character, _ close: Character) -> Int {
        var depth = 0
        for c in text {
            if c == open { depth += 1 } else if c == close, depth > 0 { depth -= 1 }
        }
        return depth
    }

    /// The deepest point below zero: how many that were opened earlier `text` closes.
    private static func lowest(_ text: [Character], _ open: Character, _ close: Character) -> Int {
        var depth = 0, low = 0
        for c in text {
            if c == open { depth += 1 } else if c == close { depth -= 1 }
            low = min(low, depth)
        }
        return low
    }
}
