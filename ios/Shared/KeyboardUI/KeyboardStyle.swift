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

    static let isModernDesign: Bool = {
        if #available(iOS 26.0, *) { return true }
        return false
    }()

    // Geometry ---------------------------------------------------------
    // Proportions follow the reference keyboard: big keys, narrow gutters.
    var keyCornerRadius: CGFloat { Self.isModernDesign ? 8 : 7 }
    var rowGap: CGFloat { 10 * heightScale.squareRoot() }
    var keyGap: CGFloat { 5.5 }
    var sideInset: CGFloat { 4 }
    var topInset: CGFloat { 4 }
    var bottomInset: CGFloat { 5 }
    var candidateBarHeight: CGFloat { 46 }

    func keysHeight(isLandscape: Bool) -> CGFloat {
        (isLandscape ? 164 : 228) * heightScale
    }

    // Colours ----------------------------------------------------------
    // Dark: light grey letter keys on darker function keys, as in the reference.
    var letterKey: UIColor {
        isDark ? UIColor(white: 1, alpha: 0.29) : .white
    }
    var functionKey: UIColor {
        isDark ? UIColor(white: 1, alpha: 0.11) : UIColor(red: 0.67, green: 0.69, blue: 0.73, alpha: 1)
    }
    var keyShadow: UIColor {
        isDark ? UIColor(white: 0, alpha: 0.45) : UIColor(red: 0.53, green: 0.54, blue: 0.56, alpha: 1)
    }
    var keyText: UIColor { isDark ? .white : .black }
    var secondaryText: UIColor { isDark ? UIColor(white: 1, alpha: 0.55) : UIColor(white: 0, alpha: 0.5) }
    var separator: UIColor { isDark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.1) }
    var popupFill: UIColor { isDark ? UIColor(white: 0.42, alpha: 1) : .white }
    var panelBackground: UIColor {
        isDark ? UIColor(red: 0.11, green: 0.115, blue: 0.125, alpha: 0.96) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 0.97)
    }
    /// Approximates the system keyboard backdrop, for previews inside the app.
    var previewBackground: UIColor {
        isDark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1)
    }
    var highlightFill: UIColor { accent.withAlphaComponent(isDark ? 0.28 : 0.14) }

    static func make(settings: AYSettings, traits: UITraitCollection, keyboardAppearance: UIKeyboardAppearance?) -> KeyboardStyle {
        let dark: Bool
        switch settings.appearance.theme {
        case .light: dark = false
        case .dark: dark = true
        case .system:
            if keyboardAppearance == .dark { dark = true }
            else { dark = traits.userInterfaceStyle == .dark }
        }
        let accent = UIColor(hex: settings.appearance.accent) ?? .systemBlue
        let size = CGFloat(settings.appearance.fontSize)
        let weight = settings.appearance.fontWeight
        return KeyboardStyle(
            isDark: dark,
            accent: accent,
            candidateFont: FontRegistry.font(family: settings.appearance.fontFamily, size: size, weight: weight),
            commentFont: FontRegistry.font(family: settings.appearance.fontFamily, size: max(11, size * 0.55), weight: 400),
            preeditFont: .monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            heightScale: CGFloat(settings.keyboard.heightScale))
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
