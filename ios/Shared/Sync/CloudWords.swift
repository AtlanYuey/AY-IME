import Foundation
#if canImport(Compression)
import Compression
#endif

// Personal words as every device keeps them in cloud storage (docs/CLOUD.md). The same rules as in
// windows/server/CloudWords.cpp, with shared cases in tools/cloud.
//
// Every device writes only its own two files and reads those of the others, so nothing in the
// storage is ever overwritten by somebody else: `<id>.all` has all its words, `<id>.new` those
// that changed since. librime merges by the number of uses, in any order and any number of times.

struct CloudRow: Equatable, Sendable {
    var key: String             // "code\tword"
    var commits: Int            // negative: deleted
    var weight = 0.0            // recent use, as of CloudWords.tick

    /// FNV-1a of the bytes. Swift compares strings by what they look like, librime byte by byte.
    var hash: UInt64 { key.utf8.reduce(14695981039346656037) { ($0 ^ UInt64($1)) &* 1099511628211 } }
}

/// What the storage is known to have: hash of the key → uses.
struct CloudKnown: Equatable, Sendable {
    var uses: [UInt64: Int32] = [:]

    var isEmpty: Bool { uses.isEmpty }

    mutating func remember(_ rows: [CloudRow]) {
        uses.reserveCapacity(uses.count + rows.count)
        for row in rows {
            let hash = row.hash
            if let known = uses[hash], !CloudWords.says(row.commits, Int(known)) { continue }
            uses[hash] = Int32(clamping: row.commits)
        }
    }

    var data: Data {
        var out = Data("AYK1".utf8)
        out.reserveCapacity(4 + uses.count * 12)
        for (hash, commits) in uses {
            withUnsafeBytes(of: hash.littleEndian) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: commits.littleEndian) { out.append(contentsOf: $0) }
        }
        return out
    }

    init() {}
    init?(_ data: Data) {
        guard data.count >= 4, data.prefix(4) == Data("AYK1".utf8), (data.count - 4) % 12 == 0 else { return nil }
        uses.reserveCapacity((data.count - 4) / 12)
        data.withUnsafeBytes { bytes in
            for at in stride(from: 4, to: bytes.count, by: 12) {
                uses[UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))] =
                    Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: at + 8, as: Int32.self))
            }
        }
    }
}

struct CloudWords: Equatable, Sendable {
    var tick = 0.0              // librime's clock of that dictionary: words typed so far
    var name = ""               // of the device
    var time = 0.0              // when it was written, ms since 1970
    var rows: [CloudRow] = []

    private static let maxText = 64 << 20
    private static let tab = UInt8(ascii: "\t"), newline = UInt8(ascii: "\n")

    /// Which of two records of a word counts, the same on every device: the one with more uses, and
    /// between equal ones the deletion. Using a deleted word again adds one use, so that wins.
    static func says(_ commits: Int, _ known: Int) -> Bool {
        abs(commits) > abs(known) || (abs(commits) == abs(known) && commits < 0 && known > 0)
    }

    private static func faded(_ weight: Double, from: Double, to: Double) -> Double {
        from < to ? weight * exp((from - to) / 200) : weight        // librime's formula_d
    }

    private static func number(_ bytes: some Collection<UInt8>) -> Double { Double(String(decoding: bytes.prefix(40), as: UTF8.self)) ?? 0 }
    private static func uses(_ value: Double) -> Int { value.isFinite ? Int(min(max(value, -1e9), 1e9)) : 0 }
    private static func isKey(_ key: ArraySlice<UInt8>) -> Bool {
        guard let first = key.firstIndex(of: tab), first > key.startIndex, first < key.endIndex - 1, key.count <= 512 else { return false }
        return !key[(first + 1)...].contains(tab) && !key.contains { $0 < 0x20 && $0 != tab }
    }

