import Foundation

// The places where words and settings can be kept in the cloud (docs/CLOUD.md): a WebDAV
// server, Google Drive, or iCloud Drive.

/// A code shared with the Windows version: "auth", "forbidden", "offline", "tls", "timeout",
/// "insecure", "url", "path", "quota", "busy", "gone", "api", "server"…
struct CloudProblem: Error, Equatable, Sendable {
    var code: String
    init(_ code: String) { self.code = code }

    /// In words, from anything thrown.
    static func code(of error: any Error) -> String { (error as? CloudProblem)?.code ?? "server" }
}

struct CloudEntry: Equatable, Sendable {
    var name: String
    var tag: String         // another one when the content changes
    var id = ""             // Google

    /// The device that writes it.
    var device: String { String(name.prefix(16)) }

    /// The settings and so on; the others are words.
    var isConfig: Bool { name.hasSuffix(".cfg.ayw") }

    /// "<16 hex digits>.all.ayw", ".new.ayw" or ".cfg.ayw"
    static func isOurs(_ name: String) -> Bool {
        name.utf8.count == 24 && (name.hasSuffix(".all.ayw") || name.hasSuffix(".new.ayw") || name.hasSuffix(".cfg.ayw"))
            && name.utf8.prefix(16).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

protocol CloudDrive: Sendable {
    /// The files of this input method, and nothing else that may be there. Makes the folder if it is missing.
    func list() async throws -> [CloudEntry]
    func get(_ entry: CloudEntry) async throws -> Data
    func put(_ name: String, _ data: Data) async throws
    func remove(_ entry: CloudEntry) async throws
}

extension CloudAccount {
    func open() -> (any CloudDrive)? {
        switch kind {
        case "webdav": return WebDavDrive(self)
        case "gdrive": return GoogleDrive(self)
        case "icloud": return ICloudDrive()
        default: return nil
        }
    }
}

// MARK: - requests

enum CloudHTTP {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.timeoutIntervalForRequest = 25
        c.timeoutIntervalForResource = 90
        return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        // A password belongs to one host: a redirect is reported, never followed.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func send(_ method: String, _ url: String, _ headers: [String: String] = [:], _ body: Data? = nil) async throws -> (status: Int, data: Data) {
        guard let url = URL(string: url) else { throw CloudProblem("url") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw CloudProblem("timeout")
            case .cancelled: throw CancellationError()
            case .appTransportSecurityRequiresSecureConnection: throw CloudProblem("insecure")
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid: throw CloudProblem("tls")
            default: throw CloudProblem("offline")
            }
        }
    }

    static func check(_ status: Int) throws {
        switch status {
        case 200..<300: return
        case 401: throw CloudProblem("auth")
        case 403: throw CloudProblem("forbidden")
        case 404, 410: throw CloudProblem("gone")
        case 408, 423, 429, 502, 503, 504: throw CloudProblem("busy")
        case 507: throw CloudProblem("quota")
        default: throw CloudProblem("server")
        }
    }

    static func form(_ fields: [(String, String)]) -> Data {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.filter { !$0.1.isEmpty }.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }
            .joined(separator: "&").utf8)
    }
}

// MARK: - WebDAV

struct WebDavDrive: CloudDrive {
    private let folder: String, login: String

    init(_ account: CloudAccount) {
        var url = account.url
        while url.hasSuffix("/") { url.removeLast() }
        if !url.lowercased().hasSuffix("/ay-ime") { url += "/AY-IME" }
        folder = url + "/"
        login = "Basic " + Data("\(account.user):\(account.pass)".utf8).base64EncodedString()
    }

    private func send(_ method: String, _ name: String, _ body: Data? = nil, _ headers: [String: String] = [:]) async throws -> (status: Int, data: Data) {
        try await CloudHTTP.send(method, folder + name, headers.merging(["Authorization": login]) { $1 }, body)
    }

