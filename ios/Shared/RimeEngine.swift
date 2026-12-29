import CRime
import Foundation

/// A candidate shown in the candidate bar.
struct RimeCandidateItem: Hashable, Sendable {
    let index: Int      // global index in the candidate list
    let text: String
    let comment: String
}

/// Snapshot of the current composition.
struct RimeSnapshot: Equatable, Sendable {
    var preedit = ""
    var caret = 0               // in `preedit`, UTF-16
    var input = ""
    var candidates: [RimeCandidateItem] = []
    var highlighted = 0
    var hasMoreCandidates = false
    var isComposing: Bool { !input.isEmpty }
    var asciiMode = false
}

/// Thin Swift wrapper around the librime C API.
///
/// librime keeps global state, so there is one engine per process and every
/// call must happen on the thread that owns it (main thread in the keyboard,
/// a background queue in the app while deploying).
final class RimeEngine: @unchecked Sendable {
    static let shared = RimeEngine()

    private let api: UnsafeMutablePointer<RimeApi>
    private var cStrings: [String: UnsafeMutablePointer<CChar>] = [:]
    private var appName = "app"
    private(set) var isSetUp = false
    private(set) var isInitialized = false
    /// The engine asks which word goes on from the text in front (data/rime/lua/ay_rank.lua). Called
    /// from inside the engine: nothing may be told to it here.
    var onAsk: ((UnsafePointer<CChar>) -> Void)?

    private init() {
        api = rime_get_api()
    }

    deinit { cStrings.values.forEach { free($0) } }

    private func keep(_ s: String) -> UnsafePointer<CChar> {
        if let known = cStrings[s] { return UnsafePointer(known) }
        let p = strdup(s)!
        cStrings[s] = p
        return UnsafePointer(p)
    }

