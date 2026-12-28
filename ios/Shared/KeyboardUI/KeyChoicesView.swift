import UIKit

/// The bubble above a key that offers several things: the languages on the language key, the accents
/// of a Spanish letter. The first choice lies right above the key, so that a short swipe up takes it;
/// the others lie beside it where there is room.
final class KeyChoicesView: UIView {
    private let bubble = UIView()
    private let fill = UIView()
    private var labels: [InkLabel] = []
    private var style: KeyboardStyle?
    private(set) var selected: Int?
    private static let inset: CGFloat = 5

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.shadowRadius = 8
        layer.shadowColor = UIColor.black.cgColor
        bubble.layer.cornerCurve = .continuous
        fill.layer.cornerCurve = .continuous
        addSubview(bubble)
        addSubview(fill)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `keyRect` and `container` are in the superview's coordinates.
    func show(_ choices: [KeyChoice], keyRect k: CGRect, container: CGRect, style: KeyboardStyle) {
        self.style = style
        labels.forEach { $0.removeFromSuperview() }
        labels = choices.map { choice in
            let l = InkLabel()
            l.text = choice.title
            l.textAlignment = .center
            l.font = .systemFont(ofSize: choice.title.count > 1 ? 17 : 24, weight: .regular)
            addSubview(l)
            return l
        }
        let long = choices.contains { $0.title.count > 1 }
        let count = CGFloat(max(choices.count, 1))
        let room = container.width - 6 - 2 * Self.inset
        let width = min(long ? 84 : max(40, k.width + 6), room / count)
        let height = max(44, min(k.height, 52)) + 2 * Self.inset
        // Towards the middle of the keyboard, the first choice above the key.
        let toLeft = k.midX > container.midX
        let first = k.midX - width / 2 - Self.inset
        var x = toLeft ? first - width * (count - 1) : first
        x = min(max(x, container.minX + 3), container.maxX - 3 - width * count - 2 * Self.inset)
        let y = max(k.minY - 8 - height, container.minY + 2)
        frame = CGRect(x: x, y: y, width: width * count + 2 * Self.inset, height: height)
        for (i, l) in labels.enumerated() {
            let place = toLeft ? count - 1 - CGFloat(i) : CGFloat(i)
            l.frame = CGRect(x: Self.inset + place * width, y: Self.inset, width: width, height: height - 2 * Self.inset)
        }
        bubble.frame = bounds
        bubble.layer.cornerRadius = style.keyCornerRadius + Self.inset
        bubble.backgroundColor = style.popupFill
        bubble.layer.borderColor = (style.isDark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.12)).cgColor
        bubble.layer.borderWidth = 1 / max(traitCollection.displayScale, 1)
        fill.layer.cornerRadius = style.keyCornerRadius
        fill.backgroundColor = style.accent
        layer.shadowOpacity = style.isDark ? 0.5 : 0.24
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: style.keyCornerRadius + Self.inset).cgPath
        selected = nil
        isHidden = false
        select(nil)
    }

    /// The choice in the column of `p` (in the superview's coordinates).
    func choice(at p: CGPoint) -> Int? {
        labels.indices.min { abs(labels[$0].frame.midX + frame.minX - p.x) < abs(labels[$1].frame.midX + frame.minX - p.x) }
    }

    func select(_ i: Int?) {
        selected = i
        guard let style else { return }
        fill.isHidden = i == nil
        if let i, labels.indices.contains(i) { fill.frame = labels[i].frame }
        for (j, l) in labels.enumerated() { l.textColor = j == i ? style.accentForeground : style.keyText }
    }

    func hide() {
        isHidden = true
        selected = nil
    }
}
