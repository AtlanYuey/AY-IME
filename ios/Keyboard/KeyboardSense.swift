import AYSense
import Foundation
import os

/// The small language model that reads the whole text in front of the caret (shared/sense). The
/// engine asks it while it sorts its words (data/rime/lua/ay_rank.lua), on the main thread; between
/// two words the text is read in the background, so that the first letter does not have to wait.
///
/// The model is mapped from the extension's own bundle, so it does not count as memory of the
/// keyboard. What it needs besides, about 10 MB, is given back when iOS asks for it.
final class KeyboardSense: @unchecked Sendable {
    static let shared = KeyboardSense()

    /// The keyboard leaves the model alone when it has less memory left than this.
    private static let room = 24 << 20
    /// … and does not try again for this long.
    private static let rest: TimeInterval = 600

    private let queue = DispatchQueue(label: "com.atlanyuey.ayime.sense", qos: .userInitiated)
    private let lock = NSLock()
    private var model: OpaquePointer?      // behind `lock`, as everything below
    private var opening = false
    private var closedAt = -Double.infinity
    private var line = ""
    private var answers: Int32 = -1

    /// Where the answers are, for the engine; empty while there is nobody to ask.
    var path: String { lock.withLock { model == nil || answers < 0 ? "" : Self.file } }

    private static let file = NSTemporaryDirectory() + "ay-sense"

    static let url: URL? = {
        let own = Bundle.main.bundleURL
        return [own.appendingPathComponent("Sense/model.gguf"),
                own.appendingPathComponent("PlugIns/AYIMEKeyboard.appex/Sense/model.gguf")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }()

    /// The library was built for processors that have this: every iPhone since the 11.
    private static let isFast: Bool = {
        var has: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm.FEAT_DotProd", &has, &size, nil, 0) == 0 && has != 0
    }()

    private static let log = Logger(subsystem: "com.atlanyuey.ayime", category: "model")

    /// Loads the model in the background, unless it is there or was given back a moment ago.
    func open() {
        let start = lock.withLock {
            guard model == nil, !opening, ProcessInfo.processInfo.systemUptime - closedAt > Self.rest else { return false }
            opening = true
            return true
        }
        guard start else { return }
        queue.async { [self] in
            var opened: OpaquePointer?
            let began = ProcessInfo.processInfo.systemUptime
            if let url = Self.url, Self.isFast, os_proc_available_memory() == 0 || os_proc_available_memory() > Self.room {
                // One thread: two are a little faster, but wait for each other when the phone is busy.
                opened = ay_sense_open(url.path, 1)
                ay_sense_read(opened, "今天")   // gets it from the disk
            }
            let file = Darwin.open(Self.file, O_RDWR | O_CREAT | O_TRUNC, 0o600)
            lock.withLock {
                model = opened
                if answers >= 0 { Darwin.close(answers) }
                answers = file
                opening = false
                if opened == nil { closedAt = ProcessInfo.processInfo.systemUptime }
            }
            Self.log.notice("""
                model \(opened == nil ? "not opened" : "opened", privacy: .public) after \
                \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) ms, \(os_proc_available_memory() >> 20) MB left
                """)
        }
    }

    /// Gives the memory back, for good when the user turned it off.
    func close(again: Bool = false) {
        lock.withLock {
            ay_sense_close(model)
            model = nil
            closedAt = again ? -Double.infinity : ProcessInfo.processInfo.systemUptime
        }
    }

    /// A word begins behind `text`.
    func follow(_ text: String) { lock.withLock { line = text } }

    /// Reads the text before the next word begins.
    func readSoon(_ text: String) {
        guard !text.isEmpty else { return }
        queue.async { [self] in lock.withLock { ay_sense_read(model, text) } }
    }

    /// What is likely to come after `text`, the best word first; nothing while there is no model.
    func next(after text: String, _ done: @escaping @MainActor @Sendable ([String]) -> Void) {
        queue.async { [self] in
            let words = lock.withLock { () -> [String] in
                guard model != nil else { return [] }
                var out = [CChar](repeating: 0, count: 512)
                guard ay_sense_next(model, text, &out, Int32(out.count)) > 0 else { return [] }
                let bytes = out.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                return String(decoding: bytes, as: UTF8.self).split(separator: "\t").map(String.init)
            }
            guard !words.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(words) } }
        }
    }

    /// Answers the engine: the property "ay_ask" went by.
    func answer(_ ask: UnsafePointer<CChar>) {
        lock.withLock {
            guard answers >= 0 else { return }
            var out = [CChar](repeating: 0, count: Int(AY_SENSE_ANSWER))
            ay_sense_answer(model, line, ask, &out)
            pwrite(answers, out, out.count, 0)
        }
    }

    /// Tells the app how long an answer took lately, for its settings page.
    func report() {
        let time = lock.withLock { Double(ay_sense_time(model)) }
        guard time > 0 else { return }
        UserDefaults(suiteName: AppGroup.identifier)?.set(time, forKey: AppGroup.senseTimeKey)
        Self.log.notice("an answer takes \(time, format: .fixed(precision: 1)) ms, \(os_proc_available_memory() >> 20) MB left")
    }
}
