import CryptoKit
import Foundation

struct WordsManifest: Codable, Sendable {
    struct File: Codable, Sendable {
        var file: String
        var size: Int
        var sha256: String
    }
    var version: String
    var count: Int
    var files: [File]
}

/// Downloads what the `hotwords` workflow published: hot words and the words of games and other topics.
/// Nothing is reinstalled: the files land in the Rime user folder and a quick redeploy picks them up.
enum HotwordUpdater {
    static let baseURL = URL(string: "https://github.com/AtlanYuey/AY-IME/releases/download/hotwords/")!
    static let maxManifestBytes = 64 * 1024
    static let maxFileBytes = 32 * 1024 * 1024

    enum Outcome: Sendable {
        case upToDate(version: String)
        case updated(version: String, count: Int)
    }

    static func fetch(_ url: URL, maxBytes: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        let fetcher = BoundedFetcher(maxBytes: maxBytes)
        return try await fetcher.fetch(request)
    }

    private static func problem(_ code: Int, _ text: String) -> NSError {
        NSError(domain: "AYIME", code: code, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func update() async throws -> Outcome {
        let manifestData = try await fetch(baseURL.appendingPathComponent("words.json"), maxBytes: maxManifestBytes)
        let manifest = try JSONDecoder().decode(WordsManifest.self, from: manifestData)
        let files = manifest.files.filter { DataInstaller.wordFiles.contains($0.file) }   // others: for later versions
        guard files.count == DataInstaller.wordFiles.count,
              files.allSatisfy({ $0.size > 0 && $0.size <= maxFileBytes && $0.sha256.count == 64 }) else {
            throw problem(22, "词库清单格式无效，已放弃更新")
        }
        let checked = Date().timeIntervalSince1970
        var state = EngineState.load()
        let bundled = DataInstaller.bundledWordsVersion
        let installed = AppGroup.compareVersions(state.wordsVersion, bundled) == .orderedAscending ? bundled : state.wordsVersion
        if !installed.isEmpty, AppGroup.compareVersions(manifest.version, installed) != .orderedDescending {
            state.hotwordsCheckedAt = checked
            state.save()
            return .upToDate(version: installed)
        }

        // Only what differs from the file in use: hot words change every day, the rest hardly ever.
        var fresh: [(data: Data, url: URL)] = []
        for item in files {
            let own = AppGroup.rimeUserDir.appendingPathComponent(item.file)
            let used = FileManager.default.fileExists(atPath: own.path) ? own : AppGroup.rimeSharedDir.appendingPathComponent(item.file)
            if let data = try? Data(contentsOf: used), sha256(data) == item.sha256.lowercased() { continue }
            let data = try await fetch(baseURL.appendingPathComponent(item.file), maxBytes: maxFileBytes)
            guard data.count == item.size, sha256(data) == item.sha256.lowercased() else {
                throw problem(21, "词库文件校验失败，已放弃更新")
            }
            fresh.append((data, own))
        }
        try FileManager.default.createDirectory(at: AppGroup.rimeUserDir, withIntermediateDirectories: true)
        for (data, url) in fresh {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        state = EngineState.load()   // may have changed while this was downloading
        state.wordsVersion = manifest.version
        state.hotwordsCheckedAt = checked
        state.save()
        return fresh.isEmpty ? .upToDate(version: manifest.version) : .updated(version: manifest.version, count: manifest.count)
    }
}

/// Downloads a URL while enforcing an upper bound on received bytes so an oversized
/// or streaming response cannot exhaust memory.
private final class BoundedFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var continuation: CheckedContinuation<Data, Error>?
    private var session: URLSession?
    private var rejectedError: Error?

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func fetch(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            continuation = cont
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = request.timeoutInterval
            cfg.timeoutIntervalForResource = 90
            let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            session = s
            lock.unlock()
            s.dataTask(with: request).resume()
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let s = session
        session = nil
        lock.unlock()
        s?.invalidateAndCancel()
        guard let cont else { return }
        switch result {
        case .success(let data): cont.resume(returning: data)
        case .failure(let err): cont.resume(throwing: err)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            lock.lock()
            rejectedError = NSError(domain: "AYIME", code: 20, userInfo: [NSLocalizedDescriptionKey: "服务器暂时无法访问"])
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            lock.lock()
            rejectedError = NSError(domain: "AYIME", code: 23, userInfo: [NSLocalizedDescriptionKey: "热词文件体积超出限制"])
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if buffer.count + data.count > maxBytes {
            rejectedError = NSError(domain: "AYIME", code: 23, userInfo: [NSLocalizedDescriptionKey: "热词文件体积超出限制"])
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let rejected = rejectedError
        let out = buffer
        lock.unlock()
        if let rejected {
            finish(.failure(rejected))
        } else if let error {
            finish(.failure(error))
        } else {
            finish(.success(out))
        }
    }
}