    private static func lines(_ text: Data, _ line: (ArraySlice<UInt8>) -> Void) {
        let bytes = [UInt8](text)
        var start = 0
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: newline) ?? bytes.count
            line(bytes[start..<(end > start && bytes[end - 1] == UInt8(ascii: "\r") ? end - 1 : end)])
            start = end + 1
        }
    }

    // MARK: librime's text snapshot (sync/<id>/wanxiang.userdb.txt)

    init() {}

    init?(snapshot: Data) {
        guard snapshot.count <= Self.maxText, snapshot.range(of: Data("#@/db_type\tuserdb".utf8)) != nil else { return nil }
        let mark = Data("#@/tick\t".utf8)
        if let r = snapshot.range(of: mark) { tick = Self.number(snapshot[r.upperBound...].prefix { $0 >= 0x20 }) }
        var found: [CloudRow] = []
        let tick = tick
        Self.lines(snapshot) { line in
            guard line.first != UInt8(ascii: "#"), let end = line.lastIndex(of: Self.tab), Self.isKey(line[..<end]) else { return }
            var row = CloudRow(key: "", commits: 0)
            var written = 0.0
            for part in line[(end + 1)...].split(separator: UInt8(ascii: " ")) where part.count > 2 && part[part.startIndex + 1] == UInt8(ascii: "=") {
                let value = Self.number(part.dropFirst(2))
                switch part.first {
                case UInt8(ascii: "c"): row.commits = Self.uses(value)
                case UInt8(ascii: "d"): row.weight = value
                case UInt8(ascii: "t"): written = value
                default: break
                }
            }
            guard row.commits != 0 else { return }
            row.key = String(decoding: line[..<end], as: UTF8.self)
            row.weight = Self.faded(row.weight, from: written, to: tick)
            found.append(row)
        }
        rows = found
    }

    func snapshot(from user: String) -> Data {
        let time = String(format: "%.0f", tick)
        var out = "# Rime user dictionary\n#@/db_name\twanxiang\n#@/db_type\tuserdb\n#@/rime_version\t1.0\n#@/tick\t\(time)\n#@/user_id\t\(user)\n"
        for row in rows {
            let weight = row.commits > 0 ? max(row.weight, Self.least) : row.weight
            out += "\(row.key)\tc=\(row.commits) d=\(String(format: "%.6g", weight)) t=\(time)\n"
        }
        return Data(out.utf8)
    }

    /// librime (since 1.19) no longer offers a word whose recent use has faded below 1e-200, however
    /// often it was used. 0 is that as well, and `written` leaves small weights out.
    private static let least = 1e-9

    /// The words in our own export that librime does not offer any more, or soon will not, as a
    /// snapshot that brings them back once it is merged. `nil` if there are none.
    static func woken(_ exported: Data) -> Data? {
        guard var words = CloudWords(snapshot: exported) else { return nil }
        words.rows.removeAll { $0.commits < 0 || $0.weight > 1e-100 }
        return words.rows.isEmpty ? nil : words.snapshot(from: "woken")
    }

    // MARK: the content of a file in the storage, before compression and encryption

    func written() -> Data {
        var quoted = ""
        for c in name.unicodeScalars where c.value >= 0x20 { quoted += (c == "\"" || c == "\\" ? "\\" : "") + String(c) }
        var out = String(format: "{\"v\":1,\"tick\":%.0f,\"time\":%.0f,\"name\":\"", tick, time) + quoted + "\"}\n"
        for row in rows {
            out += "\(row.key)\t\(row.commits)"
            if row.weight >= 0.001 { out += String(format: "\t%.3g", row.weight) }
            out += "\n"
        }
        return Data(out.utf8)
    }

    init?(written text: Data) {
        struct Head: Decodable { var v: Int; var tick: Double?; var time: Double?; var name: String? }
        guard text.count <= Self.maxText, let end = text.firstIndex(of: Self.newline),
              let head = try? JSONDecoder().decode(Head.self, from: Data(text[..<end])), head.v == 1,
              (0..<4e9).contains(head.tick ?? 0) else { return nil }
        (tick, time, name) = (head.tick ?? 0, head.time ?? 0, head.name ?? "")
        var found: [CloudRow] = []
        Self.lines(Data(text[(end + 1)...])) { line in
            guard let code = line.firstIndex(of: Self.tab), let word = line[(code + 1)...].firstIndex(of: Self.tab),
                  Self.isKey(line[..<word]) else { return }
            let rest = line[(word + 1)...].split(separator: Self.tab, maxSplits: 1)
            guard let first = rest.first else { return }
            let row = CloudRow(key: String(decoding: line[..<word], as: UTF8.self), commits: Self.uses(Self.number(first)),
                               weight: rest.count > 1 ? Self.number(rest[1]) : 0)
            if row.commits != 0, (0..<1e9).contains(row.weight) { found.append(row) }
        }
        rows = found
    }

    // MARK: what to tell, what to take

    /// Own words the storage does not have like this yet.
    func changed(against known: CloudKnown) -> [CloudRow] {
        rows.compactMap { row in
            guard let there = known.uses[row.hash].map(Int.init) else { return row }
            var row = row
            if row.commits > 0, there == -row.commits {             // used here while it was deleted elsewhere: it stays
                row.commits += 1
            } else if row.commits < 0, there == 1 - row.commits {   // one use behind here; deleting it still has to count
                row.commits -= 1
            } else if !Self.says(row.commits, there) {
                return nil
            }
            return row
        }
    }

    /// Words of another device that are news here, with the uses librime needs to take them over.
    /// Once they are merged: `remember` everything in that file as it was.
    func news(against known: CloudKnown) -> [CloudRow] {
        rows.compactMap { row in
            let there = known.uses[row.hash].map(Int.init)
            if let there, !Self.says(row.commits, there) { return nil }
            var row = row
            // librime only takes over a larger number: a word deleted elsewhere needs one more than it
            // has here. Not again once the deletion is known, or two devices would go on for ever.
            if row.commits < 0, there ?? 1 > 0 { row.commits -= 1 }
            return row
        }
    }

    /// Adds newer rows to those already in the own `.new` file.
    mutating func overlay(_ newer: [CloudRow], tick now: Double) {
        let hashes = Set(newer.map(\.hash))
        let from = tick
        rows = rows.compactMap { row in
            guard !hashes.contains(row.hash) else { return nil }
            var row = row
            row.weight = Self.faded(row.weight, from: from, to: now)
            return row
        } + newer
        rows.sort { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        tick = now
    }

    /// A new `.all`: the own words with what `.new` and `changed` say beyond them.
    func full(with mine: CloudWords, _ changed: [CloudRow]) -> CloudWords {
        let uses = Dictionary(rows.map { ($0.hash, $0.commits) }, uniquingKeysWith: { a, _ in a })
        var out = self
        out.overlay(mine.rows.filter { row in uses[row.hash].map { Self.says(row.commits, $0) } ?? true }, tick: tick)
        out.overlay(changed, tick: tick)
        return out
    }
}