    private func makeTraits(build: URL, logLevel: Int32 = 2) -> RimeTraits {
        var traits = RimeTraits()
        traits.data_size = Int32(MemoryLayout<RimeTraits>.size - MemoryLayout<Int32>.size)
        traits.shared_data_dir = keep(AppGroup.rimeSharedDir.path)
        traits.user_data_dir = keep(AppGroup.rimeUserDir.path)
        traits.prebuilt_data_dir = keep(AppGroup.rimeSharedDir.appendingPathComponent("build").path)
        traits.staging_dir = keep(build.path)
        traits.log_dir = keep(AppGroup.logsDir.path)
        traits.distribution_name = keep("AY-IME")
        traits.distribution_code_name = keep("ayime")
        traits.distribution_version = keep(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        traits.app_name = keep("rime.ayime.\(appName)")
        traits.min_log_level = logLevel
        return traits
    }

    /// Prepares librime. Safe to call more than once.
    func setUp(appName: String) {
        guard !isSetUp else { return }
        AppGroup.ensureDirectories()
        self.appName = appName
        var traits = makeTraits(build: EngineState.load().buildDir)
        api.pointee.setup!(&traits)
        isSetUp = true
    }

    /// Opens the compiled data in `build` (keyboard). Nothing is compiled here.
    func initialize(build: URL) {
        guard isSetUp, !isInitialized else { return }
        var traits = makeTraits(build: build)
        if onAsk != nil {
            api.pointee.set_notification_handler!({ _, _, type, value in
                guard let type, let value, strcmp(type, "property") == 0, strncmp(value, "ay_ask=", 7) == 0 else { return }
                RimeEngine.shared.onAsk?(value + 7)
            }, nil)
        }
        api.pointee.initialize!(&traits)
        // Dictionary sync runs as deployer tasks, which come with these modules.
        api.pointee.deployer_initialize!(&traits)
        isInitialized = true
    }

    /// Compiles schemes and dictionaries into `build` (app only). Blocks until done. The keyboard
    /// goes on with another folder meanwhile, and no user dictionary is opened here.
    @discardableResult
    func compile(into build: URL) -> Bool {
        guard isSetUp, !isInitialized else { return false }
        var traits = makeTraits(build: build)
        api.pointee.deployer_initialize!(&traits)
        _ = api.pointee.run_task!("installation_update")
        let ok = api.pointee.run_task!("workspace_update") != 0
        api.pointee.finalize!()
        return ok
    }

    /// Merges the snapshots in `<user>/sync`, exports our own (`RimeSyncFiles`),
    /// and closes every session. Blocks until done.
    func syncUserData() -> Bool {
        guard isInitialized else { return false }
        RimeSyncFiles.beforeMerge()
        // sync_user_data would copy all the configuration files as well.
        api.pointee.cleanup_all_sessions!()
        // Reads the id of this installation, which names the folder of the export: without it the own
        // words would land in `sync/unknown`, where nobody looks for them.
        _ = api.pointee.run_task!("installation_update")
        let ok = api.pointee.run_task!("user_dict_sync") != 0
        RimeSyncFiles.afterMerge()
        return ok
    }

    func shutDown() {
        guard isInitialized else { return }
        api.pointee.finalize!()
        isInitialized = false
    }

    // MARK: sessions

    func createSession() -> RimeSessionId {
        api.pointee.create_session!()
    }

    func destroySession(_ session: RimeSessionId) {
        _ = api.pointee.destroy_session!(session)
    }

    func sessionExists(_ session: RimeSessionId) -> Bool {
        session != 0 && api.pointee.find_session!(session) != 0
    }

    func selectSchema(_ session: RimeSessionId, _ schemaId: String) {
        _ = schemaId.withCString { api.pointee.select_schema!(session, $0) }
    }

    func currentSchema(_ session: RimeSessionId) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        guard api.pointee.get_current_schema!(session, &buffer, buffer.count) != 0 else { return "" }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    @discardableResult
    func processKey(_ session: RimeSessionId, keycode: Int32, mask: Int32 = 0) -> Bool {
        api.pointee.process_key!(session, keycode, mask) != 0
    }

    func commitText(_ session: RimeSessionId) -> String? {
        var commit = RimeCommit()
        commit.data_size = Int32(MemoryLayout<RimeCommit>.size - MemoryLayout<Int32>.size)
        guard api.pointee.get_commit!(session, &commit) != 0 else { return nil }
        defer { _ = api.pointee.free_commit!(&commit) }
        guard let text = commit.text else { return nil }
        return String(cString: text)
    }

    func clearComposition(_ session: RimeSessionId) {
        api.pointee.clear_composition!(session)
    }

    func input(_ session: RimeSessionId) -> String {
        guard let p = api.pointee.get_input!(session) else { return "" }
        return String(cString: p)
    }

    func setInput(_ session: RimeSessionId, _ text: String) {
        _ = text.withCString { api.pointee.set_input!(session, $0) }
    }

    func setProperty(_ session: RimeSessionId, _ name: String, _ value: String) {
        name.withCString { n in value.withCString { api.pointee.set_property!(session, n, $0) } }
    }

    func setOption(_ session: RimeSessionId, _ name: String, _ value: Bool) {
        name.withCString { api.pointee.set_option!(session, $0, value ? 1 : 0) }
    }

    func option(_ session: RimeSessionId, _ name: String) -> Bool {
        name.withCString { api.pointee.get_option!(session, $0) != 0 }
    }

    /// Selects a candidate by its global index.
    @discardableResult
    func selectCandidate(_ session: RimeSessionId, index: Int) -> Bool {
        api.pointee.select_candidate!(session, index) != 0
    }

    /// Deletes a user-dictionary entry by its global candidate index.
    @discardableResult
    func deleteCandidate(_ session: RimeSessionId, index: Int) -> Bool {
        api.pointee.delete_candidate!(session, index) != 0
    }

    /// Fetches up to `limit` candidates starting at global `offset`.
    func candidates(_ session: RimeSessionId, from offset: Int, limit: Int) -> (items: [RimeCandidateItem], hasMore: Bool) {
        guard offset >= 0, limit > 0 else { return ([], false) }
        var items: [RimeCandidateItem] = []
        items.reserveCapacity(limit)
        var hasMore = false
        var iterator = RimeCandidateListIterator()
        let ok: Bool
        if offset == 0 {
            ok = api.pointee.candidate_list_begin!(session, &iterator) != 0
        } else {
            ok = api.pointee.candidate_list_from_index!(session, &iterator, Int32(offset)) != 0
        }
        if ok {
            while api.pointee.candidate_list_next!(&iterator) != 0 {
                if items.count >= limit {
                    hasMore = true
                    break
                }
                let text = iterator.candidate.text.map { String(cString: $0) } ?? ""
                let comment = iterator.candidate.comment.map { String(cString: $0) } ?? ""
                items.append(RimeCandidateItem(index: Int(iterator.index), text: text, comment: comment))
            }
            api.pointee.candidate_list_end!(&iterator)
        }
        return (items, hasMore)
    }

    /// Preedit text and an initial batch of up to `limit` candidates.
    func snapshot(_ session: RimeSessionId, limit: Int = 40) -> RimeSnapshot {
        var snap = RimeSnapshot()
        snap.input = input(session)

        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        if api.pointee.get_context!(session, &context) != 0 {
            if let preedit = context.composition.preedit {
                snap.preedit = String(cString: preedit)
                let bytes = min(max(0, Int(context.composition.cursor_pos)), strlen(preedit))
                snap.caret = String(decoding: UnsafeRawBufferPointer(start: preedit, count: bytes), as: UTF8.self).utf16.count
            }
            snap.highlighted = Int(context.menu.highlighted_candidate_index)
                + Int(context.menu.page_no) * Int(max(context.menu.page_size, 1))
            _ = api.pointee.free_context!(&context)
        }

        let batch = candidates(session, from: 0, limit: limit)
        snap.candidates = batch.items
        snap.hasMoreCandidates = batch.hasMore

        var status = RimeStatus()
        status.data_size = Int32(MemoryLayout<RimeStatus>.size - MemoryLayout<Int32>.size)
        if api.pointee.get_status!(session, &status) != 0 {
            snap.asciiMode = status.is_ascii_mode != 0
            _ = api.pointee.free_status!(&status)
        }
        return snap
    }
}

/// X11 keysyms used by librime.
enum RimeKey {
    static let backSpace: Int32 = 0xff08
    static let tab: Int32 = 0xff09
    static let returnKey: Int32 = 0xff0d
    static let escape: Int32 = 0xff1b
    static let left: Int32 = 0xff51
    static let right: Int32 = 0xff53
    static let pageUp: Int32 = 0xff55
    static let pageDown: Int32 = 0xff56
    static let space: Int32 = 0x20
    static let shiftMask: Int32 = 1 << 0
    static let controlMask: Int32 = 1 << 2
    static let releaseMask: Int32 = 1 << 30

    /// Keysym for a printable ASCII character (keysyms equal ASCII codes there).
    static func code(for character: Character) -> Int32? {
        guard let ascii = character.asciiValue, ascii >= 0x20, ascii < 0x7f else { return nil }
        return Int32(ascii)
    }
}
