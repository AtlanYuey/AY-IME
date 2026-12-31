import Foundation

/// The words in front of the caret, which the engine's language model needs to choose the next one.
/// The app tells about its text a moment after every change, and a fast typist has begun the next
/// word by then, so the keyboard remembers what it wrote itself.
struct Preceding {
    private(set) var text = ""   // in front of the caret, as far as known
    private var last = ""        // the last text written …
    private var time = -Double.infinity   // … and when

    /// How long what the app says may still be from before an edit.
    static let patience = 0.6
    /// The model looks back five characters.
    static let length = 8
    /// The small model reads a little more than this (shared/sense).
    static let memory = 80

    mutating func wrote(_ new: String, now: Double) {
        text = String((text + new).suffix(Self.memory))
        last = new
        time = now
    }

    /// Characters right in front of the caret were deleted.
    mutating func deleted(_ count: Int, now: Double) {
        guard text.count > count else { return reset() }
        text.removeLast(count)
        last = String(text.suffix(4))
        time = now
    }

    /// The caret went elsewhere, or more was deleted than known: only the app knows what is there now.
    mutating func reset() { self = Preceding() }

    /// A word begins, and the app says that `told` is in front of it. Returns the Chinese characters
    /// right in front of the caret, none behind a comma, a number or a Latin word.
    mutating func begin(told: String?, now: Double) -> String {
        String(line(told: told, now: now).reversed().prefix(Self.length).prefix(while: Self.isChinese).reversed())
    }

    /// Everything known to be in front of the caret, up to 80 characters.
    mutating func line(told: String?, now: Double) -> String {
        let told = told ?? ""
        if now - time >= Self.patience || last.isEmpty || told.hasSuffix(last) { text = String(told.suffix(Self.memory)) }
        return text
    }

    private static func isChinese(_ c: Character) -> Bool {
        guard c.unicodeScalars.count == 1, let u = c.unicodeScalars.first?.value else { return false }
        return (0x4e00...0x9fff).contains(u) || (0x3400...0x4dbf).contains(u) || u == 0x3007
    }
}
