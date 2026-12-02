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

    enum Outcome: Sendable {
        case upToDate(version: String)
        case updated(version: String, count: Int)
    }

    static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "AYIME", code: 20, userInfo: [NSLocalizedDescriptionKey: "服务器暂时无法访问"])
        }
        return data
    }

    static func update() async throws -> Outcome {
        var state = EngineState.load()
        let manifest = try JSONDecoder().decode(HotwordManifest.self, from: try await fetch(manifestURL))
        state.hotwordsCheckedAt = Date().timeIntervalSince1970

        let installed = state.hotwordsVersion
        let fileExists = FileManager.default.fileExists(atPath: DataInstaller.userHotwordsURL.path)
        if !installed.isEmpty, manifest.version <= installed, fileExists || installed == DataInstaller.bundledHotwordsVersion {
            state.save()
            return .upToDate(version: installed)
        }

        let fileURL = manifestURL.deletingLastPathComponent().appendingPathComponent(manifest.file)
        let data = try await fetch(fileURL)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == manifest.sha256.lowercased() else {
            throw NSError(domain: "AYIME", code: 21, userInfo: [NSLocalizedDescriptionKey: "热词文件校验失败，已放弃更新"])
        }
        try FileManager.default.createDirectory(at: AppGroup.rimeUserDir, withIntermediateDirectories: true)
        try data.write(to: DataInstaller.userHotwordsURL, options: .atomic)
        state.hotwordsVersion = manifest.version
        state.save()
        return .updated(version: manifest.version, count: manifest.count)
    }
}