// MARK: - the file

/// Payload before encryption: 1 byte (0 as is, 1 deflated), size (4 bytes, little endian), data.
enum CloudPack {
    static func squeeze(_ text: Data) -> Data {
        let small = deflate(text)
        var out = Data([small == nil ? 0 : 1])
        withUnsafeBytes(of: UInt32(text.count).littleEndian) { out.append(contentsOf: $0) }
        return out + (small ?? text)
    }

    static func unsqueeze(_ payload: Data) -> Data? {
        guard payload.count >= 5 else { return nil }
        let p = Data(payload)
        let size = (0..<4).reduce(0) { $0 | Int(p[1 + $1]) << (8 * $1) }
        guard size <= 64 << 20 else { return nil }
        let body = Data(p.dropFirst(5))
        switch p[0] {
        case 0: return body.count == size ? body : nil
        case 1: return inflate(body, size)
        default: return nil
        }
    }

    private static func deflate(_ data: Data) -> Data? {
        #if canImport(Compression)
        guard data.count > 64 else { return nil }
        var out = Data(count: data.count)
        let n = out.withUnsafeMutableBytes { to in
            data.withUnsafeBytes { from in
                compression_encode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, to.count,
                                          from.bindMemory(to: UInt8.self).baseAddress!, from.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 && n < data.count ? out.prefix(n) : nil
        #else
        return nil
        #endif
    }

    private static func inflate(_ data: Data, _ size: Int) -> Data? {
        #if canImport(Compression)
        guard size > 0 else { return Data() }
        guard !data.isEmpty else { return nil }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { to in
            data.withUnsafeBytes { from in
                compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, to.count,
                                          from.bindMemory(to: UInt8.self).baseAddress!, from.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? out : nil
        #else
        return nil
        #endif
    }
}

/// The sync password: 19 random letters and digits and one that checks them, so that a slip while
/// copying it to another device shows at once. Kept without the dashes.
enum CloudPassword {
    static let length = 20
    private static let letters = [UInt8]("23456789ABCDEFGHJKLMNPQRSTUVWXYZ".utf8)   // no 0 1 I O

    private static func check(_ values: some Sequence<Int>) -> Int {
        values.enumerated().reduce(0) { $0 + (2 * $1.offset + 1) * $1.element } % letters.count
    }

    static func make(_ random: some Sequence<UInt8>) -> String {
        let values = random.prefix(length - 1).map { Int($0) % letters.count }
        return String(decoding: (values + [check(values)]).map { letters[$0] }, as: UTF8.self)
    }

    /// nil if it cannot be one.
    static func clean(_ typed: String) -> String? {
        let bytes = [UInt8](typed.uppercased().utf8).filter { !" -\t\r\n".utf8.contains($0) }
        let values = bytes.compactMap { letters.firstIndex(of: $0) }
        guard bytes.count == length, values.count == length, values.last == check(values.dropLast()) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func shown(_ password: String) -> String {
        stride(from: 0, to: password.count, by: 5).map { String(password.dropFirst($0).prefix(5)) }.joined(separator: "-")
    }
}