    func list() async throws -> [CloudEntry] {
        let ask = Data(("<?xml version=\"1.0\" encoding=\"utf-8\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:getetag/>"
            + "<d:getlastmodified/><d:getcontentlength/></d:prop></d:propfind>").utf8)
        let answer = try await send("PROPFIND", "", ask, ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"])
        if answer.status == 207 { return DavListing.parse(answer.data).filter { CloudEntry.isOurs($0.name) } }
        guard answer.status == 404 || answer.status == 409 else {   // some servers say 409 when a folder is missing
            if (200..<400).contains(answer.status) || answer.status == 405 { throw CloudProblem("path") }
            try CloudHTTP.check(answer.status)
            return []
        }
        let made = try await send("MKCOL", "").status
        guard made != 201, made != 405 else { return [] }
        if made == 404 || made == 409 || (200..<400).contains(made) { throw CloudProblem("path") }
        try CloudHTTP.check(made)
        return []
    }

    func get(_ entry: CloudEntry) async throws -> Data {
        let answer = try await send("GET", entry.name)
        try CloudHTTP.check(answer.status)
        return answer.data
    }

    func put(_ name: String, _ data: Data) async throws {
        let status = try await send("PUT", name, data, ["Content-Type": "application/octet-stream"]).status
        if status == 409 { throw CloudProblem("gone") }
        try CloudHTTP.check(status)
    }

    func remove(_ entry: CloudEntry) async throws { try CloudHTTP.check(try await send("DELETE", entry.name).status) }
}

/// The entries of a PROPFIND answer: last part of the address and tag.
final class DavListing: NSObject, XMLParserDelegate {
    private var entries: [CloudEntry] = [], text = "", name = "", etag = "", modified = "", size = ""

    static func parse(_ xml: Data) -> [CloudEntry] {
        let listing = DavListing(), parser = XMLParser(data: xml)
        parser.shouldProcessNamespaces = true
        parser.delegate = listing
        parser.parse()
        return listing.entries
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if element == "response" { (name, etag, modified, size) = ("", "", "", "") }
        text = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }
    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        switch element {
        case "href" where name.isEmpty:
            let path = value.prefix { $0 != "?" && $0 != "#" }
            let last = path.split(separator: "/").last.map(String.init) ?? ""
            name = last.removingPercentEncoding ?? last
        case "getetag": if !value.isEmpty { etag = value }
        case "getlastmodified": if !value.isEmpty { modified = value }
        case "getcontentlength": if !value.isEmpty { size = value }
        case "response": if !name.isEmpty { entries.append(CloudEntry(name: name, tag: "\(etag)|\(modified)|\(size)")) }
        default: break
        }
    }
}

// MARK: - Google Drive

