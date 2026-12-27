import CryptoKit
import Foundation

struct HotwordManifest: Codable, Sendable {
    var version: String
    var file: String
    var sha256: String
    var size: Int
    var count: Int
}

/// Downloads the daily hot-word dictionary published by the `hotwords` workflow.
/// Nothing is reinstalled: the file lands in the Rime user folder and a quick
/// redeploy picks it up.
enum HotwordUpdater {
    static let manifestURL = URL(string: "https://github.com/AtlanYuey/AY-IME/releases/download/hotwords/manifest.json")!
    static let maxManifestBytes = 64 * 1024
    static let maxDictionaryBytes = 32 * 1024 * 1024

    enum Outcome: Sendable {
        case upToDate(version: String)
        case updated(version: String, count: Int)
    }

    static func isValidFileName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 128 && !name.hasPrefix(".") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    static func fetch(_ url: URL, maxBytes: Int) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        let fetcher = BoundedFetcher(maxBytes: maxBytes)
        return try await fetcher.fetch(request)
    }

    static func update() async throws -> Outcome {
        var state = EngineState.load()
        let manifestData = try await fetch(manifestURL, maxBytes: maxManifestBytes)
        let manifest = try JSONDecoder().decode(HotwordManifest.self, from: manifestData)
        guard isValidFileName(manifest.file),
              manifest.size > 0, manifest.size <= maxDictionaryBytes,
              manifest.sha256.count == 64 else {
            throw NSError(domain: "AYIME", code: 22, userInfo: [NSLocalizedDescriptionKey: "热词清单格式无效，已放弃更新"])
        }
        state.hotwordsCheckedAt = Date().timeIntervalSince1970

        let installed = state.hotwordsVersion
        let fileExists = FileManager.default.fileExists(atPath: DataInstaller.userHotwordsURL.path)
        if !installed.isEmpty,
           AppGroup.compareVersions(manifest.version, installed) != .orderedDescending,
           fileExists || installed == DataInstaller.bundledHotwordsVersion {
            state.save()
            return .upToDate(version: installed)
        }

        let fileURL = manifestURL.deletingLastPathComponent().appendingPathComponent(manifest.file)
        let data = try await fetch(fileURL, maxBytes: maxDictionaryBytes)
        guard data.count == manifest.size else {
            throw NSError(domain: "AYIME", code: 21, userInfo: [NSLocalizedDescriptionKey: "热词文件大小不匹配，已放弃更新"])
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == manifest.sha256.lowercased() else {
            throw NSError(domain: "AYIME", code: 21, userInfo: [NSLocalizedDescriptionKey: "热词文件校验失败，已放弃更新"])
        }
        try FileManager.default.createDirectory(at: AppGroup.rimeUserDir, withIntermediateDirectories: true)
        try data.write(to: DataInstaller.userHotwordsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        state.hotwordsVersion = manifest.version
        state.save()
        return .updated(version: manifest.version, count: manifest.count)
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
