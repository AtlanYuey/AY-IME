import Foundation

/// When a finger that moves up or down on a key means the small character on it, and when it is
/// only a tap that slipped. Fingertips drift by up to half a key while typing fast, nearly always
/// less than a key, and people who mean a flick aim first: they are slower, move farther and
/// go straight.
enum Flick {
    /// Two keys closer together than this are typing, not aiming.
    static let typingInterval: Double = 0.35

    /// How far the finger has to go on a key of this height.
    static func distance(keyHeight: Double, typing: Bool) -> Double {
        typing ? max(42, keyHeight) : max(30, keyHeight * 0.72)
    }

    /// `active`: the small character is already shown; it goes away only when the finger clearly
    /// comes back.
    static func counts(dx: Double, dy: Double, keyHeight: Double, typing: Bool, active: Bool = false) -> Bool {
        let far = distance(keyHeight: keyHeight, typing: typing)
        if active { return abs(dy) > far * 0.6 }
        return abs(dy) >= far && abs(dy) > abs(dx) * 1.7
    }
}
