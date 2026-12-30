import Foundation

// The devices that belong together, and the texts copied on them (docs/SYNC.md). Every device keeps
// both lists and merges what it hears from the others; the order in which it hears them does not
// matter. The same rules as windows/server/Group.h; CoreTests covers them.

/// All times are milliseconds since 1970.
struct Member: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name = ""
    var kind = "phone"          // pc | phone | pad
    var key = ""                // P-256 public key: base64 of 04‖X‖Y
    var a: [String] = []        // addresses where it listens; phones only listen while somebody uses them
    var p: UInt16 = 0
    var sn = ""                 // Bonjour service name
    var joined: Double = 0
    var removed: Double = 0
    var updated: Double = 0     // when it last changed name, kind or address
    var given = ""              // the name a person gave it, on any device; empty: `name`
    var named: Double = 0       // when that was

    var shown: String {
        !given.isEmpty ? given : !name.isEmpty ? name : kind == "pc" ? "电脑" : kind == "pad" ? "平板" : "手机"
    }
    var isActive: Bool { joined > removed }
    var isComputer: Bool { kind == "pc" }

    init(id: String) { self.id = id }

    static func isValidID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 64
            && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        guard Self.isValidID(id) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "id")
        }
        func text(_ key: CodingKeys, _ limit: Int) -> String {
            Self.cut((try? c.decode(String.self, forKey: key)) ?? "", bytes: limit)
        }
        func time(_ key: CodingKeys) -> Double {
            let value = (try? c.decode(Double.self, forKey: key)) ?? 0
            return value.isFinite && value > 0 && value < 1e15 ? value.rounded(.down) : 0
        }
        name = text(.name, 160)
        kind = text(.kind, 8)
        if kind != "phone", kind != "pad" { kind = "pc" }
        key = text(.key, 100)
        if key.utf8.count != 88 || !key.hasSuffix("=") { key = "" }
        a = Array(((try? c.decode([String].self, forKey: .a)) ?? []).filter(LocalNetwork.isIPv4).prefix(8))
        p = (try? c.decode(UInt16.self, forKey: .p)) ?? 0
        sn = text(.sn, 63)
        joined = time(.joined)
        removed = time(.removed)
        updated = time(.updated)
        given = text(.given, 160)
        named = time(.named)
    }

    /// What another member vouches for (`SyncCrypto.introduction`).
    func introduced(_ joined: Double) -> Data { Data("AY-IME intro v1|\(id)|\(key)|\(Int64(joined))".utf8) }

    /// Whoever gave a name last is right, whichever device it was on.
    mutating func mergeName(_ heard: Member) {
        if heard.named > named { (given, named) = (heard.given, heard.named) }
    }

    static func cut(_ s: String, bytes limit: Int) -> String {
        guard s.utf8.count > limit else { return s }
        var out = ""
        var bytes = 0
        for ch in s {
            bytes += ch.utf8.count
            if bytes > limit { break }
            out.append(ch)
        }
        return out
    }

    /// What another device says about this one. A removed device stays out until somebody pairs with it
    /// again: it cannot do that itself, so its word on when it joined does not count.
    @discardableResult
    mutating func merge(_ heard: Member, fromItself: Bool) -> Bool {
        let before = self
        if heard.joined > joined, !(fromItself && joined > 0) {
            joined = heard.joined
            if !heard.key.isEmpty { key = heard.key }
        } else if key.isEmpty {
            key = heard.key
        }
        removed = max(removed, heard.removed)
        if heard.updated > updated {
            (name, kind, a, p, sn, updated) = (heard.name, heard.kind, heard.a, heard.p, heard.sn, heard.updated)
        }
        mergeName(heard)
        return self != before
    }
}

/// Another device, and what this one has done with it.
struct Peer: Codable, Equatable, Sendable, Identifiable {
    var member: Member
    var lastSeen: Double = 0            // seconds since 1970
    var lastDict: Double = 0
    var words: Int?                     // personal words it had at that time
    var account = false                 // signed in to ChatGPT; translates for the others
    var refused = false                 // it says that this device was removed

    var id: String { member.id }
}

struct DeviceGroup: Codable, Equatable, Sendable {
    static let limit = 64

    var me: Member
    /// Also those that were removed: the others have to hear of it.
    var all: [Peer] = []

    var peers: [Peer] { all.filter(\.member.isActive) }
    var isEmpty: Bool { !all.contains { $0.member.isActive } }
    /// What the others are told.
    var members: [Member] { [me] + all.map(\.member).filter { !$0.key.isEmpty || !$0.isActive } }

    subscript(_ id: String) -> Peer? { all.first { $0.id == id } }

