import UIKit

/// Replaces the keys with cursor and editing controls on two cards. Left, 移动光标: a cross of
/// coloured arrows (held to repeat) around 选择 (from there on the arrows choose text), and in its
/// corners, without a key cap, the longer jumps to the start or end of the line or text. Right,
/// 编辑文字: copy, cut, paste, delete.
final class EditPanel: UIView {
    enum Command: Equatable {
        case left, right, up, down, lineStart, lineEnd, documentStart, documentEnd
        case select, copy, cut, paste, delete, close
    }

    var onCommand: ((Command) -> Void)?
    var onFeedback: (() -> Void)?

    private var style: KeyboardStyle
    private var buttons: [(EditButton, Command)] = []
    private let cards = [UIView(), UIView()]
    private let captions = [InkLabel(), InkLabel()]

    /// Whether the arrows choose text; lights up the middle key.
    var isSelecting = false {
        didSet {
            guard isSelecting != oldValue else { return }
            buttons.first { $0.1 == .select }?.0.title = isSelecting ? "取消" : "选择"
            captions[0].text = isSelecting ? "移动光标，选中经过的文字" : "移动光标"
            applyStyle()
        }
    }

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        let specs: [(Command, String?, String, EditButton.Kind)] = [
            (.lineStart, "arrow.left.to.line", "行首", .down),
            (.up, "arrowtriangle.up.fill", "", .repeating),
            (.lineEnd, "arrow.right.to.line", "行尾", .down),
            (.left, "arrowtriangle.left.fill", "", .repeating),
            (.select, "selection.pin.in.out", "选择", .down),
            (.right, "arrowtriangle.right.fill", "", .repeating),
            (.documentStart, "arrow.up.to.line", "开头", .down),
            (.down, "arrowtriangle.down.fill", "", .repeating),
            (.documentEnd, "arrow.down.to.line", "末尾", .down),
            (.copy, "doc.on.doc", "复制", .up),
            (.cut, "scissors", "剪切", .up),
            (.paste, "doc.on.clipboard", "粘贴", .up),
            (.delete, "delete.left", "删除", .repeating),
            (.close, "keyboard", "返回键盘", .up),
        ]
        for card in cards {
            card.layer.cornerCurve = .continuous
            card.isUserInteractionEnabled = false
            addSubview(card)
        }
        for (label, text) in zip(captions, ["移动光标", "编辑文字"]) {
            label.text = text
            label.font = .systemFont(ofSize: 10.5, weight: .regular)
            addSubview(label)
        }
        for (command, symbol, title, kind) in specs {
            let b = EditButton(symbol: symbol, title: title, kind: kind)
            b.onFire = { [weak self] in
                self?.onFeedback?()
                self?.onCommand?(command)
            }
            b.accessibilityLabel = title.isEmpty ? Self.name(command) : title
            addSubview(b)
            buttons.append((b, command))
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
    }

