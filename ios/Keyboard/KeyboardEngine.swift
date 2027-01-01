import CRime
import Foundation
import QuartzCore

/// The keyboard on the screen, as the engine sees it.
@MainActor
protocol KeyboardEngineUser: AnyObject {
    func engineStatusChanged()
    /// A word is being typed.
    var isComposing: Bool { get }
    /// Seconds since the last key; a long time when the keyboard is gone.
    var pause: Double { get }
}

/// Owns the Rime session inside the keyboard extension.
///
/// There is one for all keyboards of the process. iOS often makes a new view controller for the next
/// text field and keeps the old one for a while, but librime exists only once: when each had its own
/// engine, one that was already gone and merged its words closed the session of the one in use, which
/// then typed plain letters.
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
    /// True while the engine is closed for a moment: it switches to newly compiled data or merges
    /// dictionaries. Keys typed meanwhile are queued like during loading, but nothing is shown.
    private(set) var isSwitching = false
    private(set) var schema = ""
    /// 繁体输出: the schema's s2t option, applied to every new session.
    private(set) var traditional = false
    private var session: RimeSessionId = 0
    private var loadedStamp: Double = 0
    private var loadingStamp: Double = 0
    private var pendingReload = false
    private var pendingHasAccess = false
    private var loadGeneration = 0
    private let rime = RimeEngine.shared

    static let shared = KeyboardEngine()
    private init() {}

    /// The keyboard on the screen, or the one that was there last.
    private(set) weak var user: (any KeyboardEngineUser)?

    /// `new` appears. What another keyboard left half typed is not its business.
    func serve(_ new: any KeyboardEngineUser) {
        guard user !== new else { return }
        user = new
        clear()
    }

    func serves(_ keyboard: any KeyboardEngineUser) -> Bool { user === keyboard }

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
        if status == .loading { return }

        set(.loading)
        let oldSession = session
        session = 0
        let stamp = state.deployStamp
        let build = state.buildDir
        loadingStamp = stamp
        let traditional = self.traditional
        loadGeneration += 1
        let gen = loadGeneration
        Self.rimeQueue.async { [weak self] in
            let rime = RimeEngine.shared
            if oldSession != 0 { rime.destroySession(oldSession) }
            rime.shutDown()
            rime.setUp(appName: "keyboard")
            rime.onAsk = { KeyboardSense.shared.answer($0) }
            rime.initialize(build: build)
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
        isSwitching = false
        guard s != 0 else { set(.failed); return }
        session = s
        loadedStamp = stamp
        status = .ready
        if schema != loadedSchema { select(schema: schema) }
        user?.engineStatusChanged()
    }

    /// Reloads after the app deployed new data (settings, hot words…).
    func reload(hasAccess: Bool) {
        if status == .ready, !isStale { return }
        if status == .loading {
            if loadingStamp == EngineState.load().deployStamp { return }
            pendingReload = true
            pendingHasAccess = hasAccess
            return
        }
        if status == .ready {
            isSwitching = true
            status = .idle
        }
        start(schema: schema, hasAccess: hasAccess)
    }

    /// Waits for a pause, then lets librime merge the words of the other devices. Keys pressed
    /// meanwhile show only when it has finished, so it never begins between two words.
    func mergeWhenIdle() async -> Bool {
        await Task.detached(priority: .utility) { RimeSyncFiles.wake() }.value
        let end = CACurrentMediaTime() + 90
        while !isReady || user.map({ $0.isComposing || $0.pause <= 8 }) ?? false {
            guard CACurrentMediaTime() < end, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        let merged = RimeSyncFiles.others()
        let ok = await syncUserData()
        // They are in the dictionary now; merging them every time again would only take time.
        if ok { for folder in merged { try? FileManager.default.removeItem(at: folder) } }
        return ok
    }

    /// Merges the dictionary snapshots of the other devices (Rime/sync) and reopens the session.
    private func syncUserData() async -> Bool {
        guard status == .ready else { return false }
        isSwitching = true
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
        finishLoading(session: result.session, stamp: stamp, loadedSchema: schema, generation: gen)
        return result.ok
    }

    private func set(_ s: Status) {
        if s != .loading { isSwitching = false }
        guard s != status else { return }
        status = s
        user?.engineStatusChanged()
    }

    // MARK: session calls (main thread, only when ready)

    func select(schema: String) {
        self.schema = schema
        guard isReady, rime.currentSchema(session) != schema else { return }
        rime.selectSchema(session, schema)
        Self.applyOptions(rime, session, traditional: traditional)
    }

    func setTraditional(_ on: Bool) {
        guard on != traditional else { return }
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

    /// The text that the next word follows on: `text` for the language model (data/rime/lua/ay_context.lua),
    /// the whole `line` for signs behind numbers (ay_symbols.lua) and for the small model.
    func follow(on text: String, line: String) {
        guard isReady else { return }
        KeyboardSense.shared.follow(line)
        rime.setProperty(session, "ay_sense", KeyboardSense.shared.path)
        rime.setProperty(session, "ay_line", line)
        rime.setProperty(session, "ay_before", text)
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
