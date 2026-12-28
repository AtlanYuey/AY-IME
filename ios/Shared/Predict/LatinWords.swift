import Foundation

/// Spanish: the words that begin with what was typed, the accents that were left out, and what comes
/// next. Tables made by tools/latin/build_spanish.py. windows/server/Latin.cpp does exactly the same;
/// tools/latin/cases.txt keeps the two together.
struct LatinWords: Sendable {
    struct Offer: Equatable, Sendable {
        var items: [String] = []
        /// Space writes the first item in place of what was typed: only its accents were missing.
        var replaces = false
    }

    private let data: Data
    private let next: NextWords

    init?(words: URL, next: URL) {
        guard let data = try? Data(contentsOf: words, options: .alwaysMapped), !data.isEmpty, let next = NextWords(url: next) else { return nil }
        self.data = data
        self.next = next
    }

    /// This much more common than the word as it was typed: "año" and not "ano".
    private static let clearly = 22
    static let limit = 9

    // MARK: letters

    /// One byte per letter: without capitals, á é í ó ú ü as vowels, ñ as n. nil for anything else.
    static func fold(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        for u in text.unicodeScalars {
            guard let c = plain(u.value) else { return nil }
            out.append(c)
        }
        return out
    }

    private static func plain(_ u: UInt32) -> UInt8? {
        switch u {
        case 0x61...0x7a: return UInt8(u)
        case 0x41...0x5a: return UInt8(u + 32)
        case 0xe1, 0xc1: return 0x61
        case 0xe9, 0xc9: return 0x65
        case 0xed, 0xcd: return 0x69
        case 0xf3, 0xd3: return 0x6f
        case 0xfa, 0xda, 0xfc, 0xdc: return 0x75
        case 0xf1, 0xd1: return 0x6e
        default: return nil
        }
    }

    static func isLetter(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && plain(c.unicodeScalars.first!.value) != nil
    }

    // MARK: the word being typed

    private struct Found {
        var word: String
        var score: Int          // how common, more if it often follows the word before
        var whole: Bool         // as long as what was typed
    }

    /// Suggestions for `typed`, the letters in front of the caret; `line` is the text in front of them.
    func offer(for typed: String, after line: String) -> Offer {
        guard let key = Self.fold(typed), !key.isEmpty else { return Offer() }
        let expected = Self.sentence(line).flatMap(continuations) ?? []
        let low = typed.lowercased()
        var found = beginning(with: key, typed: Array(low.unicodeScalars.map(\.value)), expected: expected)
        let own = found.first { $0.whole && $0.word == low }
        found.removeAll { $0.word == low || $0.score == 0 }
        var items: [String] = []
        var offer = Offer()
        if let best = found.first, best.whole, own == nil || best.score - own!.score >= Self.clearly {
            offer.replaces = true
            items.append(best.word)
            found.removeFirst()
        }
        items.append(typed)
        if own == nil, !offer.replaces, key.count > 2 { items += corrections(of: key).prefix(found.isEmpty ? 5 : 2) }
        for f in found where !items.contains(f.word) { items.append(f.word) }
        var seen = Set<String>()
        for item in items where offer.items.count < Self.limit {
            let shown = item == typed ? typed : Self.shape(item, like: typed)
            if seen.insert(shown).inserted { offer.items.append(shown) }
        }
        if offer.replaces, offer.items.first == typed { offer.replaces = false }
        return offer
    }

    /// Capitals as in `typed`; names keep their own.
    static func shape(_ word: String, like typed: String) -> String {
        guard let first = typed.first, first.isUppercase else { return word }
        if typed.count > 1, typed == typed.uppercased() { return word.uppercased() }
        return capital(word)
    }

    static func capital(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }

    // MARK: what comes next

    /// Words that often follow the end of `line`. Nothing right behind a letter, a comma or a number.
    func follow(_ line: String) -> [String] {
        guard let words = Self.sentence(line), !(line.last.map(Self.isLetter) ?? false) else { return [] }
        let found = Array(continuations(words).prefix(Self.limit))
        return words.isEmpty ? found.map(Self.capital) : found
    }

