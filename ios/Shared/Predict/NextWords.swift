import Foundation

/// Likely continuations of a word, from the dictionaries (`next_words.tsv`, made by
/// tools/predict/build_predict.py): lines of "word<TAB>next next …", sorted by bytes. The file is
/// mapped, not loaded.
struct NextWords: Sendable {
    private let data: Data

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), !data.isEmpty else { return nil }
        self.data = data
    }

    /// What follows `text`, for its longest ending in the table first.
    func after(_ text: String, limit: Int = 12) -> [String] {
        let tail = Array(text.suffix(5))
        var found: [String] = []
        for start in tail.indices {
            for word in continuations(of: String(tail[start...])) where !found.contains(word) {
                found.append(word)
                if found.count == limit { return found }
            }
            // The last character alone says little once a longer ending is known.
            if found.count >= 5 { break }
        }
        return found
    }

    /// The words of the small model, which has read the whole text, and those of the table in one list.
    /// A word that both have goes ahead; the model counts more (measured with tools/sense).
    static func merge(model: [String], table: [String]) -> [String] {
        var worth: [String: Double] = [:]
        var order: [String] = []
        for (list, weight) in [(model, 1.0), (table, 0.7)] {
            for (place, word) in list.enumerated() {
                if worth[word] == nil { order.append(word) }
                worth[word, default: 0] += weight / Double(3 + place)
            }
        }
        return order.enumerated()
            .sorted { (worth[$0.element]!, $1.offset) > (worth[$1.element]!, $0.offset) }
            .map(\.element)
    }

    func continuations(of word: String) -> [String] {
        let key = Array(word.utf8)
        guard !key.isEmpty else { return [] }
        return data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var low = 0, high = b.count
            while low < high {
                var line = (low + high) / 2
                while line > low, b[line - 1] != 10 { line -= 1 }
                var end = line
                while end < b.count, b[end] != 10 { end += 1 }
                switch Self.compare(b, line, end, key) {
                case 0:
                    let text = String(decoding: b[(line + key.count + 1)..<end], as: UTF8.self)
                    return text.split(separator: " ").map(String.init)
                case ..<0: low = end + 1
                default: high = line
                }
            }
            return []
        }
    }

    /// The word of the line against `key`: negative if it comes before.
    private static func compare(_ b: UnsafeRawBufferPointer, _ line: Int, _ end: Int, _ key: [UInt8]) -> Int {
        var i = 0
        while line + i < end, b[line + i] != 9 {
            guard i < key.count else { return 1 }
            if b[line + i] != key[i] { return b[line + i] < key[i] ? -1 : 1 }
            i += 1
        }
        return i < key.count ? -1 : 0
    }
}

/// What the user typed after what, on this device only.
struct WordHistory: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var word: String
        var count: Int
        var time: Double
    }

    private(set) var after: [String: [Entry]] = [:]

    static let maxWords = 1500
    static let maxLength = 8

    static func isWord(_ text: String) -> Bool {
        !text.isEmpty && text.count <= maxLength && text.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    mutating func learn(_ word: String, after previous: String, now: Double) {
        guard Self.isWord(word), Self.isWord(previous) else { return }
        var list = after[previous] ?? []
        if let i = list.firstIndex(where: { $0.word == word }) {
            list[i].count += 1
            list[i].time = now
        } else {
            list.append(Entry(word: word, count: 1, time: now))
        }
        list.sort { ($0.count, $0.time) > ($1.count, $1.time) }
        if list.count > 8 {   // the newest stays, or nothing new would ever get in
            let newest = list.firstIndex { $0.word == word } ?? 0
            list.remove(at: newest == list.count - 1 ? list.count - 2 : list.count - 1)
        }
        after[previous] = list
        if after.count > Self.maxWords {
            let old = after.sorted { ($0.value.map(\.time).max() ?? 0) < ($1.value.map(\.time).max() ?? 0) }
            for (key, _) in old.prefix(Self.maxWords / 10) { after[key] = nil }
        }
    }

    /// Words the user chose at least twice after `previous`; `rest` also gives the others.
    func words(after previous: String, rest: Bool = false) -> [String] {
        (after[previous] ?? []).filter { rest || $0.count > 1 }.map(\.word)
    }
}
