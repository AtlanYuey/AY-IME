import UIKit

/// Replaces the keys with cursor and editing controls. Left, a pad to move the caret: four arrows
/// (held to repeat) around 选择, from which on the arrows choose text; in its corners the longer
/// jumps to the start or end of the line or text. Right, a list: copy, cut, paste, delete.
final class EditPanel: UIView {
    enum Command: Equatable {
        case left, right, up, down, lineStart, lineEnd, documentStart, documentEnd
        case select, copy, cut, paste, delete, close
    }

    var onCommand: ((Command) -> Void)?
    var onFeedback: (() -> Void)?

    private var style: KeyboardStyle
    private var buttons: [(EditButton, Command)] = []
    private let pad = UIView(), list = UIView()
    private let lines = [UIView(), UIView(), UIView()]

    /// Whether the arrows choose text; lights up the middle of the pad.
    var isSelecting = false {
        didSet {
            guard isSelecting != oldValue else { return }
            buttons.first { $0.1 == .select }?.0.title = isSelecting ? "取消" : "选择"
            applyStyle()
        }
    }

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        let specs: [(Command, String?, String, EditButton.Look, EditButton.Kind)] = [
            (.lineStart, "arrow.left.to.line", "行首", .corner, .down),
            (.up, "chevron.up", "", .arrow, .repeating),
            (.lineEnd, "arrow.right.to.line", "行尾", .corner, .down),
            (.left, "chevron.left", "", .arrow, .repeating),
            (.select, nil, "选择", .disc, .down),
            (.right, "chevron.right", "", .arrow, .repeating),
            (.documentStart, "arrow.up.to.line", "开头", .corner, .down),
            (.down, "chevron.down", "", .arrow, .repeating),
            (.documentEnd, "arrow.down.to.line", "末尾", .corner, .down),
            (.copy, "doc.on.doc", "复制", .row, .up),
            (.cut, "scissors", "剪切", .row, .up),
            (.paste, "doc.on.clipboard", "粘贴", .row, .up),
            (.delete, "delete.left", "删除", .row, .repeating),
            (.close, "keyboard.chevron.compact.down", "返回键盘", .key, .up),
        ]
        for card in [pad, list] {
            card.layer.cornerCurve = .continuous
            card.layer.shadowOffset = CGSize(width: 0, height: 1)
            card.layer.shadowRadius = 0
            card.isUserInteractionEnabled = false
            addSubview(card)
        }
        for (command, symbol, title, look, kind) in specs {
            let b = EditButton(symbol: symbol, title: title, look: look, kind: kind)
            b.onFire = { [weak self] in
                self?.onFeedback?()
                self?.onCommand?(command)
            }
            b.accessibilityLabel = title.isEmpty ? Self.name(command) : title
            addSubview(b)
            buttons.append((b, command))
        }
        for line in lines {
            line.isUserInteractionEnabled = false
            addSubview(line)
        }
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func name(_ c: Command) -> String {
        switch c {
        case .left: "光标左移"
        case .right: "光标右移"
        case .up: "光标上移"
        case .down: "光标下移"
        default: ""
        }
    }

    func update(style: KeyboardStyle) {
        guard style != self.style else { return }
        self.style = style
        applyStyle()
        setNeedsLayout()
    }

    private var cardRadius: CGFloat { style.keyCornerRadius + 8 }