    /// The last two words of the sentence at the end of `line`, fewer at its beginning; nil if what
    /// comes before cannot be followed.
    private static func sentence(_ line: String) -> [String]? {
        var words: [String] = [], word: [Character] = []
        for c in line.reversed() {
            if isLetter(c) {
                word.append(c)
                continue
            }
            if !word.isEmpty {
                words.append(String(word.reversed()).lowercased())
                word = []
                if words.count == 2 { return words.reversed() }
            }
            if c == " " || c == "\u{a0}" { continue }
            if ".!?¿¡\n…".contains(c) { return words.reversed() }
            // Behind a comma, a number or another script: nothing to go by, but the words behind it count.
            return words.isEmpty ? nil : words.reversed()
        }
        if !word.isEmpty { words.append(String(word.reversed()).lowercased()) }
        return words.reversed()
    }

    private func continuations(_ words: [String]) -> [String] {
        var keys: [String] = []
        switch words.count {
        case 0: keys = ["^"]
        case 1: keys = ["^ " + words[0], words[0]]
        default: keys = [words[0] + " " + words[1], words[1]]
        }
        var found: [String] = []
        for key in keys { for word in next.continuations(of: key) where !found.contains(word) { found.append(word) } }
        return found
    }

    // MARK: the table

    /// All words that begin with `key`, best first. Accents that were typed have to be there.
    private func beginning(with key: [UInt8], typed: [UInt32], expected: [String]) -> [Found] {
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var at = Self.lowerBound(b, key)
            // The best few; the table is in order, so equal ones stay that way.
            var best: [(line: Int, end: Int, score: Int, whole: Bool)] = []
            let keep = 24
            while at < b.count {
                var end = at, letters = 0, fits = true
                while b[end] != 9 {
                    let (value, size) = Self.letter(b, end)
                    if letters < key.count {
                        guard Self.plain(value) == key[letters] else { fits = false; break }
                        // á was typed: not a. An accent that is in the word only may have been left out.
                        if typed[letters] > 0x7f, typed[letters] != Self.lower(value) { fits = false }
                    }
                    letters += 1
                    end += size
                }
                if letters < key.count { break }   // past the last one
                let whole = letters == key.count
                let score = Int(b[end + 1]) - 33 + (whole ? 40 : 0)
                if fits, score > 0 || whole, best.count < keep || score > best[best.count - 1].score || !expected.isEmpty {
                    var total = score
                    if !expected.isEmpty, let rank = expected.firstIndex(of: String(decoding: b[at..<end], as: UTF8.self)) {
                        total += max(4, 30 - rank * 3)
                    }
                    if best.count < keep || total > best[best.count - 1].score {
                        let place = best.firstIndex { $0.score < total } ?? best.count
                        best.insert((at, end, total, whole), at: place)
                        if best.count > keep { best.removeLast() }
                    }
                }
                at = end + 3
            }
            return best.map { found in
                // Words that are never offered still count as words.
                let hidden = b[found.end + 1] == 33
                return Found(word: String(decoding: b[found.line..<found.end], as: UTF8.self),
                             score: hidden ? 0 : found.score, whole: found.whole)
            }
        }
    }

    /// Words one slip away from `key`: a letter too many, missing, wrong or two of them swapped.
    private func corrections(of key: [UInt8]) -> [String] {
        var tried = Set<[UInt8]>([key])
        var found: [(word: String, score: Int)] = []
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            func attempt(_ other: [UInt8], _ bonus: Int) {
                guard tried.insert(other).inserted, let (word, score) = Self.bestWord(b, other), score > 14 else { return }
                found.append((word, score + bonus))
            }
            for i in key.indices {
                if i + 1 < key.count {   // fingers in the wrong order
                    var swapped = key
                    swapped.swapAt(i, i + 1)
                    attempt(swapped, 8)
                }
                for near in Self.neighbours[Int(key[i]) - 97].utf8 {
                    var other = key
                    other[i] = near
                    attempt(other, 6)
                }
                var less = key
                less.remove(at: i)
                attempt(less, i > 0 && key[i] == key[i - 1] ? 8 : 0)
                for c in UInt8(97)...122 {
                    var more = key
                    more.insert(c, at: i + 1)
                    attempt(more, c == key[i] ? 6 : 2)
                }
            }
        }
        return found.enumerated().sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }.map(\.element.word)
    }

    private static let neighbours = ["qwsz", "vghn", "xdfv", "serfcx", "wsdr", "drtgvc", "ftyhbv", "gyujnb", "ujko", "huikmn", "jiolm", "kop",
                                     "njk", "bhjm", "iklp", "ol", "wa", "edft", "awedxz", "rfgy", "yhji", "cfgb", "qase", "zsdc", "tghu", "asx"]

    /// The most common word with exactly these letters.
    private static func bestWord(_ b: UnsafeRawBufferPointer, _ key: [UInt8]) -> (String, Int)? {
        var at = lowerBound(b, key)
        var best: (String, Int)?
        while at < b.count {
            var end = at
            while b[end] != 9 { end += 1 }
            guard compare(b, at, key) == 0 else { break }
            let score = Int(b[end + 1]) - 33
            if score > best?.1 ?? 0 { best = (String(decoding: b[at..<end], as: UTF8.self), score) }
            at = end + 3
        }
        return best
    }

    /// Start of the first line whose word is not before `key`.
    private static func lowerBound(_ b: UnsafeRawBufferPointer, _ key: [UInt8]) -> Int {
        var low = 0, high = b.count
        while low < high {
            var line = (low + high) / 2
            while line > low, b[line - 1] != 10 { line -= 1 }
            if compare(b, line, key) < 0 {
                while b[line] != 10 { line += 1 }
                low = line + 1
            } else {
                high = line
            }
        }
        return low
    }

    private static func compare(_ b: UnsafeRawBufferPointer, _ line: Int, _ key: [UInt8]) -> Int {
        var at = line, i = 0
        while b[at] != 9 {
            guard i < key.count else { return 1 }
            let (value, size) = letter(b, at)
            let c = plain(value) ?? 0xff
            if c != key[i] { return c < key[i] ? -1 : 1 }
            at += size
            i += 1
        }
        return i < key.count ? -1 : 0
    }

    private static func letter(_ b: UnsafeRawBufferPointer, _ at: Int) -> (UInt32, Int) {
        b[at] == 0xc3 ? (UInt32(b[at + 1]) + 0x40, 2) : (UInt32(b[at]), 1)
    }

    private static func lower(_ u: UInt32) -> UInt32 {
        (0x41...0x5a).contains(u) || (0xc0...0xde).contains(u) ? u + 32 : u
    }
}

/// The text in front of the caret while words are typed letter by letter. Apps tell about it late, so
/// the keyboard follows its own edits and listens to the app only when it has been still for a moment.
struct LatinTyping {
    private(set) var line = ""
    private var edited = -Double.infinity
    /// How long the app may still be telling about the time before an edit.
    static let patience = 0.45

    mutating func typed(_ text: String, now: Double) {
        line = String((line + text).suffix(160))
        edited = now
    }

    mutating func deleted(now: Double) {
        if !line.isEmpty { line.removeLast() }
        edited = now
    }

    /// What the app says is in front of the caret.
    mutating func told(_ text: String?, now: Double) {
        guard now - edited > Self.patience else { return }
        line = String((text ?? "").suffix(160))
    }

    /// The caret went elsewhere.
    mutating func reset() { self = LatinTyping() }

    /// The letters right in front of the caret, and the text in front of them.
    var word: String { String(line.reversed().prefix(while: LatinWords.isLetter).reversed()) }
    var front: String { String(line.dropLast(word.count)) }
}
