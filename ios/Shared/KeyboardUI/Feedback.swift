import AudioToolbox
import UIKit

/// Haptics and click sounds for key presses.
///
/// Both need Full Access inside a keyboard extension. Without it the system
/// input click (which follows the user's Keyboard Clicks setting) is used.
@MainActor
final class KeyFeedback {
    private var haptics = true
    private var sound = true
    private var fullAccess = false
    private var generator: UIImpactFeedbackGenerator?

    func configure(_ settings: AYSettings.Keyboard, fullAccess: Bool) {
        haptics = settings.haptics && fullAccess
        sound = settings.sound
        self.fullAccess = fullAccess
        if haptics {
            let style: UIImpactFeedbackGenerator.FeedbackStyle
            switch settings.hapticStrength {
            case .light: style = .light
            case .medium: style = .medium
            case .rigid: style = .rigid
            }
            generator = UIImpactFeedbackGenerator(style: style)
            generator?.prepare()
        } else {
            generator = nil
        }
    }

    func keyDown(_ model: KeyModel) {
        if haptics {
            generator?.impactOccurred()
            generator?.prepare()
        }
        guard sound else { return }
        if fullAccess {
            AudioServicesPlaySystemSound(soundID(for: model))
        } else {
            UIDevice.current.playInputClick()
        }
    }

    func selectionPulse() {
        guard haptics else { return }
        generator?.impactOccurred(intensity: 0.75)
        generator?.prepare()
    }

    private func soundID(for model: KeyModel) -> SystemSoundID {
        switch model.action {
        case .backspace: return 1155
        case .character, .t9Digit, .t9Separator: return 1104
        default: return 1156
        }
    }
}
