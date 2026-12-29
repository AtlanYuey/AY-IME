import Foundation

// The settings that devices share: every single one with the time when somebody changed it, so that
// the last change counts and two devices can change different ones at the same time. docs/SYNC.md;
// the same rules as windows/server/SettingsLog.h. CoreTests covers them.

enum SettingValue: Codable, Equatable, Sendable {
    case flag(Bool), number(Double), text(String), list([String])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .flag(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else { self = .list(try c.decode([String].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .flag(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        }
    }

    /// Numbers are written differently by the two platforms.
    func isSame(_ other: SettingValue) -> Bool {
        if case .number(let a) = self, case .number(let b) = other { return abs(a - b) < 1e-6 }
        return self == other
    }

    func isSameKind(_ other: SettingValue) -> Bool {
        switch (self, other) {
        case (.flag, .flag), (.number, .number), (.text, .text), (.list, .list): true
        default: false
        }
    }

    var isReasonable: Bool {
        switch self {
        case .flag: true
        case .number(let v): v.isFinite
        case .text(let v): v.utf8.count <= 256
        case .list(let v): v.count <= 16 && v.allSatisfy { $0.utf8.count <= 64 }
        }
    }
}

/// settings.json as it is, for looking at every value by its path.
enum SettingTree: Codable, Equatable, Sendable {
    case leaf(SettingValue), node([String: SettingTree])

    init(from decoder: any Decoder) throws {
        if let value = try? SettingValue(from: decoder) { self = .leaf(value) } else { self = .node(try [String: SettingTree](from: decoder)) }
    }

    func encode(to encoder: any Encoder) throws {
        switch self {
        case .leaf(let value): try value.encode(to: encoder)
        case .node(let members): try members.encode(to: encoder)
        }
    }

    /// "input.fuzzy.zh_z" → false
    var leaves: [String: SettingValue] {
        guard case .node(let members) = self else { return [:] }
        var out: [String: SettingValue] = [:]
        for (name, member) in members {
            if case .leaf(let value) = member { out[name] = value }
            for (path, value) in member.leaves { out[name + "." + path] = value }
        }
        return out
    }

    mutating func set(_ path: [Substring], _ value: SettingValue) {
        guard let first = path.first else { self = .leaf(value); return }
        var members: [String: SettingTree] = [:]
        if case .node(let before) = self { members = before }
        var next = members[String(first)] ?? .node([:])
        next.set(Array(path.dropFirst()), value)
        members[String(first)] = next
        self = .node(members)
    }
}

/// What the others are told. A value that this version does not understand is left out.
struct SharedSettings: Codable, Equatable, Sendable {
    var entries: [String: SettingsLog.Entry] = [:]

    init(_ entries: [String: SettingsLog.Entry]) { self.entries = entries }

    private struct Maybe: Decodable {
        var entry: SettingsLog.Entry?
        init(from decoder: any Decoder) throws { entry = try? SettingsLog.Entry(from: decoder) }
    }

    init(from decoder: any Decoder) throws { entries = try [String: Maybe](from: decoder).compactMapValues(\.entry) }
    func encode(to encoder: any Encoder) throws { try entries.encode(to: encoder) }
}

struct SettingsLog: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var v: SettingValue
        var t: Double           // ms; 0: nobody ever touched it
    }

    private(set) var entries: [String: Entry] = [:]
    /// Those that are in the settings of this device as well. The others are for another kind of
    /// device, or for a newer version, and are only passed on.
    private(set) var here: Set<String> = []

    static let limit = 400

    /// The name of a setting among all devices; nil: it is a matter of this device. Fonts are not
    /// the same on a computer and a phone, and a tablet has more room than a phone.
    static func key(_ path: String, kind: String) -> String? {
        let section = path.prefix { $0 != "." }
        guard ["appearance", "input", "keyboard", "hotwords", "windows"].contains(section) else { return nil }
        if path == "appearance.fontFamily" || path == "appearance.fontWeight" { return (kind == "pc" ? "pc:" : "ios:") + path }
        return path == "keyboard.heightScale" || path == "input.defaultLayout" ? kind + ":" + path : path
    }

    static func path(_ key: String, kind: String) -> String? {
        let path = key.firstIndex(of: ":").map { String(key[key.index(after: $0)...]) } ?? key
        return Self.key(path, kind: kind) == key ? path : nil
    }

    static func isKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 64 && key.utf8.allSatisfy {
            (48...58).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 95   // digits : letters . _
        }
    }

    /// Looks at the settings of this device, by key. What is not as it was has been changed by
    /// somebody, at the time `when`.
    mutating func note(_ now: [String: SettingValue], defaults: [String: SettingValue], when: Double) {
        for (key, value) in now {
            if let known = entries[key] {
                guard here.contains(key), !known.v.isSame(value) else { continue }
                entries[key] = Entry(v: value, t: max(when, known.t + 1))
            } else {
                entries[key] = Entry(v: value, t: defaults[key].map(value.isSame) ?? false ? 0 : when)
                here.insert(key)
            }
        }
    }

    /// Takes over what somebody changed later than what is known here; true if there was something.
    @discardableResult
    mutating func merge(_ remote: SharedSettings, now: Double) -> Bool {
        let before = self
        for (key, heard) in remote.entries where Self.isKey(key) && heard.v.isReasonable && heard.t > 0 && heard.t < now + 24 * 3600 * 1000 {
            if let known = entries[key] {
                guard heard.t > known.t else { continue }
                if !known.v.isSame(heard.v) { here.remove(key) }
                entries[key] = heard
            } else if entries.count < Self.limit {
                entries[key] = heard
            }
        }
        return self != before
    }

    /// What has to be written into the settings of this device; `known`: the ones it has.
    func due(_ known: [String: SettingValue]) -> [String: SettingValue] {
        var out: [String: SettingValue] = [:]
        for (key, entry) in entries where !here.contains(key) && entry.t > 0 {
            if let kind = known[key], kind.isSameKind(entry.v) { out[key] = entry.v }
        }
        return out
    }

    /// They were written; `now` is what the settings made of them (a size may be out of range).
    mutating func written(_ keys: some Sequence<String>, now: [String: SettingValue]) {
        for key in keys {
            if let value = now[key] { entries[key]?.v = value }
            here.insert(key)
        }
    }

    var shared: SharedSettings { SharedSettings(entries.filter { $0.value.t > 0 }) }
}
