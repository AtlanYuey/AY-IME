import UIKit

/// Replaces the keys with cursor and editing controls: arrows (held to repeat),
/// line and document start/end, and copy / cut / paste / delete on the right.
final class EditPanel: UIView {
    enum Command: Equatable {
        case left, right, up, down, lineStart, lineEnd, documentStart, documentEnd
        case copy, cut, paste, delete, newline, close
    }

    var onCommand: ((Command) -> Void)?
    var onFeedback: (() -> Void)?

    private var style: KeyboardStyle
    private var buttons: [(EditButton, Command)] = []

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        let specs: [(Command, String?, String, Bool)] = [
            (.lineStart, "arrow.left.to.line", "行首", false),
            (.up, "chevron.up", "", true),
            (.lineEnd, "arrow.right.to.line", "行尾", false),
            (.left, "chevron.left", "", true),
            (.newline, "return", "换行", false),
            (.right, "chevron.right", "", true),
            (.documentStart, "arrow.up.to.line", "开头", false),
            (.down, "chevron.down", "", true),
            (.documentEnd, "arrow.down.to.line", "末尾", false),
            (.copy, "doc.on.doc", "复制", false),
            (.cut, "scissors", "剪切", false),
            (.paste, "doc.on.clipboard", "粘贴", false),
            (.delete, "delete.left", "删除", true),
            (.close, "keyboard", "返回键盘", false),
        ]
        for (command, symbol, title, repeats) in specs {
            let b = EditButton(symbol: symbol, title: title, repeats: repeats)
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
        for (b, command) in buttons {
            let arrow = arrows.contains(command)
            b.apply(fill: arrow ? style.letterKey : style.functionKey, pressed: arrow ? style.functionKey : style.letterKey,
                    tint: style.keyText, radius: style.keyCornerRadius + 4, shadow: style.keyShadow)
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

/// A rounded key: repeating keys fire on touch-down and repeat while held;
/// one-shot actions (Copy/Cut/Paste/Close) fire on touch-up inside to avoid accidents.
private final class EditButton: UIControl {
    var onFire: (() -> Void)?
    private let repeats: Bool
    private let icon = UIImageView()
    private let label = UILabel()
    nonisolated(unsafe) private var timer: Timer?
    private var fill = UIColor.clear
    private var pressedFill = UIColor.clear

    init(symbol: String?, title: String, repeats: Bool) {
        self.repeats = repeats
        super.init(frame: .zero)
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = KeyboardStyle.isModernDesign ? 0.3 : 1
        if let symbol {
            icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(
                pointSize: title.isEmpty ? 20 : 15, weight: .medium))
        }
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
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
        if newWindow == nil { stop() }
    }

    func apply(fill: UIColor, pressed: UIColor, tint: UIColor, radius: CGFloat, shadow: UIColor) {
        self.fill = fill
        pressedFill = pressed
        backgroundColor = isHighlighted ? pressed : fill
        icon.tintColor = tint
        label.textColor = tint
        layer.cornerRadius = radius
        layer.shadowColor = shadow.cgColor
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: isHighlighted ? 0 : 0.15) {
                self.backgroundColor = self.isHighlighted ? self.pressedFill : self.fill
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        if label.text?.isEmpty ?? true {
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

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if repeats {
            onFire?()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.timer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.onFire?() }
                    }
                }
            }
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        stop()
        if !repeats, let touch, bounds.insetBy(dx: -16, dy: -16).contains(touch.location(in: self)) {
            onFire?()
        }
    }

    override func cancelTracking(with event: UIEvent?) { stop() }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}
