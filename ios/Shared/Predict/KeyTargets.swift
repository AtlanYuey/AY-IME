#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Touch areas that follow the text: the more likely a letter is, the further its key reaches.
///
/// "Usability Guided Key-Target Resizing for Soft Keyboards" (A. Gunawardana, T. Paek, C. Meek,
/// IUI 2010): the key is the one with the highest p(touch | key) · p(key | text)^w, with a normal
/// distribution around the middle of every key for the first factor. The middle of a key is its
/// anchor and always gives that key, so any letter can be typed anywhere.
enum KeyTargets {
    struct Key {
        let letter: Int      // 0…25
        let frame: CGRect
    }

    /// Spread of the touches around the middle, and the size of the anchor, as shares of the key.
    static let spread = CGSize(width: 0.30, height: 0.27)
    static let anchor = CGSize(width: 0.5, height: 0.5)
    /// Weight of the text against the finger.
    static let weight = 0.6

    /// Index in `keys` of the key meant by a touch at `point`; `costs` is -ln p for a…z.
    static func key(at point: CGPoint, keys: [Key], costs: [Double]) -> Int? {
        guard costs.count == 26 else { return nil }
        var best: (index: Int, score: Double)?
        for (i, key) in keys.enumerated() {
            let dx = Double((point.x - key.frame.midX) / key.frame.width)
            let dy = Double((point.y - key.frame.midY) / key.frame.height)
            if abs(dx) < Double(anchor.width) / 2, abs(dy) < Double(anchor.height) / 2 { return i }
            guard abs(dx) < 1.2, abs(dy) < 1.2 else { continue }
            let x = dx / Double(spread.width), y = dy / Double(spread.height)
            let score = (x * x + y * y) / 2 + weight * costs[key.letter]
            if score < best?.score ?? .infinity { best = (i, score) }
        }
        return best?.index
    }
}
