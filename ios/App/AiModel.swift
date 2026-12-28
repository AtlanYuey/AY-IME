import Foundation
import Observation

/// AI translation as the app sees it. Every change is stored for the keyboard at once and
/// handed to the other devices.
@Observable
@MainActor
final class AiModel {
    private(set) var data = AiStore.load()
    private var pushTask: Task<Void, Never>?
    /// Changed here: the other devices should know.
    var onChange: (() -> Void)?

    func reload() {
        let latest = AiStore.load()
        if latest != data { data = latest }
    }

    func save(_ service: AiService) {
        change {
            $0.save(service)
            if $0.service($0.prefs.service) == nil, !($0.prefs.service == AiData.chatGPT && $0.account) { $0.use(service.id) }
        }
    }
    func remove(_ id: String) { change { $0.remove(id) } }
    func use(_ id: String) { change { $0.use(id) } }
    func setTarget(_ id: String) { change { $0.setTarget(id) } }

    /// The computers are gone or no longer share AI settings: their account cannot be used.
    func forgetAccount() { data = AiStore.update { $0.account = false } }

    private func change(_ body: (inout AiData) -> Void) {
        data = AiStore.update(body)
        pushTask?.cancel()
        pushTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            onChange?()
        }
    }
}
