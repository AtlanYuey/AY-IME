import CRime
import Foundation

/// Owns the Rime session inside the keyboard extension.
///
/// Loading (initialise + open session + load the schema) happens on a
/// background queue so the keyboard appears instantly; once ready, every call
/// is made on the main thread. The two never overlap, so librime is only ever
/// used from one thread at a time.
@MainActor
final class KeyboardEngine {
    enum Status: Equatable {
        case idle, loading, ready, notDeployed, noAccess, failed
    }

    /// Dedicated serial queue shared across keyboard instances so overlapping
    /// view controllers never invoke librime init/shutdown concurrently.
    private static let rimeQueue = DispatchQueue(label: "com.atlanyuey.ayime.rime", qos: .userInitiated)

    private(set) var status: Status = .idle
    /// True while a dictionary merge runs; keys typed meanwhile are queued like during loading.
    private(set) var isSyncing = false
    private(set) var schema = ""
    /// 繁体输出: the schema's s2t option, applied to every new session.
    private(set) var traditional = false
    private var session: RimeSessionId = 0
    private var loadedStamp: Double = 0
    private var loadingStamp: Double = 0
    /// librime is closed because the app is deploying: `.loading` is shown, but nothing loads yet.
    private var isSuspended = false
    private var resumeTask: Task<Void, Never>?
    private var pendingReload = false
    private var pendingHasAccess = false
    private var loadGeneration = 0
    private let rime = RimeEngine.shared

    var onStatusChange: (() -> Void)?

    var isReady: Bool { status == .ready && session != 0 }

    /// True when the app has deployed newer data than the keyboard has loaded.
    var isStale: Bool {
        status == .ready && EngineState.load().deployStamp != loadedStamp
    }

