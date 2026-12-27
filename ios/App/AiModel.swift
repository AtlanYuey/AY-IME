import Foundation
import Observation

/// AI translation as the app sees it. Every change is stored for the keyboard at once and
/// handed to the paired computer.
@Observable
@MainActor
final class AiModel {
    private(set) var data = AiStore.load()
    private var syncTask: Task<Void, Never>?

    func reload() { data = AiStore.load() }

    func save(_ service: AiService) {
        change {
            $0.save(service)
            if $0.service($0.prefs.service) == nil, !($0.prefs.service == AiData.chatGPT && $0.account) { $0.use(service.id) }
        }
    }
    func remove(_ id: String) { change { $0.remove(id) } }
    func use(_ id: String) { change { $0.use(id) } }
    func setTarget(_ id: String) { change { $0.setTarget(id) } }

    /// The computer is gone or no longer shares AI settings: its account cannot be used.
    func forgetAccount() { data = AiStore.update { $0.account = false } }

    private func change(_ body: (inout AiData) -> Void) {
        data = AiStore.update(body)
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await sync()
        }
    }

    /// Exchanges the settings with the paired computer, if it can be reached.
    func sync() async {
        let settings = AYSettings.load().sync
        guard settings.enabled, settings.ai, SyncStore.load().computer != nil,
              let conn = try? await SyncClient.connect() else { return }
        defer { conn.close() }
        if let info = try? await SyncClient.ping(on: conn) {
            try? await SyncClient.syncAi(on: conn, info: info)
        }
        reload()
    }
}
