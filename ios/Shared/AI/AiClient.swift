import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AiFailure: LocalizedError, Equatable {
    var message: String
    /// What the service itself said, if anything.
    var detail = ""

    var errorDescription: String? { message }

    static func http(_ status: Int) -> AiFailure {
        let text: String
        switch status {
        case 401: text = "密钥不正确"
        case 402: text = "账户余额不足"
        case 403: text = "没有使用权限"
        case 404: text = "地址或模型不存在"
        case 413: text = "内容太长"
        case 429: text = "请求太频繁，或额度已用完"
        case 500...: text = "服务暂时不可用"
        case 300..<400: text = "地址不正确"
        default: text = "服务返回错误 \(status)"
        }
        return AiFailure(message: text)
    }
}

/// Talks to one service through the OpenAI-compatible chat interface that all of them offer.
enum AiClient {
    static let maxTextBytes = 12_000

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        // The key belongs to one host: a redirect is reported, never followed.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.timeoutIntervalForRequest = 40
        c.timeoutIntervalForResource = 60
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static let lock = NSLock()
    /// Models that refused the fields which turn thinking off.
    nonisolated(unsafe) private static var plain = Set<String>()

    // MARK: translation

    static func translate(_ text: String, with service: AiService, to target: String,
                          catalog: AiCatalog = .shared) async throws -> String {
        guard text.utf8.count <= maxTextBytes else { throw AiFailure(message: "内容太长") }
        if let problem = AiURL.problem(service.url) { throw AiFailure(message: problem) }
        let host = AiURL.host(service.url) ?? ""
        var model = service.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if host == "generativelanguage.googleapis.com", model.hasPrefix("models/") { model.removeFirst(7) }
        guard !model.isEmpty else { throw AiFailure(message: "还没有选择模型") }

        func message(_ role: String, _ content: String) -> JSONValue {
            .object(["role": .string(role), "content": .string(content)])
        }
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array([message("system", catalog.systemPrompt(for: target)), message("user", text)]),
            "stream": .bool(false),
        ]
        if host == "api.anthropic.com" { body["max_tokens"] = .number(4096) }   // required there

        // Current models think before they answer unless told otherwise, which makes a short
        // translation slow and expensive. A model that refuses the switch is asked without it.
        let identity = service.url + "\n" + model
        let light = lock.withLock { plain.contains(identity) } ? [:] : catalog.lightOptions(host: host, model: model)
        body.merge(light) { $1 }

        var request = URLRequest(url: try url(service.url + "/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !service.key.isEmpty { request.setValue("Bearer \(service.key)", forHTTPHeaderField: "Authorization") }

        var retried = false, withdrew = false
        while true {
            request.httpBody = try JSONEncoder().encode(body)
            let (data, response) = try await send(request)
            let status = response.statusCode
            if !light.isEmpty, !withdrew, status == 400 || status == 422 {
                withdrew = true
                for key in light.keys { body[key] = nil }
                continue
            }
            if !retried, status == 429 || (500...504).contains(status) {
                retried = true   // usually momentary
                let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 0.8
                try await Task.sleep(for: .seconds(min(max(wait, 0.3), 3)))
                continue
            }
            guard (200..<300).contains(status) else { throw failure(status, data) }
            if withdrew { _ = lock.withLock { plain.insert(identity) } }
            return try answer(in: data, source: text)
        }
    }

    private static func answer(in data: Data, source: String) throws -> String {
        let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let choice = json?["choices"]?.array?.first else {
            throw AiFailure(message: "看不懂服务的回答", detail: serviceMessage(data))
        }
        var content = ""
        switch choice["message"]?["content"] {
        case .string(let s)?: content = s
        case .array(let parts)?: content = parts.compactMap { $0["text"]?.string }.joined()
        default: break
        }
        content = clean(content, source: source)
        switch choice["finish_reason"]?.string {
        case "content_filter"?: throw AiFailure(message: "服务拒绝翻译这段内容")
        case "length"?: throw AiFailure(message: "译文太长，没有写完")
        default: break
        }
        guard !content.isEmpty else { throw AiFailure(message: "服务没有给出译文") }
        return content
    }

    static func clean(_ answer: String, source: String) -> String {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some reasoning models put their thoughts in front of the answer.
        if text.hasPrefix("<think>") {
            guard let end = text.range(of: "</think>") else { return "" }
            text = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Quotation marks around everything, although the text had none.
        guard let first = text.first, let last = text.last, text.count > 2,
              !["\"", "“", "「"].contains(where: { source.hasPrefix($0) }) else { return text }
        for (open, close) in [("\"", "\""), ("“", "”"), ("「", "」")] as [(Character, Character)]
        where first == open && last == close {
            let inner = text.dropFirst().dropLast()
            if !inner.contains(open) { return inner.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return text
    }

    // MARK: models

    /// What a service offers, without the models that cannot translate text.
    static func models(url base: String, key: String) async throws -> [String] {
        if let problem = AiURL.problem(base) { throw AiFailure(message: problem) }
        let anthropic = AiURL.host(base) == "api.anthropic.com"
        var request = URLRequest(url: try url(base + "/models" + (anthropic ? "?limit=1000" : "")))
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if !key.isEmpty {
            request.setValue(anthropic ? key : "Bearer \(key)", forHTTPHeaderField: anthropic ? "x-api-key" : "Authorization")
        }
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else { throw failure(response.statusCode, data) }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw AiFailure(message: "这个服务没有提供模型列表")
        }
        let list = json.array ?? json["data"]?.array ?? json["models"]?.array ?? []
        let other = ["embed", "rerank", "whisper", "tts", "dall-e", "image", "moderation", "transcribe", "realtime",
                     "audio", "video", "sora", "veo", "imagen", "speech", "-asr", "bge-"]
        var ids = Set<String>()
        for item in list {
            var id = item.string ?? item["id"]?.string ?? item["name"]?.string ?? ""
            if id.hasPrefix("models/") { id.removeFirst(7) }
            let low = id.lowercased()
            if !id.isEmpty, id.count <= 200, !other.contains(where: low.contains) { ids.insert(id) }
        }
        return ids.sorted { $0.lowercased() < $1.lowercased() }
    }

    // MARK: transport

    private static func url(_ text: String) throws -> URL {
        guard let url = URL(string: text) else { throw AiFailure(message: "地址不正确") }
        return url
    }

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AiFailure(message: "地址不正确") }
            return (data, http)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw AiFailure(message: "等待超时")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                throw AiFailure(message: "无法建立安全连接")
            case .notConnectedToInternet: throw AiFailure(message: "没有网络连接")
            default: throw AiFailure(message: "连接不上，请检查网络")
            }
        }
    }

    private static func failure(_ status: Int, _ data: Data) -> AiFailure {
        var f = AiFailure.http(status)
        f.detail = serviceMessage(data)
        return f
    }

    private static func serviceMessage(_ data: Data) -> String {
        guard var json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return "" }
        if let first = json.array?.first { json = first }   // Gemini wraps errors in an array
        let text = json["error"]?.string ?? json["error"]?["message"]?.string
            ?? json["message"]?.string ?? json["error_msg"]?.string ?? json["detail"]?.string ?? ""
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }
}
