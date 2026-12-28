import Foundation

// AI translation: the catalog of providers and languages (data/ai/catalog.json, shared with
// the Windows edition), the user's services, and how two devices agree on them (docs/SYNC.md).

/// Any JSON value; the catalog carries request fields that differ from provider to provider.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v):
            if v == v.rounded(), abs(v) < 1e15 { try c.encode(Int64(v)) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }
    var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

struct AiCatalog: Decodable, Sendable {
    struct Light: Decodable, Sendable {
        var host: String
        var model: String
        var body: [String: JSONValue]
    }
    struct Group: Decodable, Identifiable, Sendable {
        var id: String
        var name: String
    }
    struct Language: Decodable, Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var prompt: String
    }
    struct Provider: Decodable, Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var group: String
        var url: String
        var intl: String?
        var search: String?
        var icon: String?
        var noKey: Bool?

        static let custom = Provider(id: "other", name: "自定义", group: "custom", url: "")
    }

    var prompt = "Translate the user's message into {language}. Reply with the translation alone."
    var light: [Light] = []
    var groups: [Group] = []
    var languages: [Language] = [Language(id: "en", name: "英语", prompt: "English")]
    var providers: [Provider] = [.custom]

    static let shared: AiCatalog = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(AiCatalog.self, from: data) else { return AiCatalog() }
        return catalog
    }()

    func provider(_ id: String) -> Provider {
        providers.first { $0.id == id } ?? .custom
    }

    func languageName(_ id: String) -> String {
        languages.first { $0.id == id }?.name ?? id
    }

    func systemPrompt(for target: String) -> String {
        let language = languages.first { $0.id == target }?.prompt ?? target
        return prompt.replacingOccurrences(of: "{language}", with: language)
    }

    /// Fields that keep a thinking model from thinking about a short translation.
    func lightOptions(host: String, model: String) -> [String: JSONValue] {
        let id = (model.split(separator: "/").last.map(String.init) ?? model).lowercased()
        for rule in light where rule.host == host {
            if rule.model.isEmpty || id.range(of: rule.model, options: .regularExpression) != nil { return rule.body }
        }
        return [:]
    }
}

/// One translation service. A removed one stays behind as a marker so that it does not
/// come back from the other device.
struct AiService: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var provider = ""
    var name = ""
    var url = ""
    var model = ""
    var key = ""
    var modified: Double = 0
    var deleted = false

    private enum CodingKeys: String, CodingKey { case id, provider, name, url, model, key, modified, deleted }

    init(id: String) { self.id = id }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        modified = (try? c.decode(Double.self, forKey: .modified)) ?? 0
        deleted = (try? c.decode(Bool.self, forKey: .deleted)) ?? false
        guard !deleted else { return }
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        url = AiURL.base((try? c.decode(String.self, forKey: .url)) ?? "")
        model = (try? c.decode(String.self, forKey: .model)) ?? ""
        key = AiURL.cleanKey((try? c.decode(String.self, forKey: .key)) ?? "")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(modified, forKey: .modified)
        if deleted {
            try c.encode(true, forKey: .deleted)
            return
        }
        try c.encode(provider, forKey: .provider)
        try c.encode(name, forKey: .name)
        try c.encode(url, forKey: .url)
        try c.encode(model, forKey: .model)
        try c.encode(key, forKey: .key)
    }

    var isValid: Bool {
        guard !id.isEmpty, id.utf8.count <= 64 else { return false }
        return deleted || (AiURL.problem(url) == nil && key.utf8.count < 4096 && name.utf8.count < 512 && model.utf8.count < 512)
    }
}

struct AiPrefs: Codable, Equatable, Sendable {
    var service = ""
    var target = "en"
    var modified: Double = 0
}

/// Everything about AI translation that a device keeps.
struct AiData: Codable, Equatable, Sendable {
    static let maxServices = 64
    /// `prefs.service` when the computer translates with its ChatGPT account.
    static let chatGPT = "chatgpt"

    var services: [AiService] = []
    var prefs = AiPrefs()
    /// A computer of the group is signed in to ChatGPT and translates for this device.
    var account = false

    static var now: Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    var visible: [AiService] { services.filter { !$0.deleted } }

    func service(_ id: String) -> AiService? { services.first { $0.id == id && !$0.deleted } }