    /// The names to show, by id. Of devices with the same name, the one that joined second gets a 2,
    /// and so on; every device comes to the same result.
    var labels: [String: String] {
        let members = ([me] + peers.map(\.member)).sorted { ($0.joined, $0.id) < ($1.joined, $1.id) }
        let used = Set(members.map(\.shown))
        var count: [String: Int] = [:]
        var labels: [String: String] = [:]
        for member in members {
            let name = member.shown
            var n = count[name, default: 0] + 1
            var label = n > 1 ? "\(name) \(n)" : name
            while n > 1, used.contains(label) {
                n += 1
                label = "\(name) \(n)"
            }
            count[name] = n
            labels[member.id] = label
        }
        return labels
    }

    func label(_ id: String) -> String? { labels[id] ?? self[id]?.member.shown }

    /// `name` empty: its own one again.
    mutating func rename(_ id: String, _ name: String, now: Double) {
        func apply(_ member: inout Member) {
            guard member.given != name else { return }
            member.given = name
            member.named = max(now, member.named + 1)
        }
        if id == me.id { apply(&me) } else { change(id) { apply(&$0.member) } }
    }

    mutating func change(_ id: String, _ body: (inout Peer) -> Void) {
        if let i = all.firstIndex(where: { $0.id == id }) { body(&all[i]) }
    }

    /// Takes over what `sender` says; true if that was news.
    @discardableResult
    mutating func hear(_ members: [Member], from sender: String) -> Bool {
        let before = self
        for heard in members {
            if heard.id == me.id {
                me.joined = max(me.joined, heard.joined)
                me.removed = max(me.removed, heard.removed)
                me.mergeName(heard)
            } else if let i = all.firstIndex(where: { $0.id == heard.id }) {
                all[i].member.merge(heard, fromItself: heard.id == sender)
            } else if all.count < Self.limit, !heard.key.isEmpty || !heard.isActive {
                all.append(Peer(member: heard))
            }
        }
        return self != before
    }

    /// Another member vouches for a device that wants to connect: it joined at `joined`.
    mutating func admit(_ member: Member, joined: Double) {
        var member = member
        (member.joined, member.removed) = (joined, 0)
        hear([member], from: "")
    }

    /// Paired with it just now, by QR code.
    mutating func add(_ member: Member, now: Double) {
        var member = member
        let old = self[member.id]?.member
        member.joined = max(now, (old?.removed ?? 0) + 1, member.joined)
        member.removed = 0
        if member.key.isEmpty { member.key = old?.key ?? "" }
        if let old { member.mergeName(old) }
        all.removeAll { $0.id == member.id }
        all.append(Peer(member: member))
    }

    mutating func remove(_ id: String, now: Double) {
        change(id) {
            $0.member.removed = max(now, $0.member.joined + 1)
            $0.account = false
        }
    }
}

// MARK: - copied texts

struct Clip: Codable, Hashable, Sendable, Identifiable {
    var id: String              // from the text, so the same text is the same item everywhere
    var text: String
    var time: Double
    var from: String            // device it was copied on; "" before there was a group
    var shared = true           // may go to other devices
    /// Only known to have been copied after this time: the keyboard looks when it appears.
    var since: Double?
}

struct ClipLog: Codable, Equatable, Sendable {
    static let limit = 40
    static let maxShared = 20
    static let maxBytes = 256 * 1024                // of one text
    static let maxTotal = 2 * 1024 * 1024
    static let maxAge: Double = 24 * 3600 * 1000    // older ones do not go to other devices

    private(set) var items: [Clip] = []             // newest first
    private(set) var hidden: [String: Double] = [:] // deleted here, or too large: not to be sent again
    /// When something was last put on the clipboard of this device.
    private(set) var boardTime: Double = 0
    /// `UIPasteboard.changeCount` when it was last looked at, and when its text was last read.
    /// As the keyboard counts, see ClipStore.
    var boardCount: Int?
    var readCount: Int?
    /// A text that the app sent to the others: when the keyboard finds it, it is no new copy.
    var sentByApp: String?
    var started: Double?                            // when the device was started: the count begins anew
    var looked: Double = 0
    private var handled: Double = 0                 // items up to here were used or waved away
    private var offered: String?
    private var offeredAt: Double = 0

    /// A time for something that happens now: later than everything known, also when a clock is wrong.
    func next(_ now: Double) -> Double { max(now.rounded(.down), (items.first?.time ?? 0) + 1) }

    // MARK: here

    /// Something was copied on this device. `since`: some time after that, if it is not known when.
    mutating func copied(id: String, text: String, by me: String, shared: Bool, since: Double? = nil, now: Double) {
        if let first = items.first, first.id == id, first.time >= boardTime, first.from != me || now - first.time < 2000 {
            boardTime = first.time   // it came from another device, or programs that copy twice
            return
        }
        boardTime = next(now)
        guard text.utf8.count <= Self.maxBytes else { return }
        insert(Clip(id: id, text: text, time: boardTime, from: me, shared: shared, since: since))
    }