/// Sees only the files this app made itself.
actor GoogleDrive: CloudDrive {
    static let client = "349900787908-5p079cgkl122eu5vsda8f81vthgvtvb7.apps.googleusercontent.com"
    static let scheme = "com.googleusercontent.apps.349900787908-5p079cgkl122eu5vsda8f81vthgvtvb7"
    static let scope = "https://www.googleapis.com/auth/drive.file"
    private static let api = "https://www.googleapis.com", tokens = "https://oauth2.googleapis.com/token"
    private static let folderType = "application/vnd.google-apps.folder"

    private let account: CloudAccount
    private var access = "", until = Date.distantPast
    private var folder = "", known: [CloudEntry] = []

    init(_ account: CloudAccount) { self.account = account }

    private struct Files: Decodable {
        struct File: Decodable { var id: String; var name: String?; var mimeType: String?; var md5Checksum: String?; var modifiedTime: String? }
        var files: [File]?
        var nextPageToken: String?
    }
    private struct Made: Decodable { var id: String }

    func list() async throws -> [CloudEntry] {
        var (found, folder, page): ([CloudEntry], String, String?) = ([], "", nil)
        repeat {
            let more = page.map { "&pageToken=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" } ?? ""
            let data = try await ask("GET", "/drive/v3/files?spaces=drive&pageSize=200&orderBy=createdTime&q=trashed%3Dfalse"
                + "&fields=nextPageToken,files(id,name,mimeType,md5Checksum,modifiedTime)" + more)
            guard let answer = try? JSONDecoder().decode(Files.self, from: data) else { throw CloudProblem("server") }
            for file in answer.files ?? [] {
                let name = file.name ?? ""
                if file.mimeType == Self.folderType {
                    if name == "AY-IME", folder.isEmpty { folder = file.id }   // the oldest one
                } else if CloudEntry.isOurs(name), !found.contains(where: { $0.name == name }) {
                    found.append(CloudEntry(name: name, tag: (file.md5Checksum ?? "") + (file.modifiedTime ?? ""), id: file.id))
                }
            }
            page = answer.nextPageToken
        } while page != nil
        (self.folder, known) = (folder, found)
        return found
    }

    func get(_ entry: CloudEntry) async throws -> Data { try await ask("GET", "/drive/v3/files/\(entry.id)?alt=media") }
    func remove(_ entry: CloudEntry) async throws { _ = try await ask("DELETE", "/drive/v3/files/\(entry.id)") }

    func put(_ name: String, _ data: Data) async throws {
        if let entry = known.first(where: { $0.name == name }) {
            _ = try await ask("PATCH", "/upload/drive/v3/files/\(entry.id)?uploadType=media", data, "application/octet-stream")
            return
        }
        if folder.isEmpty {
            let made = try await ask("POST", "/drive/v3/files?fields=id", Data("{\"name\":\"AY-IME\",\"mimeType\":\"\(Self.folderType)\"}".utf8), "application/json")
            guard let id = (try? JSONDecoder().decode(Made.self, from: made))?.id else { throw CloudProblem("server") }
            folder = id
        }
        let edge = "ayime-" + UUID().uuidString
        let body = Data(("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"name\":\"\(name)\",\"parents\":[\"\(folder)\"]}\r\n"
            + "--\(edge)\r\nContent-Type: application/octet-stream\r\n\r\n").utf8) + data + Data("\r\n--\(edge)--\r\n".utf8)
        let made = try await ask("POST", "/upload/drive/v3/files?uploadType=multipart&fields=id", body, "multipart/related; boundary=\(edge)")
        if let id = (try? JSONDecoder().decode(Made.self, from: made))?.id { known.append(CloudEntry(name: name, tag: "", id: id)) }
    }

    /// The address of the account, for the settings.
    func email() async throws -> String {
        struct About: Decodable { struct User: Decodable { var emailAddress: String? }; var user: User? }
        return try JSONDecoder().decode(About.self, from: try await ask("GET", "/drive/v3/about?fields=user(emailAddress)")).user?.emailAddress ?? ""
    }

    private func ask(_ method: String, _ path: String, _ body: Data? = nil, _ type: String? = nil) async throws -> Data {
        for attempt in 0... {
            if access.isEmpty || until < Date() { try await renew() }
            var headers = ["Authorization": "Bearer \(access)"]
            headers["Content-Type"] = type
            let answer = try await CloudHTTP.send(method, Self.api + path, headers, body)
            if answer.status == 401, attempt == 0 {
                access = ""
                continue
            }
            if answer.status == 403 || answer.status == 429 { throw CloudProblem(Self.refusal(String(decoding: answer.data, as: UTF8.self))) }
            try CloudHTTP.check(answer.status)
            return answer.data
        }
        throw CloudProblem("auth")
    }

    private static func refusal(_ body: String) -> String {
        if body.contains("storageQuotaExceeded") { return "quota" }
        if body.contains("accessNotConfigured") || body.contains("SERVICE_DISABLED") { return "api" }
        if body.contains("ateLimitExceeded") || body.contains("RESOURCE_EXHAUSTED") { return "busy" }
        return body.contains("insufficientPermissions") ? "auth" : "forbidden"   // the box for Drive was not ticked
    }

    private struct Token: Decodable { var access_token: String?; var expires_in: Double?; var refresh_token: String?; var scope: String? }

    private func renew() async throws {
        // A computer that signed in by itself also passes on what Google asks of its client.
        let answer = try await CloudHTTP.send("POST", Self.tokens, ["Content-Type": "application/x-www-form-urlencoded"],
                                              CloudHTTP.form([("client_id", account.client), ("client_secret", account.secret),
                                                              ("refresh_token", account.refresh), ("grant_type", "refresh_token")]))
        if answer.status == 400 || answer.status == 401 { throw CloudProblem("auth") }   // signed out, or taken back
        try CloudHTTP.check(answer.status)
        guard let token = try? JSONDecoder().decode(Token.self, from: answer.data), let value = token.access_token else { throw CloudProblem("server") }
        access = value
        until = Date(timeIntervalSinceNow: max(60, (token.expires_in ?? 3600) - 60))
    }

    /// Trades the code of a finished sign-in for the lasting token.
    static func signedIn(code: String, verifier: String) async throws -> CloudAccount {
        let answer = try await CloudHTTP.send("POST", tokens, ["Content-Type": "application/x-www-form-urlencoded"],
                                              CloudHTTP.form([("client_id", client), ("code", code), ("code_verifier", verifier),
                                                              ("redirect_uri", scheme + ":/oauth"), ("grant_type", "authorization_code")]))
        guard answer.status == 200, let token = try? JSONDecoder().decode(Token.self, from: answer.data), let refresh = token.refresh_token
        else { throw CloudProblem("auth") }
        guard (token.scope ?? "").contains("drive.file") else { throw CloudProblem("scope") }
        var account = CloudAccount()
        (account.kind, account.client, account.refresh) = ("gdrive", client, refresh)
        account.email = try await GoogleDrive(account).email()
        return account
    }

    static func revoke(_ account: CloudAccount) async {
        _ = try? await CloudHTTP.send("POST", "https://oauth2.googleapis.com/revoke", ["Content-Type": "application/x-www-form-urlencoded"],
                                      CloudHTTP.form([("token", account.refresh)]))
    }
}