    private func applyStyle() {
        let shadow = style.hasKeyShadow ? style.keyShadow : .clear
        for card in [pad, list] {
            card.backgroundColor = style.letterKey
            card.layer.cornerRadius = cardRadius
            card.layer.shadowColor = shadow.cgColor
            card.layer.shadowOpacity = KeyboardStyle.isModernDesign ? 0.3 : 1
        }
        lines.forEach { $0.backgroundColor = style.separator }
        for (b, command) in buttons {
            switch command {
            case .left, .right, .up, .down:
                b.apply(fill: .clear, pressed: style.highlightFill, tint: style.accentText, radius: style.keyCornerRadius + 4)
            case .select:
                b.apply(fill: isSelecting ? style.accent : style.highlightFill,
                        pressed: isSelecting ? style.accentPressed : style.accent.withAlphaComponent(style.isDark ? 0.5 : 0.3),
                        tint: isSelecting ? style.accentForeground : style.accentText, radius: nil)
            case .lineStart, .lineEnd, .documentStart, .documentEnd:
                b.apply(fill: .clear, pressed: style.pressedCandidate, tint: style.secondaryText, radius: style.keyCornerRadius + 4)
            case .close:
                b.apply(fill: style.functionKey, pressed: style.pressed(style.functionKey), tint: style.keyText,
                        radius: style.keyCornerRadius + 2, shadow: shadow)
            default:
                b.apply(fill: .clear, pressed: style.pressedCandidate, tint: style.keyText, radius: style.keyCornerRadius + 4)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap = style.keyGap + 1.5
        let area = bounds.inset(by: UIEdgeInsets(top: style.topInset, left: style.sideInset, bottom: style.bottomInset + 1,
                                                 right: style.sideInset))
        let closeHeight = min(42, area.height * 0.18)
        let height = area.height - closeHeight - gap
        pad.frame = CGRect(x: area.minX, y: area.minY, width: floor((area.width - gap) * 0.62), height: height)
        list.frame = CGRect(x: pad.frame.maxX + gap, y: area.minY, width: area.maxX - pad.frame.maxX - gap, height: height)
        for card in [pad, list] {
            card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: cardRadius).cgPath
        }

        // The pad: a cross as wide as its middle; the corners take what is left.
        let inner = pad.frame.insetBy(dx: 5, dy: 5)
        let middle = CGSize(width: min(inner.width * 0.38, 96), height: inner.height * 0.36)
        let columns = [inner.minX, inner.midX - middle.width / 2, inner.midX + middle.width / 2, inner.maxX]
        let rows = [inner.minY, inner.midY - middle.height / 2, inner.midY + middle.height / 2, inner.maxY]
        let rowHeight = height / 4
        var grid = 0, row = 0
        for (b, command) in buttons {
            switch command {
            case .copy, .cut, .paste, .delete:
                b.frame = CGRect(x: list.frame.minX, y: list.frame.minY + rowHeight * CGFloat(row), width: list.frame.width, height: rowHeight)
                    .insetBy(dx: 4, dy: 3)
                if row > 0 {
                    let line = 1 / max(traitCollection.displayScale, 1)
                    lines[row - 1].frame = CGRect(x: list.frame.minX + 14, y: list.frame.minY + rowHeight * CGFloat(row) - line / 2,
                                                  width: list.frame.width - 28, height: line)
                }
                row += 1
            case .close:
                b.frame = CGRect(x: area.minX, y: area.maxY - closeHeight, width: area.width, height: closeHeight)
            default:
                let (x, y) = (grid % 3, grid / 3)
                b.frame = CGRect(x: columns[x], y: rows[y], width: columns[x + 1] - columns[x], height: rows[y + 1] - rows[y])
                if command == .select {   // round
                    let side = min(b.frame.width, b.frame.height + 8, 66)
                    b.frame = CGRect(x: b.frame.midX - side / 2, y: b.frame.midY - side / 2, width: side, height: side)
                }
                grid += 1
            }
        }
    }
}

/// A button of the panel. It handles its touches itself instead of being a `UIControl`: every finger that
/// lands counts, also a second one while the first is still down.
private final class EditButton: UIView {
    enum Kind {
        case down         // acts as soon as it is touched
        case repeating    // the same, and again while held
        case up           // acts when the finger leaves it: copying, pasting, closing
    }

    enum Look {
        case arrow, disc      // only the sign; only the title, in a circle
        case corner           // both, small, the title below
        case row, key         // side by side: at the left, in the middle
    }

