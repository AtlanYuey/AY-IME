import UIKit

/// Visual constants for the keyboard, modelled on the system keyboard so the
/// custom keyboard feels native in both light and dark appearance.
struct KeyboardStyle: Equatable {
    var isDark: Bool
    var accent: UIColor
    var candidateFont: UIFont
    var commentFont: UIFont
    var preeditFont: UIFont
    var heightScale: CGFloat
    /// Light or dark by the user's choice while the system's ground is the other one: white letters on
    /// a light ground cannot be read. The keyboard then brings a ground of its own (KeyboardGround).
    var needsOwnGround = false

    static let isModernDesign: Bool = {
        if #available(iOS 26.0, *) { return true }
        return false
    }()

    // Geometry ---------------------------------------------------------
    // Proportions follow the reference keyboard: big keys, narrow gutters.
    var keyCornerRadius: CGFloat { Self.isModernDesign ? 8 : 7 }
    var rowGap: CGFloat { 10 * heightScale.squareRoot() }
    var padRowGap: CGFloat { 6.5 }
    var keyGap: CGFloat { 5.5 }
    var sideInset: CGFloat { 4 }
    var topInset: CGFloat { 4 }
    var bottomInset: CGFloat { 5 }

    func keysHeight(isLandscape: Bool, isPad: Bool = false) -> CGFloat {
        let base: CGFloat
        if isPad {
            base = isLandscape ? 260 : 244
        } else {
            base = isLandscape ? 164 : 228
        }
        return base * heightScale
    }

