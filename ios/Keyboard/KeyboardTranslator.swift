import Foundation

/// Translate-as-you-type. While it is on, finished words collect in a draft above the keys;
/// a short pause translates the draft and the return key puts the translation in the text.
@MainActor
final class KeyboardTranslator {
    enum State: Equatable {
        case idle, translating, ready, failed(String)
    }

    private(set) var isOn = false
    private(set) var draft = ""
    /// The latest translation; belongs to an older draft unless `state` is `.ready`.
    private(set) var translation = ""
    private(set) var state: State = .idle
    private(set) var data = AiData()

    /// The draft, the translation or the settings changed.
    var onChange: (() -> Void)?
    /// Text that goes into the document.
    var onCommit: ((String) -> Void)?

    /// A word is still being typed: wait for it.
    var isComposing = false {
        didSet {
            guard isComposing != oldValue else { return }
            if isComposing { pause?.cancel() } else if state == .idle { schedule() }
        }
    }

    private var pause: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var commitWhenReady = false

    private static let delay: Duration = .milliseconds(500)
    private static let maxDraftBytes = AiClient.maxTextBytes

    var languageName: String { AiCatalog.shared.languageName(data.prefs.target) }
    var hasDraft: Bool { !draft.isEmpty }
    var isWaitingToCommit: Bool { commitWhenReady }
    var canTranslate: Bool { data.activeID != nil }

    // MARK: on and off

    func reload() {
        let latest = AiStore.load()
        guard latest != data else { return }
        let before = (data.activeID, data.prefs.target)
        data = latest
        if hasDraft, before != (data.activeID, data.prefs.target) { restart() }
        onChange?()
    }

    func turnOn() {
        reload()
        isOn = true
        onChange?()
    }

    /// Returns the words that were not translated yet.
    func turnOff() -> String {
        let rest = draft
        reset()
        isOn = false
        onChange?()
        return rest
    }

    func use(service id: String) { data = AiStore.update { $0.use(id) }; restart() }
    func use(language id: String) { data = AiStore.update { $0.setTarget(id) }; restart() }

    // MARK: the draft

    /// Takes text for the draft. False if it belongs in the document: punctuation or a space
    /// at the start is not something to translate, and neither is a whole article.
    func accept(_ text: String) -> Bool {
        guard isOn else { return false }
        if draft.isEmpty, !text.contains(where: { $0.isLetter || $0.isNumber }) { return false }
        guard draft.utf8.count + text.utf8.count <= Self.maxDraftBytes else { return false }
        draft += text
        restart()
        return true
    }

    func deleteBackward() {
        guard hasDraft else { return }
        draft.removeLast()
        if draft.allSatisfy(\.isWhitespace) { draft = "" }
        restart()
    }

    /// Empties the draft and returns it.
    func takeDraft() -> String {
        let text = draft
        reset()
        onChange?()
        return text
    }

    /// The keyboard went away or the user moved to another field: nothing goes in by itself.
    func stopWaiting() {
        guard commitWhenReady else { return }
        commitWhenReady = false
        onChange?()
    }

    // MARK: into the document

    /// The return key: the translation, waiting for it if need be. After an error the words as typed.
    func commit() {
        guard hasDraft else { return }
        switch state {
        case .ready:
            let text = translation
            reset()
            onCommit?(text)
            onChange?()
        case .failed:
            commitOriginal()
        case .idle, .translating:
            commitWhenReady = true
            if state == .idle { start() }
            onChange?()
        }
    }

    func commitOriginal() {
        guard hasDraft else { return }
        let text = draft
        reset()
        onCommit?(text)
        onChange?()
    }

    /// Asks again after an error.
    func retry() {
        guard hasDraft, case .failed = state else { return }
        start()
    }

    // MARK: work

    private func reset() {
        pause?.cancel()
        work?.cancel()
        pause = nil
        work = nil
        commitWhenReady = false
        draft = ""
        translation = ""
        state = .idle
    }

    /// The draft or the settings changed: what is on its way is out of date.
    private func restart() {
        work?.cancel()
        work = nil
        commitWhenReady = false
        state = .idle
        if draft.isEmpty { translation = "" }
        schedule()
        onChange?()
    }

    private func schedule() {
        pause?.cancel()
        guard isOn, hasDraft, !isComposing else { return }
        pause = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            self?.start()
        }
    }

    private func start() {
        pause?.cancel()
        work?.cancel()
        state = .translating
        onChange?()
        let source = draft
        work = Task { [weak self] in
            let result: Result<String, Error>
            do { result = .success(try await AiTranslator.translate(source)) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, self.draft == source else { return }
            self.work = nil
            switch result {
            case .success(let text):
                self.translation = text
                self.state = .ready
                if self.commitWhenReady {
                    self.commitWhenReady = false
                    self.commit()
                    return
                }
            case .failure(let error):
                self.commitWhenReady = false
                self.translation = ""
                self.state = .failed(error.localizedDescription)
            }
            self.onChange?()
        }
    }
}