    private func applyStyle() {
        for card in cards {
            card.backgroundColor = style.isDark ? UIColor(white: 1, alpha: 0.06) : UIColor(white: 0, alpha: 0.05)
            card.layer.cornerRadius = style.keyCornerRadius + 8
        }
        captions.forEach { $0.textColor = style.secondaryText }
        let shadow = style.hasKeyShadow ? style.keyShadow : .clear
        for (b, command) in buttons {
            if command == .select, isSelecting {
                b.apply(fill: style.accent, pressed: style.accentPressed, tint: style.accentForeground,
                        radius: style.keyCornerRadius + 4, shadow: shadow)
                continue
            }
            let radius = style.keyCornerRadius + 4
            switch command {
            case .left, .right, .up, .down:
                b.apply(fill: style.accent.withAlphaComponent(style.isDark ? 0.3 : 0.16),
                        pressed: style.accent.withAlphaComponent(style.isDark ? 0.55 : 0.36), tint: style.accentText, radius: radius,
                        shadow: .clear)
            case .lineStart, .lineEnd, .documentStart, .documentEnd:
                b.apply(fill: .clear, pressed: style.pressedCandidate, tint: style.keyText.withAlphaComponent(0.72), radius: radius,
                        shadow: .clear)
            default:
                b.apply(fill: style.letterKey, pressed: style.pressed(style.letterKey), tint: style.keyText, radius: radius, shadow: shadow)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap = style.keyGap + 1.5
        let area = bounds.inset(by: UIEdgeInsets(top: style.topInset, left: style.sideInset + 2, bottom: style.bottomInset + 1,
                                                 right: style.sideInset + 2))
        let compact = area.height < 190
        let closeHeight = min(42, area.height * 0.17)
        let height = area.height - closeHeight - gap
        let move = CGRect(x: area.minX, y: area.minY, width: floor((area.width - gap - 1) * 0.62), height: height)
        let work = CGRect(x: move.maxX + gap + 1, y: area.minY, width: area.maxX - move.maxX - gap - 1, height: height)
        cards[0].frame = move
        cards[1].frame = work
        let caption: CGFloat = compact ? 0 : 17
        for (label, card) in zip(captions, [move, work]) {
            label.isHidden = compact
            label.frame = CGRect(x: card.minX + 11, y: card.minY + 4, width: card.width - 22, height: caption - 3)
        }
        func cell(_ card: CGRect, _ index: Int, columns: Int, rows: Int) -> CGRect {
            let inner = CGRect(x: card.minX + gap, y: card.minY + max(caption + 2, gap), width: card.width - 2 * gap,
                               height: card.height - max(caption + 2, gap) - gap)
            let w = (inner.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            let h = (inner.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            return CGRect(x: inner.minX + CGFloat(index % columns) * (w + gap), y: inner.minY + CGFloat(index / columns) * (h + gap),
                          width: w, height: h)
        }
        var grid = 0, side = 0
        for (b, command) in buttons {
            switch command {
            case .copy, .cut, .paste, .delete:
                b.frame = cell(work, side, columns: 2, rows: 2)
                side += 1
            case .close:
                b.frame = CGRect(x: area.minX, y: area.maxY - closeHeight, width: area.width, height: closeHeight)
            default:
                b.frame = cell(move, grid, columns: 3, rows: 3)
                grid += 1
            }
        }
    }
}

/// A rounded key. It handles its touches itself instead of being a `UIControl`: every finger that
/// lands counts, also a second one while the first is still down.
private final class EditButton: UIView {
    enum Kind {
        case down         // acts as soon as it is touched
        case repeating    // the same, and again while held
        case up           // acts when the finger leaves it: copying, pasting, closing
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
    private let icon = UIImageView()
    private let label = UILabel()
    nonisolated(unsafe) private var timer: Timer?
    private var repeats = 0
    private var fingers = Set<ObjectIdentifier>()
    private var fill = UIColor.clear
    private var pressedFill = UIColor.clear

    init(symbol: String?, title: String, kind: Kind) {
        self.kind = kind
        self.title = title
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = KeyboardStyle.isModernDesign ? 0.3 : 1
        if let symbol {
            icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(
                pointSize: title.isEmpty ? 19 : 15, weight: .medium))
        }
        icon.contentMode = .center
        addSubview(icon)
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .regular)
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

    func apply(fill: UIColor, pressed: UIColor, tint: UIColor, radius: CGFloat, shadow: UIColor) {
        self.fill = fill
        pressedFill = pressed
        backgroundColor = fingers.isEmpty ? fill : pressed
        icon.tintColor = tint
        label.textColor = tint
        layer.cornerRadius = radius
        layer.shadowColor = shadow.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        if title.isEmpty {
            icon.frame = bounds
            label.frame = .zero
        } else if bounds.width > 120 || bounds.height < 52 {
            // Wide or landscape-height key: icon and title side by side.
            let w = min(bounds.width - 28, label.intrinsicContentSize.width)
            let iconW: CGFloat = 18
            let gap: CGFloat = 4
            let total = iconW + gap + w
            icon.frame = CGRect(x: (bounds.width - total) / 2, y: 0, width: iconW, height: bounds.height)
            label.frame = CGRect(x: icon.frame.maxX + gap, y: 0, width: w, height: bounds.height)
        } else {
            icon.frame = CGRect(x: 0, y: bounds.height / 2 - 19, width: bounds.width, height: 22)
            label.frame = CGRect(x: 2, y: bounds.height / 2 + 4, width: bounds.width - 4, height: 16)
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
