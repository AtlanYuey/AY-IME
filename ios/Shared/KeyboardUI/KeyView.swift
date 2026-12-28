import UIKit

/// One key cap. Purely visual: touches are handled by `KeysView`.
final class KeyView: UIView {
    private(set) var model: KeyModel
    private var style: KeyboardStyle
    private let cap = UIView()
    private let titleLabel = InkLabel()
    private let subtitleLabel = InkLabel()
    private let imageView = UIImageView()

    var isPressed = false {
        didSet { if isPressed != oldValue { applyColors(animated: !isPressed) } }
    }
    /// While the callout balloon covers the key, the cap itself stays unchanged.
    var showsCallout = false

    init(model: KeyModel, style: KeyboardStyle) {
        self.model = model
        self.style = style
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        cap.layer.cornerCurve = .continuous
        cap.layer.shadowOffset = CGSize(width: 0, height: 1)
        cap.layer.shadowRadius = 0
        addSubview(cap)
        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.6
        subtitleLabel.textAlignment = .center
        imageView.contentMode = .center
        cap.addSubview(titleLabel)
        cap.addSubview(subtitleLabel)
        cap.addSubview(imageView)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(model: KeyModel, style: KeyboardStyle) {
        guard model != self.model || style != self.style else { return }
        self.model = model
        self.style = style
        apply()
        setNeedsLayout()
    }

    // MARK: appearance

    private var usesLetterColor: Bool {
        switch model.role {
        case .character, .t9, .space: return true
        case .returnKey, .function: return model.accented
        case .language: return false
        }
    }
    private var isAccent: Bool { model.accented && model.enabled && (model.role == .returnKey || model.role == .function) }

    private func baseColor() -> UIColor {
        if isAccent { return style.accent }
        return usesLetterColor ? style.letterKey : style.functionKey
    }

    private func pressedColor() -> UIColor {
        if isAccent { return style.accentPressed }
        return style.pressed(baseColor())
    }

    private func textColor() -> UIColor {
        if isAccent { return style.accentForeground }
        if model.role == .returnKey && !model.enabled { return style.secondaryText }
        return style.keyText
    }

    private func applyColors(animated: Bool) {
        let color = (isPressed && !showsCallout) ? pressedColor() : baseColor()
        let change = { self.cap.backgroundColor = color }
        if animated {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: change)
        } else {
            change()
        }
    }

    private func apply() {
        cap.layer.cornerRadius = style.keyCornerRadius
        cap.layer.shadowColor = style.keyShadow.cgColor
        cap.layer.shadowOpacity = style.hasKeyShadow ? 1 : 0
        applyColors(animated: false)

        let text = textColor()
        titleLabel.textColor = text
        subtitleLabel.textColor = style.secondaryText
        imageView.tintColor = text
        titleLabel.attributedText = nil
        titleLabel.text = nil
        subtitleLabel.text = nil
        imageView.image = nil

        if let name = model.symbol {
            let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            imageView.image = UIImage(systemName: name, withConfiguration: config)
        }

        switch model.role {
        case .character:
            let hinted = model.alternate != nil && !model.subtitle.isEmpty
            titleLabel.font = .systemFont(ofSize: model.title.count > 1 ? 18 : (hinted ? 21 : 23), weight: style.keyWeight)
            titleLabel.text = model.title
            if hinted {
                subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
                subtitleLabel.text = model.subtitle
            }
        case .t9 where model.subtitle.isEmpty:
            // Number keypad: one large digit or symbol; words as on the other keys.
            titleLabel.font = model.title.count > 1 ? .systemFont(ofSize: 16, weight: .regular) : .systemFont(ofSize: 24, weight: style.keyWeight)
            titleLabel.text = model.title
        case .t9:
            titleLabel.font = .systemFont(ofSize: model.title.count > 2 ? 16.5 : 18, weight: style.keyWeight)
            titleLabel.text = model.title
            subtitleLabel.font = .systemFont(ofSize: 10, weight: .regular)
            subtitleLabel.text = model.subtitle
        case .language:
            // 中 up-left, 英 down-right: the current language is the big one.
            titleLabel.font = .systemFont(ofSize: 17, weight: .medium)
            titleLabel.text = model.title
            subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
            subtitleLabel.text = model.subtitle
        case .space:
            titleLabel.font = .systemFont(ofSize: 15, weight: .regular)
            titleLabel.textColor = style.spaceText
            titleLabel.text = model.title
        case .function, .returnKey:
            titleLabel.font = .systemFont(ofSize: model.title.count == 1 ? 19 : 16, weight: .regular)
            titleLabel.text = model.symbol == nil ? model.title : nil
        }
        accessibilityLabel = accessibilityName()
        accessibilityValue = model.role == .language ? model.title : nil
        accessibilityTraits = model.enabled ? .keyboardKey : [.keyboardKey, .notEnabled]
    }

