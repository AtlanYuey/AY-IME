import UIKit

/// Replaces the keys with cursor and editing controls: arrows (held to repeat), line and
/// document start/end, 选择 in the middle (from there on the arrows choose text), and
/// copy / cut / paste / delete on the right.
final class EditPanel: UIView {
    enum Command: Equatable {
        case left, right, up, down, lineStart, lineEnd, documentStart, documentEnd
        case select, copy, cut, paste, delete, close
    }

    var onCommand: ((Command) -> Void)?
    var onFeedback: (() -> Void)?

    private var style: KeyboardStyle
    private var buttons: [(EditButton, Command)] = []

    /// Whether the arrows choose text; lights up the middle key.
    var isSelecting = false {
        didSet {
            guard isSelecting != oldValue else { return }
            buttons.first { $0.1 == .select }?.0.title = isSelecting ? "取消选择" : "选择"
            applyStyle()
        }
    }

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        let specs: [(Command, String?, String, EditButton.Kind)] = [
            (.lineStart, "arrow.left.to.line", "行首", .down),
            (.up, "chevron.up", "", .repeating),
            (.lineEnd, "arrow.right.to.line", "行尾", .down),
            (.left, "chevron.left", "", .repeating),
            (.select, "selection.pin.in.out", "选择", .down),
            (.right, "chevron.right", "", .repeating),
            (.documentStart, "arrow.up.to.line", "开头", .down),
            (.down, "chevron.down", "", .repeating),
            (.documentEnd, "arrow.down.to.line", "末尾", .down),
            (.copy, "doc.on.doc", "复制", .up),
            (.cut, "scissors", "剪切", .up),
            (.paste, "doc.on.clipboard", "粘贴", .up),
            (.delete, "delete.left", "删除", .repeating),
            (.close, "keyboard", "返回键盘", .up),
        ]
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
        let arrows: [Command] = [.left, .right, .up, .down]
        let shadow = style.hasKeyShadow ? style.keyShadow : .clear
        for (b, command) in buttons {
            if command == .select, isSelecting {
                b.apply(fill: style.accent, pressed: style.accentPressed, tint: style.accentForeground,
                        radius: style.keyCornerRadius + 4, shadow: shadow)
                continue
            }
            let fill = arrows.contains(command) ? style.letterKey : style.functionKey
            b.apply(fill: fill, pressed: style.pressed(fill), tint: style.keyText, radius: style.keyCornerRadius + 4,
                    shadow: shadow)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap = style.keyGap + 2
        let inset = UIEdgeInsets(top: style.topInset, left: style.sideInset + 4, bottom: style.bottomInset + 2,
                                 right: style.sideInset + 4)
        let area = bounds.inset(by: inset)
        let rightWidth = floor(area.width * 0.27)
        let gridWidth = area.width - rightWidth - gap * 1.5
        let rows: CGFloat = 4
        let rowHeight = (area.height - gap * (rows - 1)) / rows
        let colWidth = (gridWidth - gap * 2) / 3
        var grid = 0, side = 0
        for (b, command) in buttons {
            switch command {
            case .copy, .cut, .paste, .delete:
                b.frame = CGRect(x: area.maxX - rightWidth, y: area.minY + CGFloat(side) * (rowHeight + gap),
                                 width: rightWidth, height: rowHeight)
                side += 1
            case .close:
                b.frame = CGRect(x: area.minX, y: area.minY + 3 * (rowHeight + gap), width: gridWidth, height: rowHeight)
            default:
                let col = CGFloat(grid % 3), row = CGFloat(grid / 3)
                b.frame = CGRect(x: area.minX + col * (colWidth + gap), y: area.minY + row * (rowHeight + gap),
                                 width: colWidth, height: rowHeight)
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
                pointSize: title.isEmpty ? 20 : 15, weight: .medium))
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
        } else if bounds.width > 120 || bounds.height < 44 {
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