// MARK: - iCloud Drive

/// The folder 月影输入法 in the iCloud Drive of the user. The system does the transfers. If it does
/// not let the keyboard in, that works on a copy which the app keeps in step (`ICloudMirror`).
struct ICloudDrive: CloudDrive {
    static let container = "iCloud.com.atlanyuey.ayime"
    static var mirror: URL { AppGroup.cloudDir.appendingPathComponent("iCloud", isDirectory: true) }

    private let root: URL?      // looking for it is slow the first time
    let isMirror: Bool

    init() {
        root = FileManager.default.url(forUbiquityContainerIdentifier: Self.container)
        isMirror = root == nil && Bundle.main.bundlePath.hasSuffix(".appex")
    }

    private func folder() throws -> URL {
        guard let folder = isMirror ? Self.mirror : root?.appendingPathComponent("Documents", isDirectory: true) else { throw CloudProblem("icloud") }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func list() async throws -> [CloudEntry] {
        let folder = try folder()
        guard !isMirror else { return Self.files(in: folder) }
        var found = try await ICloudWatch.shared.entries()
        // Written here a moment ago and not in the index yet.
        found += Self.files(in: folder).filter { file in !found.contains { $0.name == file.name } }
        return found
    }

    static func files(in folder: URL) -> [CloudEntry] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(CloudEntry.isOurs).map { name in
            let about = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return CloudEntry(name: name, tag: tag(about?[.modificationDate] as? Date, about?[.size] as? Int))
        }
    }

    fileprivate static func tag(_ date: Date?, _ size: Int?) -> String { "\(Int(date?.timeIntervalSince1970 ?? 0))-\(size ?? 0)" }

