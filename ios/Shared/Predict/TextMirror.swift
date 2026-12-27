import Foundation

/// The text around the caret as the keyboard knows it. The app tells about its text a moment after
/// every change, too late for quick presses on an arrow, so the keyboard keeps count itself.
struct TextMirror {
    private(set) var before: [Character] = []
    private(set) var after: [Character] = []
    private var moves: [(time: Double, steps: Int)] = []
    private var told: (String, String) = ("", "")
    private var isBlind = false

    /// How long what the app says may still be from before a move.
    static let patience = 0.6

    mutating func sync(before b: String?, after a: String?, now: Double) {
        let news = (b ?? "", a ?? "")
        defer { told = news }
        moves.removeAll { now - $0.time >= Self.patience }
        if moves.isEmpty {
            (before, after) = (Array(news.0), Array(news.1))
            isBlind = false
        } else if isBlind {
            guard news != told else { return }
            (before, after) = (Array(news.0), Array(news.1))
            moves = []
            isBlind = false
        } else if let fitting = fit(Array(news.0), Array(news.1)) {
            (before, after) = fitting
        }
    }

    /// What the app says, seen from where the caret is now: it may not know of the last few moves
    /// yet. Nil if it fits none of them, or several (text that repeats itself).
    private func fit(_ b: [Character], _ a: [Character]) -> ([Character], [Character])? {
        var found: ([Character], [Character])?
        var offset = 0
        for step in [0] + moves.reversed().map(\.steps) {
            offset += step
            guard offset < 0 ? -offset <= b.count : offset <= a.count else { continue }
            let left = offset < 0 ? Array(b.dropLast(-offset)) : b + a.prefix(offset)
            let right = offset < 0 ? b.suffix(-offset) + a : Array(a.dropFirst(offset))
            let l = min(left.count, before.count), r = min(right.count, after.count)
            guard left.suffix(l) == before.suffix(l), right.prefix(r) == after.prefix(r) else { continue }
            if let found, found != (left, right) { return nil }
            found = (left, right)
        }
        return found
    }

    /// Moves the caret by up to `steps` characters and returns those it passed, in reading order.
    mutating func move(_ steps: Int, now: Double) -> [Character] {
        let passed: [Character]
        if steps < 0 {
            passed = Array(before.suffix(-steps))
            before.removeLast(passed.count)
            after.insert(contentsOf: passed, at: 0)
        } else {
            passed = Array(after.prefix(steps))
            after.removeFirst(passed.count)
            before.append(contentsOf: passed)
        }
        if !passed.isEmpty { moves.append((now, steps < 0 ? -passed.count : passed.count)) }
        return passed
    }

    /// The caret was moved over text that the app told nothing about.
    mutating func movedBlindly(now: Double) {
        moves = [(now, 0)]
        isBlind = true
        before = []
        after = []
    }

    /// The text was changed: nothing is certain until the app tells.
    mutating func reset() { self = TextMirror() }

    // MARK: where to go

    var toLineStart: Int { -(before.reversed().prefix { $0 != "\n" }.count) }
    var toLineEnd: Int { after.prefix { $0 != "\n" }.count }

    /// Steps to the same column of the line above or below.
    func vertical(up: Bool) -> Int {
        let column = -toLineStart
        if up {
            guard column < before.count else { return -before.count }
            let rest = before.dropLast(column + 1)   // without this line and the break before it
            let above = rest.reversed().prefix { $0 != "\n" }.count
            return -(column + 1 + max(0, above - column))
        }
        let here = toLineEnd
        guard here < after.count else { return after.count }
        let below = after.dropFirst(here + 1).prefix { $0 != "\n" }.count
        return here + 1 + min(column, below)
    }
}

/// Text chosen with the arrows of the editing panel, starting where 选择 was pressed.
struct TextSelection: Equatable {
    private var behind: [Character] = []     // the text in front of the start …
    private var ahead: [Character] = []      // … and after it, as far as the caret went
    /// Where the caret is, in characters from the start.
    private(set) var position = 0

    /// The caret passed `characters` (in reading order).
    mutating func moved(over characters: [Character], left: Bool) {
        for c in left ? characters.reversed() : characters {
            if left {
                position -= 1
                if position < 0, behind.count < -position { behind.insert(c, at: 0) }
            } else {
                position += 1
                if position > 0, ahead.count < position { ahead.append(c) }
            }
        }
    }

    var characters: [Character] { position < 0 ? Array(behind.suffix(-position)) : Array(ahead.prefix(position)) }
    var text: String { String(characters) }
    var isEmpty: Bool { position == 0 }
    /// The caret is in front of the chosen text.
    var caretIsInFront: Bool { position < 0 }
}
