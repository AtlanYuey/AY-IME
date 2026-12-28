import Foundation

/// When a touch is a tap. Whoever types fast slips, holds two fingers down at once and lifts them in
/// any order; none of that may cost a word or a letter.
enum Tap {
    /// A finger on something in a list that can scroll. `along`: how far it went in the direction of
    /// scrolling, `across`: in the other one. A scroll view takes over after ten points, which a
    /// quick thumb slips easily; a finger that means to scroll goes farther or takes longer.
    static func counts(along: Double, across: Double, seconds: Double) -> Bool {
        rests(along: along, across: across) || (across <= 44 && along <= 26 && seconds < 0.25)
    }

    /// The finger lies still; the item stays pressed.
    static func rests(along: Double, across: Double) -> Bool { along <= 10 && across <= 44 }

    /// The system took the touch away. It did not do so because of what the finger did when that was
    /// only a short tap: then the letter was meant.
    static func survivesCancel(moved: Double, seconds: Double) -> Bool {
        moved <= 16 && seconds < 0.5
    }

    /// A finger on the space bar begins to move the caret: not when it only slips in a quick tap.
    static func dragsCaret(moved: Double, seconds: Double) -> Bool {
        moved > 44 || (moved > 16 && seconds > 0.16)
    }

    /// The caret could be moved, but was not: a slow tap is a space, too.
    static func isSlowSpace(caretMoved: Bool, seconds: Double) -> Bool {
        !caretMoved && seconds < 0.6
    }

    /// How far above the first row a finger still means its keys. `typing`: right after another key.
    /// `free`: nothing lies there that could be tapped.
    static func reachesKeys(above: Double, free: Bool, typing: Bool, candidates: Bool) -> Bool {
        above <= 6 || (above <= 14 && (free || (typing && !candidates)))
    }
}
