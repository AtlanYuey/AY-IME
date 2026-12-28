import Foundation

/// Which letter probably comes next, in pinyin and in English (es_letters.bin: Spanish): the language model behind the touch
/// areas of the keys. Data: `letters.bin`, made by tools/predict/build_predict.py:
/// "AYLM", UInt32 version, UInt32 size of the pinyin table, pinyin table, English table. A table is a
/// UInt32 count and, sorted by code, 30 bytes per context: UInt32 code and 26 bytes of -32·ln p.
struct LetterModel: Sendable {
    enum Language: Sendable { case pinyin, words }

    private let bytes: [UInt8]
    private let tables: [Language: (start: Int, count: Int)]

    init?(data: Data) {
        let b = [UInt8](data)
        guard b.count > 16, b.starts(with: Array("AYLM\u{1}".utf8)) else { return nil }
        let first = 12, second = 12 + Self.word(b, 8)
        guard second + 4 <= b.count else { return nil }
        let pinyin = (first + 4, Self.word(b, first)), words = (second + 4, Self.word(b, second))
        guard pinyin.0 + pinyin.1 * 30 <= second, words.0 + words.1 * 30 <= b.count else { return nil }
        bytes = b
        tables = [.pinyin: pinyin, .words: words]
    }

    private static func word(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
    }

    /// -ln p for a…z after `typed`: the letters of the word or pinyin so far.
    func costs(after typed: String, _ language: Language) -> [Double]? {
        guard let table = tables[language] else { return nil }
        let letters = typed.lowercased().utf8.filter { (97...122).contains($0) }
        var context = ([94] + letters).suffix(3)[...]
        while true {
            let code = context.reduce(0) { $0 * 28 + ($1 == 94 ? 1 : Int($1) - 95) }
            if let at = find(code, in: table) { return (0..<26).map { Double(bytes[at + $0]) / 32 } }
            guard !context.isEmpty else { return nil }
            context = context.dropFirst()
        }
    }

    private func find(_ code: Int, in table: (start: Int, count: Int)) -> Int? {
        var low = 0, high = table.count
        while low < high {
            let middle = (low + high) / 2
            let at = table.start + middle * 30, here = Self.word(bytes, at)
            if here == code { return at + 4 }
            if here < code { low = middle + 1 } else { high = middle }
        }
        return nil
    }
}