    func start(schema: String, hasAccess: Bool) {
        guard hasAccess else { set(.noAccess); return }
        let state = EngineState.load()
        guard state.deployStamp > 0 else { set(.notDeployed); return }

        if status == .ready, loadedStamp == state.deployStamp {
            select(schema: schema)
            return
        }
        self.schema = schema
        if status == .loading, !isSuspended { return }
        if AppGroup.isDeploying {
            suspend(hasAccess: hasAccess)
            return
        }

        isSuspended = false
        set(.loading)
        let oldSession = session
        session = 0
        let stamp = state.deployStamp
        loadingStamp = stamp
        let traditional = self.traditional
        loadGeneration += 1
        let gen = loadGeneration
        Self.rimeQueue.async { [weak self] in
            let rime = RimeEngine.shared
            if oldSession != 0 { rime.destroySession(oldSession) }
            rime.shutDown()
            rime.setUp(appName: "keyboard")
            rime.initialize()
            let s = rime.createSession()
            if s != 0 {
                rime.selectSchema(s, schema)
                Self.applyOptions(rime, s, traditional: traditional)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else {
                        if s != 0 {
                            Self.rimeQueue.async { RimeEngine.shared.destroySession(s) }
                        }
                        return
                    }
                    self.finishLoading(session: s, stamp: stamp, loadedSchema: schema, generation: gen)
                }
            }
        }
    }

    private func finishLoading(session s: RimeSessionId, stamp: Double, loadedSchema: String, generation: Int) {
        guard generation == loadGeneration else {
            if s != 0 {
                Self.rimeQueue.async { RimeEngine.shared.destroySession(s) }
            }
            return
        }
        if pendingReload {
            let access = pendingHasAccess
            pendingReload = false
            session = s
            status = .idle
            start(schema: schema, hasAccess: access)
            return
        }
        guard s != 0 else { set(.failed); return }
        session = s
        loadedStamp = stamp
        status = .ready
        if schema != loadedSchema { select(schema: schema) }
        onStatusChange?()
    }

    /// Releases librime's userdb lock when the main app is about to deploy.
    func suspendForDeploy(hasAccess: Bool) {
        // A frozen keyboard gets this late, when the deployment is long over: keep going then.
        guard AppGroup.isDeploying else { return }
        switch status {
        case .ready, .loading, .failed: suspend(hasAccess: hasAccess)
        case .idle, .notDeployed, .noAccess: break
        }
    }

    /// Closes librime and loads again once the app is done, whether or not its
    /// `deployed` notification arrives (the deployment may fail or the app be stopped).
    private func suspend(hasAccess: Bool) {
        guard !isSuspended else { return }
        isSuspended = true
        loadGeneration += 1
        let oldSession = session
        session = 0
        pendingReload = false
        set(.loading)
        Self.rimeQueue.async {
            let rime = RimeEngine.shared
            if oldSession != 0 { rime.destroySession(oldSession) }
            rime.shutDown()
        }
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            while AppGroup.isDeploying {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            guard let self, self.isSuspended else { return }
            self.isSuspended = false
            self.status = .idle
            self.start(schema: self.schema, hasAccess: hasAccess)   // waits again if another deployment began
        }
    }

    /// Reloads after the app deployed new data (settings, hot words…).
    func reload(hasAccess: Bool) {
        if status == .ready, !isStale { return }
        if status == .loading, !isSuspended {
            if loadingStamp == EngineState.load().deployStamp { return }
            pendingReload = true
            pendingHasAccess = hasAccess
            return
        }
        if status == .ready { status = .idle }
        start(schema: schema, hasAccess: hasAccess)
    }

    /// Merges the computer's dictionary snapshots (Rime/sync) and reopens the session.
    /// Call only while nothing is being composed.
    func syncUserData() async -> Bool {
        guard status == .ready else { return false }
        isSyncing = true
        status = .loading
        let oldSession = session
        session = 0
        let schema = self.schema
        let stamp = loadedStamp
        loadingStamp = stamp
        let traditional = self.traditional
        loadGeneration += 1
        let gen = loadGeneration
        let result: (ok: Bool, session: RimeSessionId) = await withCheckedContinuation { cont in
            Self.rimeQueue.async {
                let rime = RimeEngine.shared
                if oldSession != 0 { rime.destroySession(oldSession) }
                let ok = rime.syncUserData()
                let s = rime.createSession()
                if s != 0 {
                    rime.selectSchema(s, schema)
                    Self.applyOptions(rime, s, traditional: traditional)
                }
                cont.resume(returning: (ok, s))
            }
        }
        isSyncing = false
        finishLoading(session: result.session, stamp: stamp, loadedSchema: schema, generation: gen)
        return result.ok
    }

    private func set(_ s: Status) {
        guard s != status else { return }
        status = s
        onStatusChange?()
    }

    // MARK: session calls (main thread, only when ready)

    func select(schema: String) {
        self.schema = schema
        guard isReady, rime.currentSchema(session) != schema else { return }
        rime.selectSchema(session, schema)
        Self.applyOptions(rime, session, traditional: traditional)
    }

    func setTraditional(_ on: Bool) {
        traditional = on
        guard isReady else { return }
        Self.applyOptions(rime, session, traditional: on)
    }

    /// Options every session starts with. 万象 groups s2s / s2t / s2hk / s2tw; only s2t is used here.
    nonisolated private static func applyOptions(_ rime: RimeEngine, _ s: RimeSessionId, traditional: Bool) {
        rime.setOption(s, "ascii_mode", false)
        rime.setOption(s, "s2s", !traditional)
        rime.setOption(s, "s2t", traditional)
        rime.setOption(s, "s2hk", false)
        rime.setOption(s, "s2tw", false)
    }

    @discardableResult
    func process(_ keycode: Int32, mask: Int32 = 0) -> Bool {
        guard isReady else { return false }
        return rime.processKey(session, keycode: keycode, mask: mask)
    }

    func takeCommit() -> String? {
        guard isReady else { return nil }
        return rime.commitText(session)
    }

    func selectCandidate(_ index: Int) {
        guard isReady else { return }
        rime.selectCandidate(session, index: index)
    }

    @discardableResult
    func deleteCandidate(_ index: Int) -> Bool {
        guard isReady else { return false }
        return rime.deleteCandidate(session, index: index)
    }

    func clear() {
        guard isReady else { return }
        rime.clearComposition(session)
    }

    func setInput(_ text: String) {
        guard isReady else { return }
        rime.setInput(session, text)
    }

    func snapshot(limit: Int = 40) -> RimeSnapshot {
        guard isReady else { return RimeSnapshot() }
        return rime.snapshot(session, limit: limit)
    }

    func loadMoreCandidates(from offset: Int, limit: Int = 60) -> (items: [RimeCandidateItem], hasMore: Bool) {
        guard isReady else { return ([], false) }
        return rime.candidates(session, from: offset, limit: limit)
    }
}
