import Foundation

/// v and a calculation, a date or a code point (data/rime/lua/ay_modes.lua): the digits and signs of
/// the number page and of the swipes belong to it, they do not end it.
enum ModeKeys {
    private static let plain: [Character: Character] = [
        "×": "*", "÷": "/", "（": "(", "）": ")", "：": ":", "。": ".", "－": "-", "＋": "+", "＝": "=", "％": "%",
    ]

    /// `input` is what the engine holds: it may go on with digits.
    static func isOpen(_ input: String) -> Bool {
        guard input.first == "v" else { return false }
        let rest = input.dropFirst()
        guard let first = rest.first else { return true }
        return !first.isLetter || rest.contains("(") || rest == "u" || (first == "u" && rest.dropFirst().allSatisfy { $0.isHexDigit || $0 == "+" }
            && rest.contains { $0.isNumber || $0 == "+" })
    }

    /// The key for `text` behind `input`; nil: it is ordinary text.
    static func key(for text: String, after input: String) -> Character? {
        guard isOpen(input), text.count == 1, let typed = text.first else { return nil }
        let c = plain[typed] ?? typed
        guard c.isASCII else { return nil }
        let code = input.dropFirst().first == "u" && !input.contains("(")
        if code { return c.isHexDigit || (c == "+" && input == "vu") ? c : nil }
        if input == "v" { return c.isNumber || "-+(.".contains(c) ? c : nil }
        return c.isNumber || "-+*/^%().:=".contains(c) ? c : nil
    }
}