    /// The service in use: the chosen one, or else the first there is.
    var activeID: String? {
        if prefs.service == Self.chatGPT, account { return Self.chatGPT }
        if service(prefs.service) != nil { return prefs.service }
        return visible.first?.id ?? (account ? Self.chatGPT : nil)
    }

    var activeName: String {
        guard let id = activeID else { return "未设置" }
        return id == Self.chatGPT ? "ChatGPT" : service(id)?.name ?? ""
    }

    // MARK: changes made here

    mutating func save(_ service: AiService) {
        var next = service
        next.deleted = false
        if let i = services.firstIndex(where: { $0.id == service.id }) {
            next.modified = max(Self.now, services[i].modified + 1)
            services[i] = next
        } else {
            next.modified = Self.now
            services.append(next)
        }
    }

    mutating func remove(_ id: String) {
        guard let i = services.firstIndex(where: { $0.id == id }) else { return }
        var marker = AiService(id: id)
        marker.deleted = true
        marker.modified = max(Self.now, services[i].modified + 1)
        services[i] = marker
    }

    mutating func use(_ id: String) {
        prefs.service = id
        prefs.modified = max(Self.now, prefs.modified + 1)
    }

    mutating func setTarget(_ id: String) {
        prefs.target = id
        prefs.modified = max(Self.now, prefs.modified + 1)
    }

    // MARK: the other device

    /// Takes over what is newer on the other device; true if anything changed.
    @discardableResult
    mutating func merge(services remote: [AiService], prefs other: AiPrefs?) -> Bool {
        let before = self
        let latest = Self.now + 24 * 3600 * 1000   // a clock far ahead must not win forever
        for s in remote where s.isValid && s.modified <= latest {
            if let i = services.firstIndex(where: { $0.id == s.id }) {
                if s.modified > services[i].modified { services[i] = s }
            } else if services.count < Self.maxServices {
                services.append(s)
            }
        }
        if let other, other.modified > prefs.modified, other.modified <= latest,
           !other.target.isEmpty, other.target.utf8.count < 32, other.service.utf8.count <= 64 {
            prefs = other
        }
        return self != before
    }

    /// Markers older than a year are no longer needed.
    mutating func forgetOldMarkers() {
        let limit = Self.now - 365 * 24 * 3600 * 1000
        services.removeAll { $0.deleted && $0.modified < limit }
    }
}

/// Rules for service addresses and keys, the same as on Windows.
enum AiURL {
    /// People paste addresses that already point at the chat endpoint.
    static func base(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func dropSlashes() { while s.hasSuffix("/") { s.removeLast() } }
        dropSlashes()
        for tail in ["/chat/completions", "/models"] where s.count > tail.count && s.lowercased().hasSuffix(tail) {
            s.removeLast(tail.count)
        }
        dropSlashes()
        return s
    }

    static func cleanKey(_ text: String) -> String {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.lowercased().hasPrefix("bearer ") else { return key }
        return key.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func host(_ text: String) -> String? {
        guard let c = URLComponents(string: text), let host = c.host?.lowercased(), !host.isEmpty,
              c.user == nil, c.password == nil else { return nil }
        return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// Why an address cannot be used, nil if it can. Without encryption only nearby devices are allowed.
    static func problem(_ text: String) -> String? {
        guard let host = host(text), let c = URLComponents(string: text), c.fragment == nil else { return "地址不正确" }
        switch c.scheme?.lowercased() {
        case "https": return nil
        case "http": return isNearby(host) ? nil : "地址要以 https:// 开头"
        default: return "地址不正确"
        }
    }

    /// The service runs on the computer itself (Ollama, LM Studio…), out of reach from here.
    static func isLoopback(_ text: String) -> Bool {
        guard let host = host(text) else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" { return true }
        return ipv4(host)?[0] == 127
    }

    static func isNearby(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" { return true }
        if [".local", ".localhost", ".lan"].contains(where: { host.hasSuffix($0) && host.count > $0.count }) { return true }
        if host.contains(":") { return ["fd", "fc", "fe80"].contains { host.hasPrefix($0) } }
        guard let p = ipv4(host) else { return false }
        return p[0] == 127 || p[0] == 10 || (p[0] == 192 && p[1] == 168)
            || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }

    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap { UInt8($0) }.map(Int.init)
        return numbers.count == 4 ? numbers : nil
    }
}
