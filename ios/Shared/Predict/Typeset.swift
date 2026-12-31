import Foundation

/// Automatic typesetting: what is written gets the form that Chinese text should have, by what is in
/// front of it. 我有 3 辆汽车 with spaces, …… for 。。。, no space in front of ，. Only what is being typed
/// and the signs right in front of it are touched, never earlier text.
/// `windows/common/Typeset.h` does the same; `shared/typeset/cases.txt` holds the examples for both.
enum Typeset {
    /// Stands for a space that was added, until the text is written (`AddedSpaces.take`). Both marks
    /// are noncharacters of Unicode: no text of the user can hold one.
    static let mark = Character(Unicode.Scalar(0xFDD0 as UInt32)!)
    /// At the beginning of a text: the character in front of the caret is taken back first.
    static let back = Character(Unicode.Scalar(0xFDD1 as UInt32)!)

    enum Kind {
        case key    // the character of one key while typing Chinese
        case word   // from the engine or the bar, or letters that are taken as they are
        case raw    // the character of one key while typing another language: only spaces for it
    }

    /// `text` as it should be written behind `before`. `gap`: false where the user has taken the space away.
    static func fit(_ text: String, after before: String, _ kind: Kind, gap: Bool = true) -> String {
        guard let first = text.first else { return text }
        let line = Array(before.reversed().prefix(60).prefix { !$0.isNewline }.reversed())
        if kind != .raw {
            if text.count == 1, let sign = sign(first, line) { return sign }
            if closing.contains(first), line.last == " ", let front = line.dropLast().last, isLatin(front) || isChinese(front) {
                return String(back) + text
            }
            if kind == .word, let wide = wideComma(Array(text), line) { return wide }
        }
        let inner = kind == .word ? date(text) : text
        return gap && needsGap(line, first, text, kind) ? String(mark) + inner : inner
    }

    /// How many characters are taken back first, and the text that is written then.
    static func settle(_ text: String) -> (backs: Int, text: String) {
        var backs = 0, out = ""
        for c in text {
            if c != back { out.append(c) } else if out.isEmpty { backs += 1 } else { out.removeLast() }
        }
        return (backs, out)
    }

    /// The text without marks, as it stands in the document.
    static func plain(_ text: String) -> String {
        settle(text).text.replacingOccurrences(of: String(mark), with: " ")
    }

    /// The ellipsis has six dots and the dash is two characters long.
    private static func sign(_ c: Character, _ line: [Character]) -> String? {
        func ends(_ s: String) -> Bool { line.suffix(s.count) == Array(s)[...] }
        let twoBack = String(repeating: back, count: 2)
        switch c {
        case "。":
            if ends("……。。") { return twoBack }   // more of the same dots
            return ends("。。") && !ends("。。。") ? twoBack + "……" : nil
        case ".":
            guard ends(".."), let front = line.dropLast(2).last, isChinese(front) || closing.contains(front) else { return nil }
            return twoBack + "……"
        case "…": return ends("……") ? "" : ends("…") ? nil : "……"
        case "—":
            if ends("——") { return "" }
            guard let last = line.last, !isDigit(last), last != "—" else { return line.isEmpty ? "——" : nil }
            return "——"
        case "-":
            guard line.last == "-", let front = line.dropLast().last, isChinese(front) else { return nil }
            return String(back) + "——"
        default: return nil
        }
    }
    private static let closing: Set<Character> = ["，", "。", "！", "？", "；", "：", "、", "）", "》", "」", "』", "】", "”", "’"]

    /// 买了3,然后: behind a number the engine keeps , and : narrow for 1,000 and 12:30. Chinese follows,
    /// so it was a comma of the sentence.
    private static func wideComma(_ text: [Character], _ line: [Character]) -> String? {
        guard let wide = [",": "，", ":": "："][text[0]], text.count > 1, isChinese(text[1]),
              let last = line.last, isDigit(last), line.contains(where: isChinese) else { return nil }
        return wide + String(text.dropFirst())
    }

    private static func needsGap(_ line: [Character], _ first: Character, _ text: String, _ kind: Kind) -> Bool {
        guard let last = line.last else { return false }
        if isChinese(last) {
            guard isLatin(first) else { return false }
            if line.suffix(2) == ["月", "影"] {   // 月影Atlan is a name
                let typed = text.lowercased()
                if typed == "a" || typed.hasPrefix("atlan") { return false }
            }
            // T恤, U盘: the letter is part of a Chinese word.
            let second = text.dropFirst().first
            return !(isLetter(first) && second.map(isChinese) == true)
        }
        if isChinese(first) {
            guard endsLatin(line) else { return false }
            // … also when both halves were typed one after the other.
            if isLetter(last), !(line.dropLast().last.map(isLatin) ?? false) {
                return first != "型" && !oneWord.contains(String(last).uppercased() + String(first))
            }
            return true
        }
        return kind == .word && isDigit(last) && units.contains(text) && isNumber(line)
    }

