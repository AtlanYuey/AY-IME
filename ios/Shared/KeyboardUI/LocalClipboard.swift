import UIKit

/// Recent text copied on this device, kept for the keyboard's clipboard overview.
///
/// The keyboard looks at the system pasteboard only when its change count moves,
/// so the "pasted from" notice appears at most once per copy. Needs Full Access.
@MainActor
enum LocalClipboard {
    static let limit = 40
    private static var url: URL { AppGroup.root.appendingPathComponent("clipboard.json") }
    private static let changeKey = "localClipboardChangeCount"

    static func load() -> [ClipItem] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([ClipItem].self, from: data) else { return [] }
        return items
    }

    private static func save(_ items: [ClipItem]) {
        guard let data = try? JSONEncoder().encode(Array(items.prefix(limit))) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Records the current pasteboard text if it changed since the last look.
    @discardableResult
    static func capture() -> Bool {
        let board = UIPasteboard.general
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        let count = board.changeCount
        guard defaults?.integer(forKey: changeKey) != count else { return false }
        defaults?.set(count, forKey: changeKey)
        guard board.hasStrings, let text = board.string else { return false }
        add(text)
        return true
    }

    static func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, text.count <= 20_000 else { return }
        var items = load().filter { $0.text != text }
        let now = Date().timeIntervalSince1970
        items.insert(ClipItem(seq: now, text: text, time: now, from: "local"), at: 0)
        save(items)
    }

    static func remove(_ item: ClipItem) {
        save(load().filter { $0 != item })
    }

    static func clear() { save([]) }
}