    var onFire: (() -> Void)?
    var title: String {
        didSet {
            label.text = title
            accessibilityLabel = title
            setNeedsLayout()
        }
    }
    private let kind: Kind
    private let look: Look
    private var radius: CGFloat?
    private let icon = UIImageView()
    private let label = UILabel()
    nonisolated(unsafe) private var timer: Timer?
    private var repeats = 0
    private var fingers = Set<ObjectIdentifier>()
    private var fill = UIColor.clear
    private var pressedFill = UIColor.clear

    init(symbol: String?, title: String, look: Look, kind: Kind) {
        self.kind = kind
        self.look = look
        self.title = title
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = KeyboardStyle.isModernDesign ? 0.3 : 1
        let (size, weight): (CGFloat, UIImage.SymbolWeight) = switch look {
        case .arrow: (23, .semibold)
        case .corner: (14, .regular)
        default: (16, .regular)
        }
        if let symbol {
            icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
        }
        icon.contentMode = .center
        addSubview(icon)
        label.text = title
        label.font = switch look {
        case .corner: .systemFont(ofSize: 11)
        case .disc: .systemFont(ofSize: 15, weight: .medium)
        default: .systemFont(ofSize: 15.5)
        }
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    deinit {
        timer?.invalidate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { fingers.removeAll(); changed() }
    }

    override func accessibilityActivate() -> Bool {
        onFire?()
        return true
    }

    /// Without a radius: round.
    func apply(fill: UIColor, pressed: UIColor, tint: UIColor, radius: CGFloat?, shadow: UIColor = .clear) {
        self.radius = radius
        self.fill = fill
        pressedFill = pressed
        backgroundColor = fingers.isEmpty ? fill : pressed
        icon.tintColor = tint
        label.textColor = tint
        layer.shadowColor = shadow.cgColor
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerCurve = radius == nil ? .circular : .continuous
        layer.cornerRadius = radius ?? bounds.height / 2
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        let text = label.intrinsicContentSize
        switch look {
        case .arrow:
            icon.frame = bounds
        case .disc:
            label.frame = bounds
        case .corner:
            if bounds.height < 42 {
                icon.frame = CGRect(x: bounds.midX - 20 - text.width / 2 + 8, y: 0, width: 18, height: bounds.height)
                label.frame = CGRect(x: icon.frame.maxX + 3, y: 0, width: text.width, height: bounds.height)
            } else {
                icon.frame = CGRect(x: 0, y: bounds.midY - 18, width: bounds.width, height: 18)
                label.frame = CGRect(x: 0, y: bounds.midY + 3, width: bounds.width, height: 14)
            }
        case .row, .key:
            // The titles of a list begin at the same place.
            let sign: CGFloat = 24, space: CGFloat = look == .row ? 10 : 7
            let whole = sign + space + min(text.width, bounds.width - sign - space - 8)
            icon.frame = CGRect(x: (bounds.width - whole) / 2, y: 0, width: sign, height: bounds.height)
            label.frame = CGRect(x: icon.frame.maxX + space, y: 0, width: whole - sign - space, height: bounds.height)
        }
    }

    // MARK: touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            fingers.insert(ObjectIdentifier(touch))
            if kind != .up { onFire?() }
        }
        changed()
        if kind == .repeating { startRepeating() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where fingers.remove(ObjectIdentifier(touch)) != nil {
            if kind == .up, bounds.insetBy(dx: -16, dy: -16).contains(touch.location(in: self)) { onFire?() }
        }
        changed()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touches.forEach { fingers.remove(ObjectIdentifier($0)) }
        changed()
    }

    private func changed() {
        let pressed = !fingers.isEmpty
        if !pressed { stop() }
        let color = pressed ? pressedFill : fill
        if pressed {
            layer.removeAllAnimations()
            backgroundColor = color
        } else {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.backgroundColor = color
            }
        }
    }

    private func startRepeating() {
        stop()
        repeats = 0
        schedule(after: 0.3)
    }

    private func schedule(after delay: TimeInterval) {
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.fingers.isEmpty else { return }
                self.repeats += 1
                self.onFire?()
                self.schedule(after: self.repeats < 12 ? 0.065 : 0.035)
            }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}