    private static let oneWord: Set<String> = [
        "A股", "B股", "H股", "N股", "K歌", "K线", "T恤", "T台", "U盘", "X光", "B超", "Q群", "Q币", "Q弹", "Q版",
        "P图", "V领", "C位", "D盘", "C盘", "E盘", "F盘",
    ]
    /// Between a number and its unit stands a space as well, but not before ° ℃ %.
    private static let units: Set<String> = [
        "kg", "g", "mg", "km", "m", "cm", "mm", "nm", "L", "mL", "ml", "km/h", "m/s", "mAh", "mA", "A", "V", "W", "kW", "kWh",
        "KB", "MB", "GB", "TB", "Hz", "kHz", "MHz", "GHz", "Mbps", "Gbps", "dB",
    ]

    /// 2026年12月31日 in one piece gets the spaces it would have if it were typed.
    private static func date(_ text: String) -> String {
        let c = Array(text)
        guard c.indices.dropLast().contains(where: { isDigit(c[$0]) && "年月日号时点分秒".contains(c[$0 + 1]) }) else { return text }
        var out = ""
        for (i, x) in c.enumerated() {
            if i > 0, isDigit(c[i - 1]) && isChinese(x) || isChinese(c[i - 1]) && isDigit(x) { out.append(mark) }
            out.append(x)
        }
        return out
    }

    /// The line ends with a letter or a digit, or with a sign that belongs to them: 50%, 30℃, C++.
    private static func endsLatin(_ line: [Character]) -> Bool {
        guard let end = line.lastIndex(where: { !"%‰°℃℉㎡+#".contains($0) }) else { return false }
        return isLatin(line[end])
    }

    /// The digits at the end are a number and not part of a name such as iPhone15.
    private static func isNumber(_ line: [Character]) -> Bool {
        guard let front = line.last(where: { !isDigit($0) && $0 != "." && $0 != "," }) else { return true }
        return !isLatin(front)
    }

    private static func isDigit(_ c: Character) -> Bool { ("0"..."9").contains(c) }
    private static func isLetter(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x41...0x5a).contains(u) || (0x61...0x7a).contains(u)
            || (0xc0...0x24f).contains(u) && u != 0xd7 && u != 0xf7
    }
    private static func isLatin(_ c: Character) -> Bool { isDigit(c) || isLetter(c) }

    static func isChinese(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x4e00...0x9fff).contains(u) || (0x3400...0x4dbf).contains(u) || u == 0x3007
            || (0xf900...0xfaff).contains(u) || (0x20000...0x3ffff).contains(u)
    }
}

/// The spaces in front of the caret that typesetting added, and the places where the user did not want one.
struct AddedSpaces {
    /// How many characters stand behind each space, up to the next one.
    private var runs: [Int] = []
    private var unwanted: [String] = []

    /// Puts the spaces into `text` and remembers them.
    mutating func take(_ text: String) -> String {
        for (i, part) in text.split(separator: Typeset.mark, omittingEmptySubsequences: false).enumerated() {
            if i > 0 { runs.append(part.count) } else if !runs.isEmpty { runs[runs.count - 1] += part.count }
        }
        if runs.count > 32 { runs.removeFirst(runs.count - 32) }
        return text.replacingOccurrences(of: String(Typeset.mark), with: " ")
    }

    /// One character is deleted. True: it was the only one behind an added space, which goes as well.
    mutating func deleted() -> Bool {
        guard let last = runs.last else { return false }
        guard last <= 1 else { runs[runs.count - 1] -= 1; return false }
        runs.removeLast()
        return last == 1
    }

    /// The caret went elsewhere.
    mutating func forget() { runs = [] }

    /// The user deleted the space behind `line`: none will be added there again.
    mutating func decline(after line: String) {
        let place = String(line.suffix(12))
        guard !unwanted.contains(place) else { return }
        unwanted.append(place)
        if unwanted.count > 16 { unwanted.removeFirst() }
    }

    /// Whether a space may be added behind `line`.
    mutating func wanted(after line: String) -> Bool {
        if line.isEmpty { unwanted = [] }   // a new text
        return !unwanted.contains(String(line.suffix(12)))
    }
}