    // Colours ----------------------------------------------------------
    // Since iOS 26 every key of the system keyboard has the same colour and no shadow, measured
    // #454545 on #222222; before that, function keys were darker and all had a hard edge below
    // (opaque, or that edge would shine through).
    var letterKey: UIColor {
        guard isDark else { return .white }
        return Self.isModernDesign ? UIColor(white: 1, alpha: 0.158) : UIColor(white: 0.37, alpha: 1)
    }
    var functionKey: UIColor {
        if Self.isModernDesign { return letterKey }
        return isDark ? UIColor(white: 0.22, alpha: 1) : UIColor(red: 0.67, green: 0.69, blue: 0.73, alpha: 1)
    }
    /// A key under the finger.
    func pressed(_ key: UIColor) -> UIColor {
        if Self.isModernDesign { return isDark ? UIColor(white: 1, alpha: 0.3) : UIColor(white: 0.8, alpha: 1) }
        return key == letterKey ? functionKey : letterKey
    }
    var hasKeyShadow: Bool { !Self.isModernDesign }
    var keyWeight: UIFont.Weight { Self.isModernDesign ? .regular : .medium }
    var keyShadow: UIColor {
        isDark ? UIColor(white: 0.06, alpha: 0.9) : UIColor(red: 0.53, green: 0.54, blue: 0.56, alpha: 1)
    }
    var keyText: UIColor { isDark ? .white : .black }
    var spaceText: UIColor { isDark ? UIColor(white: 1, alpha: 0.72) : UIColor(white: 0, alpha: 0.62) }
    var secondaryText: UIColor { isDark ? UIColor(white: 1, alpha: 0.55) : UIColor(white: 0, alpha: 0.5) }
    var separator: UIColor { isDark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.11) }
    var pressedCandidate: UIColor { isDark ? UIColor(white: 1, alpha: 0.2) : UIColor(white: 0, alpha: 0.13) }
    var popupFill: UIColor { isDark ? UIColor(white: Self.isModernDesign ? 0.32 : 0.42, alpha: 1) : .white }
    /// Under the whole keyboard, too faint to see. Developers report (developer.apple.com/forums/thread/702798)
    /// that iOS keeps touches from a keyboard that land on a transparent place. Between the keys, a
    /// third of the letter rows, there was nothing drawn; no test inside an app shows this.
    var ground: UIColor { UIColor(white: isDark ? 0 : 1, alpha: 0.02) }
    /// Approximates the system keyboard backdrop, for previews inside the app and for KeyboardGround.
    var previewBackground: UIColor {
        guard Self.isModernDesign else {
            return isDark ? UIColor(white: 0.133, alpha: 1) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
        }
        return isDark ? UIColor(white: 0.09, alpha: 1) : UIColor(red: 0.886, green: 0.894, blue: 0.91, alpha: 1)
    }
    /// Behind the first candidate: the accent colour, a little calmer than on a key.
    var candidateFill: UIColor { accent.blended(with: isDark ? .black : .white, fraction: isDark ? 0.14 : 0.06) }
    var highlightFill: UIColor { accent.withAlphaComponent(isDark ? 0.28 : 0.14) }

    /// High-contrast foreground colour for text/icons drawn on top of solid `accent` fills.
    var accentForeground: UIColor {
        accent.relativeLuminance > 0.36 ? UIColor(white: 0.08, alpha: 1) : .white
    }

    /// Pressed fill for solid `accent` keys (darkened instead of flipping to grey).
    var accentPressed: UIColor {
        accent.blended(with: .black, fraction: isDark ? 0.22 : 0.18)
    }

    /// Candidate highlight colour adjusted so pale accents stay legible on light bars
    /// and deep accents stay legible on dark bars.
    var accentText: UIColor {
        let lum = accent.relativeLuminance
        if !isDark, lum > 0.26 {
            return accent.blended(with: .black, fraction: 0.28)
        }
        if isDark, lum < 0.22 {
            return accent.blended(with: .white, fraction: 0.28)
        }
        return accent
    }

    static func make(settings: AYSettings, traits: UITraitCollection, keyboardAppearance: UIKeyboardAppearance?) -> KeyboardStyle {
        let dark: Bool, systemIsDark = traits.userInterfaceStyle == .dark
        switch settings.appearance.theme {
        case .light: dark = false
        case .dark: dark = true
        case .system:
            // What a field asks for reaches the traits too; the field's own answer can be old. On iOS 27
            // it always is when the user comes back to an app: still dark from the dark picture that
            // iOS took of it, and dark keys on the light background can hardly be seen.
            let fieldIsDark = if #available(iOS 27, *) { false } else { keyboardAppearance == .dark }
            dark = systemIsDark || fieldIsDark
        }
        let resolvedTraits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let accent = UIColor(hex: settings.appearance.accent) ?? UIColor.systemBlue.resolvedColor(with: resolvedTraits)
        let size = CGFloat(settings.appearance.fontSize)
        let weight = settings.appearance.fontWeight
        return KeyboardStyle(
            isDark: dark,
            accent: accent,
            candidateFont: FontRegistry.font(family: settings.appearance.fontFamily, size: size, weight: weight),
            commentFont: FontRegistry.font(family: settings.appearance.fontFamily, size: max(11, size * 0.55), weight: 400),
            preeditFont: .monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            heightScale: CGFloat(settings.keyboard.heightScale),
            needsOwnGround: settings.appearance.theme != .system && dark != systemIsDark)
    }
}

extension UIColor {
    /// "#RRGGBB" / "RRGGBB"; returns nil for "system" or invalid input.
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xff) / 255,
                  green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    /// WCAG 2.1 relative luminance in sRGB.
    var relativeLuminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0.2 }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    func blended(with other: UIColor, fraction: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 1
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 1
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return self }
        let t = min(max(fraction, 0), 1)
        return UIColor(red: r1 + (r2 - r1) * t,
                       green: g1 + (g2 - g1) * t,
                       blue: b1 + (b2 - b1) * t,
                       alpha: a1 + (a2 - a1) * t)
    }
}

extension UIFont.Weight {
    init(cssWeight: Int) {
        switch cssWeight {
        case ..<150: self = .ultraLight
        case ..<250: self = .thin
        case ..<350: self = .light
        case ..<450: self = .regular
        case ..<550: self = .medium
        case ..<650: self = .semibold
        case ..<750: self = .bold
        case ..<850: self = .heavy
        default: self = .black
        }
    }
}
