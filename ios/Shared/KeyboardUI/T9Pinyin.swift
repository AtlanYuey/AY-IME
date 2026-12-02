import Foundation

/// 九键 helpers: maps syllables to digit codes and offers the syllables that
/// match the digits typed so far, for the list on the left of the keypad.
enum T9Pinyin {
    static func digit(for letter: Character) -> Character? {
        switch letter {
        case "a", "b", "c": return "2"
        case "d", "e", "f": return "3"
        case "g", "h", "i": return "4"
        case "j", "k", "l": return "5"
        case "m", "n", "o": return "6"
        case "p", "q", "r", "s": return "7"
        case "t", "u", "v": return "8"
        case "w", "x", "y", "z": return "9"
        default: return nil
        }
    }

    private static let digitRange: ClosedRange<Character> = "2"..."9"

    static let letters: [Character: String] = [
        "2": "abc", "3": "def", "4": "ghi", "5": "jkl",
        "6": "mno", "7": "pqrs", "8": "tuv", "9": "wxyz",
    ]

    static func code(for syllable: String) -> String {
        String(syllable.compactMap { digit(for: $0) })
    }

    /// Syllables grouped by digit code, built once.
    private static let byCode: [String: [String]] = {
        var map: [String: [String]] = [:]
        for s in PinyinSyllables.all {
            map[code(for: s), default: []].append(s)
        }
        return map
    }()

    private static let maxCodeLength = PinyinSyllables.all.map(\.count).max() ?? 6

    /// The first run of 2…9 digits in the raw input: the part still waiting for a spelling.
    static func firstDigitRun(in input: String) -> Range<String.Index>? {
        guard let start = input.firstIndex(where: { digitRange.contains($0) }) else { return nil }
        var end = start
        while end < input.endIndex, digitRange.contains(input[end]) {
            end = input.index(after: end)
        }
        return start..<end
    }

    /// Syllables whose code is a prefix of `digits`, longest first, then single letters.
    static func choices(forDigits digits: String) -> [String] {
        guard let first = digits.first else { return [] }
        var result: [String] = []
        let limit = min(digits.count, maxCodeLength)
        if limit > 0 {
            for length in stride(from: limit, through: 1, by: -1) {
                let prefix = String(digits.prefix(length))
                if let list = byCode[prefix] { result += list }
            }
        }
        for ch in letters[first] ?? "" where !result.contains(String(ch)) {
            result.append(String(ch))
        }
        return result
    }

    static func choices(forInput input: String) -> [String] {
        guard let run = firstDigitRun(in: input) else { return [] }
        return choices(forDigits: String(input[run]))
    }

    /// Replaces the digits that spell `syllable` with the letters themselves.
    /// A separator keeps the choice apart from letters that come before it.
    static func apply(_ syllable: String, to input: String) -> String? {
        guard let run = firstDigitRun(in: input) else { return nil }
        let needed = code(for: syllable).count
        let digits = input[run]
        guard needed > 0, digits.count >= needed else { return nil }
        let replaceEnd = input.index(run.lowerBound, offsetBy: needed)
        var prefix = String(input[..<run.lowerBound])
        if let last = prefix.last, last.isLetter { prefix.append("'") }
        return prefix + syllable + String(input[replaceEnd...])
    }

    /// Punctuation shown in the side list while nothing is being typed.
    static let idlePunctuation = ["，", "。", "？", "！", "、", "：", "；", "…", "～", "@"]
}