    /// A picture or the like: nothing to keep, but not to be replaced by an older text either.
    mutating func boardChanged(now: Double) { boardTime = next(now) }

    mutating func remove(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        hidden[id] = items.remove(at: i).time
    }

    mutating func clear() {
        for item in items { hidden[item.id] = item.time }
        items = []
    }

    /// The group is gone: what came from it goes too, and nothing here is for the next one.
    mutating func leaveGroup(me: String) {
        items.removeAll { $0.from != me && !$0.from.isEmpty }
        for i in items.indices { items[i].shared = false }
        hidden = [:]
        offered = nil
    }

    private mutating func insert(_ clip: Clip) {
        items.removeAll { $0.id == clip.id }
        hidden[clip.id] = nil
        items.insert(clip, at: items.firstIndex { $0.time < clip.time } ?? items.count)
        var total = 0
        for (i, item) in items.enumerated() {
            total += item.text.utf8.count
            if i >= Self.limit || total > Self.maxTotal {
                for item in items[i...] { hidden[item.id] = item.time }
                items.removeSubrange(i...)
                break
            }
        }
        if hidden.count > 120 {
            for (id, _) in hidden.sorted(by: { $0.value > $1.value }).dropFirst(80) { hidden[id] = nil }
        }
    }

    // MARK: the others

    private func toShare(_ now: Double) -> ArraySlice<Clip> {
        items.filter { $0.shared && $0.time > now - Self.maxAge }.prefix(Self.maxShared)
    }

    /// What can be had here.
    func have(now: Double) -> [String: Double] {
        Dictionary(toShare(now).map { ($0.id, $0.time) }) { a, _ in a }
    }

    /// What is known here but not to be had.
    func seen(now: Double) -> [String: Double] {
        let have = have(now: now)
        var out = hidden
        for item in items where have[item.id] == nil { out[item.id] = item.time }
        guard out.count > 40 else { return out }   // the other side reads no more than that
        return Dictionary(uniqueKeysWithValues: out.sorted { $0.value > $1.value }.prefix(40).map { ($0.key, $0.value) })
    }

    /// What a device lacks that knows `known`.
    func news(for known: [String: Double], now: Double) -> [Clip] {
        toShare(now).filter { known[$0.id].map { [time = $0.time] in time > $0 } ?? true }
    }

    /// What a device has that is missing here.
    func wanted(from have: [String: Double]) -> [String] {
        have.filter { id, time in
            if let item = items.first(where: { $0.id == id }) { return time > item.time }
            if let gone = hidden[id], gone >= time { return false }
            return items.count < Self.limit || time > (items.last?.time ?? 0)
        }.map(\.key).sorted()
    }

    /// The texts another device asked for. From now on their time is what it is.
    mutating func give(_ ids: [String], now: Double) -> [Clip] {
        let wanted = Set(ids)
        let out = toShare(now).filter { wanted.contains($0.id) }
        for i in items.indices where wanted.contains(items[i].id) { items[i].since = nil }
        return out
    }

    /// Texts from another device; true if there was something new.
    @discardableResult
    mutating func take(_ clips: [Clip], now: Double) -> Bool {
        let news = clips.filter { clip in
            guard !clip.text.isEmpty, clip.time > 0 else { return false }
            if let item = items.first(where: { $0.id == clip.id }) { return clip.time > item.time }
            return clip.time > hidden[clip.id] ?? 0
        }
        // Copied here some time since the last look, and there since then too. Whoever copies on one
        // device and at once takes up this one wants that text.
        if let i = items.firstIndex(where: { $0.since != nil }), let since = items[i].since,
           let theirs = news.map(\.time).filter({ $0 > since && $0 < items[i].time && now - $0 < 120_000 }).max() {
            var mine = items[i]
            mine.time = theirs - 1
            mine.since = nil
            insert(mine)
        }
        for clip in news {
            if clip.text.utf8.count > Self.maxBytes { hidden[clip.id] = clip.time } else { insert(clip) }
        }
        return !news.isEmpty
    }

    /// The newest text of all, if it is from another device and newer than what the clipboard here has.
    /// The caller puts it there.
    mutating func forBoard(me: String) -> Clip? {
        guard let first = items.first, first.from != me, !first.from.isEmpty, first.time > boardTime else { return nil }
        boardTime = first.time
        return first
    }

    // MARK: offer

    /// A text copied on another device a moment ago, for the candidate bar. It is offered for ten
    /// minutes, unless it is used or waved away.
    mutating func offer(me: String, now: Double) -> Clip? {
        guard let first = items.first, first.from != me, !first.from.isEmpty, first.time > handled else { return nil }
        if offered != first.id {
            guard now - first.time < 3600_000 else { return nil }
            offered = first.id
            offeredAt = now
        }
        return now - offeredAt < 600_000 ? first : nil
    }

    mutating func endOffer() { handled = max(handled, items.first?.time ?? 0) }
}