    private func accessibilityName() -> String {
        switch model.action {
        case .backspace: return "删除"
        case .shift: return "Shift"
        case .space: return "空格"
        case .nextKeyboard: return "下一个键盘"
        case .toggleLanguage: return "切换语言，上滑选择"
        default: return model.title.isEmpty ? (model.symbol ?? "") : model.title
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cap.frame = bounds
        cap.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: style.keyCornerRadius).cgPath
        let b = cap.bounds
        let compact = b.height < 42
        imageView.frame = b
        switch model.role {
        case .t9 where model.subtitle.isEmpty:
            titleLabel.frame = b.insetBy(dx: 4, dy: 0).offsetBy(dx: 0, dy: -1)
        case .t9:
            let subH: CGFloat = compact ? 10 : 12
            let subY = max(2, b.height * (compact ? 0.08 : 0.14))
            subtitleLabel.font = .systemFont(ofSize: compact ? 9 : 10, weight: .regular)
            subtitleLabel.frame = CGRect(x: 0, y: subY, width: b.width, height: subH)
            let titleY = subtitleLabel.frame.maxY - (compact ? 1 : 0)
            titleLabel.frame = CGRect(x: 4, y: titleY, width: b.width - 8, height: max(14, b.height - titleY - 2))
        case .character where model.alternate != nil && !model.subtitle.isEmpty && model.title.count == 1:
            // Hint centred above the letter, proportionally scaled for compact / landscape heights.
            let subH: CGFloat = compact ? 10 : 12
            let subY: CGFloat = compact ? 1.5 : 3
            subtitleLabel.font = .systemFont(ofSize: compact ? 9.5 : 10.5, weight: .regular)
            subtitleLabel.frame = CGRect(x: 2, y: subY, width: b.width - 4, height: subH)
            let titleY = max(subY + subH - 1, b.height * (compact ? 0.27 : 0.25))
            titleLabel.frame = CGRect(x: 2, y: titleY, width: b.width - 4, height: max(14, b.height - titleY - 1))
        case .character where model.alternate != nil:
            subtitleLabel.frame = CGRect(x: b.width - 14, y: 3, width: 12, height: 12)
            titleLabel.frame = b.insetBy(dx: 2, dy: 0)
        case .character:
            // Letters sit slightly above centre, like the system keyboard.
            titleLabel.frame = b.insetBy(dx: 2, dy: 0).offsetBy(dx: 0, dy: -1)
        case .language:
            let spread: CGFloat = compact ? 13 : 16
            titleLabel.frame = CGRect(x: b.midX - spread, y: b.midY - spread, width: 20, height: 20)
            subtitleLabel.frame = CGRect(x: b.midX - 1, y: b.midY + (compact ? 0 : 1), width: 18, height: 15)
        default:
            titleLabel.frame = b.insetBy(dx: 4, dy: 0)
        }
    }
}

