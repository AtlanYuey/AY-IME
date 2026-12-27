import Foundation
import Network

/// Browses for the computer's Bonjour service. Finding it proves that Local
/// Network access is allowed; the first browse also brings up the permission prompt.
final class LocalNetworkProbe: @unchecked Sendable {
    enum Result: Sendable {
        case allowed, denied, unknown
    }

    private static let policyDenied: Int32 = -65570   // kDNSServiceErr_PolicyDenied

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.atlanyuey.ayime.probe")
    private let browser: NWBrowser
    private var continuation: CheckedContinuation<Result, Never>?

    private init() {
        browser = NWBrowser(for: .bonjour(type: "_ayime._tcp", domain: "local."), using: NWParameters())
    }

    static func check(timeout: TimeInterval = 12) async -> Result {
        let probe = LocalNetworkProbe()
        return await probe.run(timeout: timeout)
    }

    private func run(timeout: TimeInterval) async -> Result {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
                lock.lock()
                continuation = cont
                lock.unlock()
                browser.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        // Local Network browsing is authorized; do not stall 15 s if mDNS is filtered on this LAN.
                        self.finish(.allowed)
                    case .waiting(let error):
                        guard case .dns(let code) = error, code == Self.policyDenied else { return }
                        // Denied, or the prompt is still on screen: give the user time to answer.
                        self.queue.asyncAfter(deadline: .now() + 8) { [weak self] in self?.finish(.denied) }
                    case .failed:
                        self.finish(.unknown)
                    default:
                        break
                    }
                }
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    if !results.isEmpty { self?.finish(.allowed) }
                }
                browser.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.unknown) }
            }
        } onCancel: { [weak self] in
            self?.finish(.unknown)
        }
    }

    private func finish(_ result: Result) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        guard let cont else { return }
        browser.stateUpdateHandler = nil
        browser.browseResultsChangedHandler = nil
        browser.cancel()
        cont.resume(returning: result)
    }
}