    func get(_ entry: CloudEntry) async throws -> Data {
        let url = try folder().appendingPathComponent(entry.name)
        if !isMirror {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            for tried in 0... {
                var fresh = url
                fresh.removeAllCachedResourceValues()
                if (try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .current { break }
                guard tried < 60 else { throw CloudProblem("busy") }   // on its way; the next round finds it
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        var (data, failure): (Data?, NSError?) = (nil, nil)
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { data = try? Data(contentsOf: $0) }
        guard let data else { throw CloudProblem("busy") }
        return data
    }

    func put(_ name: String, _ data: Data) async throws {
        let url = try folder().appendingPathComponent(name)
        var (written, failure): (Bool, NSError?) = (false, nil)
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failure) {
            written = (try? data.write(to: $0, options: .atomic)) != nil
        }
        guard written else { throw CloudProblem("busy") }
    }

    func remove(_ entry: CloudEntry) async throws {
        let url = try folder().appendingPathComponent(entry.name)
        var (done, failure): (Bool, NSError?) = (false, nil)
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &failure) {
            done = (try? FileManager.default.removeItem(at: $0)) != nil
        }
        guard done else { throw CloudProblem("busy") }
    }
}

/// The app carries the files between iCloud and the copy for the keyboard.
enum ICloudMirror {
    static func sync() async throws {
        let data = CloudStore.load()
        guard let account = data.active.first(where: { $0.kind == "icloud" }), CloudNotes(account).load().viaApp else { return }
        let cloud = ICloudDrive(), folder = ICloudDrive.mirror
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // What was last carried, in either direction.
        let notes = folder.appendingPathComponent("carried.json")
        var carried = (try? Data(contentsOf: notes)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        defer { try? JSONEncoder().encode(carried).write(to: notes, options: .atomic) }
        let there = try await cloud.list(), here = ICloudDrive.files(in: folder)
        for file in here where file.device == data.id && carried[file.name] != file.tag {
            try await cloud.put(file.name, Data(contentsOf: folder.appendingPathComponent(file.name)))
            carried[file.name] = file.tag
        }
        for entry in there {
            let own = entry.device == data.id
            if own ? here.contains(where: { $0.name == entry.name }) : carried[entry.name] == entry.tag { continue }
            guard let content = try? await cloud.get(entry) else { continue }
            try content.write(to: folder.appendingPathComponent(entry.name), options: .atomic)
            carried[entry.name] = own ? ICloudDrive.files(in: folder).first { $0.name == entry.name }?.tag : entry.tag
        }
        for file in here where !there.contains(where: { $0.name == file.name }) && file.device != data.id {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file.name))
            carried[file.name] = nil
        }
    }
}

/// Keeps asking the system what there is in the folder; only that makes it look for news.
@MainActor
private final class ICloudWatch {
    static let shared = ICloudWatch()
    private var query: NSMetadataQuery?

    func entries() async throws -> [CloudEntry] {
        if query == nil {
            let q = NSMetadataQuery()
            q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
            q.predicate = NSPredicate(format: "%K LIKE '*.ayw'", NSMetadataItemFSNameKey)
            q.start()
            query = q
        }
        for _ in 0..<50 where query?.isGathering != false { try? await Task.sleep(for: .milliseconds(200)) }
        guard let query, !query.isGathering else { throw CloudProblem("busy") }
        query.disableUpdates()
        defer { query.enableUpdates() }
        return (0..<query.resultCount).compactMap { i in
            guard let item = query.result(at: i) as? NSMetadataItem, let name = item.value(forAttribute: NSMetadataItemFSNameKey) as? String,
                  CloudEntry.isOurs(name) else { return nil }
            return CloudEntry(name: name, tag: ICloudDrive.tag(item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date,
                                                               (item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.intValue))
        }
    }
}