/// The balloon that shows an enlarged character above the pressed key.
final class KeyCalloutView: UIView {
    private let shape = CAShapeLayer()
    private let label = InkLabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
        shape.shadowOffset = CGSize(width: 0, height: 1)
        shape.shadowRadius = 2.5
        shape.shadowOpacity = 0.25
        shape.shadowColor = UIColor.black.cgColor
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `keyRect` and `container` are in the superview's coordinates. Nothing can be drawn outside of
    /// `container`, the whole keyboard: above the first row there is less room than the balloon needs,
    /// so there it reaches down over the key instead of being cut off.
    func show(text: String, keyRect k: CGRect, container: CGRect, style: KeyboardStyle) {
        let spread = min(12, k.width * 0.45)
        let bubbleH = max(44, k.height * 1.05)
        var bx = k.midX - (k.width + spread * 2) / 2
        let bw = k.width + spread * 2
        bx = min(max(bx, container.minX + 3), container.maxX - bw - 3)
        bx = min(bx, k.minX)                       // the balloon always covers the key
        let bxEnd = max(bx + bw, k.maxX)
        let top = max(k.minY - 6 - bubbleH, container.minY + 2)
        let neckTop = max(k.minY - 6, top + 44)
        let b = CGRect(x: bx, y: top, width: bxEnd - bx, height: neckTop - top)
        let neckBottom = min(max(k.minY + min(10, k.height * 0.3), neckTop + 14), k.maxY - style.keyCornerRadius)

        frame = b.union(k)
        let o = frame.origin
        let local = { (r: CGRect) in r.offsetBy(dx: -o.x, dy: -o.y) }
        let lb = local(b), lk = local(k)
        let nt = neckTop - o.y, nb = neckBottom - o.y
        let r = style.keyCornerRadius + 2
        let kr = style.keyCornerRadius

        let p = UIBezierPath()
        p.move(to: CGPoint(x: lb.minX, y: lb.minY + r))
        p.addArc(withCenter: CGPoint(x: lb.minX + r, y: lb.minY + r), radius: r, startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        p.addLine(to: CGPoint(x: lb.maxX - r, y: lb.minY))
        p.addArc(withCenter: CGPoint(x: lb.maxX - r, y: lb.minY + r), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: lb.maxX, y: nt))
        let mid = (nt + nb) / 2
        p.addCurve(to: CGPoint(x: lk.maxX, y: nb),
                   controlPoint1: CGPoint(x: lb.maxX, y: mid), controlPoint2: CGPoint(x: lk.maxX, y: mid))
        p.addLine(to: CGPoint(x: lk.maxX, y: lk.maxY - kr))
        p.addArc(withCenter: CGPoint(x: lk.maxX - kr, y: lk.maxY - kr), radius: kr, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        p.addLine(to: CGPoint(x: lk.minX + kr, y: lk.maxY))
        p.addArc(withCenter: CGPoint(x: lk.minX + kr, y: lk.maxY - kr), radius: kr, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        p.addLine(to: CGPoint(x: lk.minX, y: nb))
        p.addCurve(to: CGPoint(x: lb.minX, y: nt),
                   controlPoint1: CGPoint(x: lk.minX, y: mid), controlPoint2: CGPoint(x: lb.minX, y: mid))
        p.close()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = p.cgPath
        shape.shadowPath = p.cgPath
        shape.fillColor = style.popupFill.cgColor
        shape.strokeColor = (style.isDark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.12)).cgColor
        shape.lineWidth = 1 / max(traitCollection.displayScale, 1)
        shape.shadowOpacity = style.isDark ? 0.42 : 0.22
        CATransaction.commit()

        label.text = text
        label.textColor = style.keyText
        label.font = .systemFont(ofSize: text.count > 1 ? 24 : 34, weight: .light)
        label.frame = lb.insetBy(dx: 2, dy: 2).offsetBy(dx: 0, dy: 2)
        isHidden = false
    }

    func hide() { isHidden = true }
}
