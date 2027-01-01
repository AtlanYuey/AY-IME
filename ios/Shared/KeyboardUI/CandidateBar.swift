import UIKit

/// Top strip of the keyboard. While typing it shows the pinyin being composed (unless that is in
/// the text field) and a horizontally scrolling candidate row; after a word the words that often
/// follow it, and above the number keypad punctuation, in the same row; otherwise a toolbar: the
/// app mark, which opens the settings, round buttons (layout, 繁/简, translation, clipboard overview, text editing) and a button
/// that hides the keyboard.
final class CandidateBar: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    enum ToolbarItem { case settings, toggleLayout, traditional, translate, clipboard, edit, dismiss, suggestion, dismissSuggestion }

    var onSelect: ((Int) -> Void)?
    var onSelectNextWord: ((String) -> Void)?
    var onSelectSymbol: ((String) -> Void)?
    var onDismissNextWords: (() -> Void)?
    var onPress: (() -> Void)?                    // feedback: a finger rests on a candidate
    var onTouch: (() -> Void)?                    // a finger lands on the candidates, before it counts
    var onExpand: (() -> Void)?
    var onLoadMore: (() -> Void)?
    var onDeleteCandidate: ((Int) -> Void)?
    var onToolbar: ((ToolbarItem) -> Void)?

    private var style: KeyboardStyle
    private var showPinyin = true
    var toolbarAlignment: AYSettings.ToolbarAlignment = .center {
        didSet { if toolbarAlignment != oldValue { setNeedsLayout() } }
    }
    private(set) var candidates: [RimeCandidateItem] = []
    private var highlighted = 0
    private var composing = false
    private var suggesting = false                // `candidates` are words that may follow, or symbols
    private var symbolic = false                  // … symbols
    var showsCandidates: Bool { composing || suggesting }
    private var taps: TapTracker!
    private var pressedItem: Int?
    private var lastInput = ""
    private var hasMoreCandidates = false
    private var lastCollectionSize = CGSize.zero

    private let preeditLabel = UILabel()
    private let flow: UICollectionViewFlowLayout
    private let collection: UICollectionView
    private let expandButton = UIButton(type: .system)
    private let expandSeparator = UIView()
    private let toolbar = UIView()
    private let logo = RoundToolButton()
    private let layoutButton = RoundToolButton()
    private let traditionalButton = RoundToolButton()
    private let translateButton = RoundToolButton()
    private let clipboardButton = RoundToolButton()
    private let editButton = RoundToolButton()
    private let dismissButton = RoundToolButton()
    private let messageLabel = UILabel()
    private let chip = UIButton(type: .system)
    private let chipDismiss = UIButton(type: .system)
    private var hasMessage = false
    private var hasChip = false

    static let preeditHeight: CGFloat = 17
    static let toolSize: CGFloat = 32

    /// The box behind a candidate, sized by the characters: the line height differs a lot between fonts.
    static func boxHeight(_ font: UIFont) -> CGFloat { (font.pointSize * 1.62).rounded() }

    /// No more than what is in it: the room belongs to the app above the keyboard.
    static func preferredHeight(style: KeyboardStyle, showPinyin: Bool) -> CGFloat {
        let box = boxHeight(style.candidateFont)
        return showPinyin ? max(toolSize + 8, preeditHeight + box + 3) : max(toolSize, box) + 8
    }

    init(style: KeyboardStyle) {
        self.style = style
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        flow = layout
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        collection.keepEdgesSharp()

        preeditLabel.lineBreakMode = .byTruncatingHead
        addSubview(preeditLabel)

        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.alwaysBounceHorizontal = true
        collection.allowsSelection = false   // see TapTracker
        taps = TapTracker(on: self, scroll: collection, vertical: false)
        taps.item = { [weak self] p in self?.item(at: p) }
        taps.onTouch = { [weak self] in
            guard let self, self.showsCandidates else { return }
            self.onTouch?()
        }
        taps.onHighlight = { [weak self] item in self?.showPressed(item) }
        taps.onPress = { [weak self] in self?.onPress?() }
        taps.onSelect = { [weak self] item in self?.select(item) }
        collection.dataSource = self
        collection.delegate = self
        collection.register(CandidateCell.self, forCellWithReuseIdentifier: CandidateCell.reuseID)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.6
        collection.addGestureRecognizer(longPress)
        addSubview(collection)

        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        addSubview(expandSeparator)
        addSubview(expandButton)

        logo.setMark()
        logo.accessibilityLabel = "打开设置"
        logo.addTarget(self, action: #selector(logoTapped), for: .touchUpInside)
        layoutButton.setSymbol("square.grid.3x3")
        layoutButton.accessibilityLabel = "切换九键或全键盘"
        layoutButton.addTarget(self, action: #selector(layoutTapped), for: .touchUpInside)
        traditionalButton.setText("繁")
        traditionalButton.accessibilityLabel = "繁体输出"
        traditionalButton.addTarget(self, action: #selector(traditionalTapped), for: .touchUpInside)
        translateButton.setText("译")
        translateButton.accessibilityLabel = "AI 翻译"
        translateButton.addTarget(self, action: #selector(translateTapped), for: .touchUpInside)
        clipboardButton.setSymbol("list.clipboard")
        clipboardButton.accessibilityLabel = "剪贴板"
        clipboardButton.addTarget(self, action: #selector(clipboardTapped), for: .touchUpInside)
        editButton.setSymbol("character.cursor.ibeam")
        editButton.accessibilityLabel = "文字编辑"
        editButton.addTarget(self, action: #selector(editTapped), for: .touchUpInside)
        dismissButton.setSymbol("chevron.down")
        dismissButton.accessibilityLabel = "收起键盘"
        dismissButton.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)

        messageLabel.font = .systemFont(ofSize: 13, weight: .regular)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 2
        messageLabel.adjustsFontSizeToFitWidth = true
        messageLabel.minimumScaleFactor = 0.8
        messageLabel.isHidden = true

        var chipConfig = UIButton.Configuration.filled()
        chipConfig.cornerStyle = .capsule
        chipConfig.image = UIImage(systemName: "doc.on.clipboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        chipConfig.imagePadding = 6
        chipConfig.titleLineBreakMode = .byTruncatingTail
        chipConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        chipConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 14, weight: .regular)
            return a
        }
        chip.configuration = chipConfig
        chip.addTarget(self, action: #selector(chipTapped), for: .touchUpInside)
        chip.isHidden = true

        chipDismiss.setImage(UIImage(systemName: "xmark.circle.fill",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        chipDismiss.accessibilityLabel = "忽略粘贴建议"
        chipDismiss.addTarget(self, action: #selector(chipDismissTapped), for: .touchUpInside)
        chipDismiss.isHidden = true

        for v in [logo, layoutButton, traditionalButton, translateButton, clipboardButton, editButton, messageLabel, chip, chipDismiss, dismissButton] as [UIView] {
            toolbar.addSubview(v)
        }
        addSubview(toolbar)

        applyStyle()
        updateVisibility(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: updates

    func update(style: KeyboardStyle, showPinyin: Bool) {
        let changed = style != self.style || showPinyin != self.showPinyin
        self.style = style
        self.showPinyin = showPinyin
        if changed {
            applyStyle()
            updateVisibility(animated: false)
            collection.reloadData()
            setNeedsLayout()
        }
    }

    /// `highlighted`: the one of `nextWords` that the space bar takes.
    func update(snapshot: RimeSnapshot, nextWords: [String] = [], symbols: [String] = [], highlighted: Int = -1) {
        let was = (composing, suggesting, symbolic)
        var snapshot = snapshot
        composing = snapshot.isComposing
        symbolic = !composing && !symbols.isEmpty
        suggesting = symbolic || (!composing && !nextWords.isEmpty)
        if suggesting {
            snapshot.candidates = (symbolic ? symbols : nextWords).enumerated().map { RimeCandidateItem(index: $0.offset, text: $0.element, comment: "") }
            snapshot.highlighted = symbolic ? -1 : highlighted
            snapshot.hasMoreCandidates = false
        }
        hasMoreCandidates = snapshot.hasMoreCandidates
        preeditLabel.text = snapshot.preedit
        let isAppend = snapshot.input == lastInput
            && !candidates.isEmpty
            && snapshot.candidates.count > candidates.count
            && snapshot.candidates.prefix(candidates.count).elementsEqual(candidates)
        lastInput = snapshot.input
        if snapshot.candidates != candidates || snapshot.highlighted != self.highlighted {
            let listChanged = snapshot.candidates != candidates
            candidates = snapshot.candidates
            self.highlighted = snapshot.highlighted
            if listChanged && !isAppend { taps.listChanged() }
            collection.reloadData()
            if listChanged && !isAppend { collection.setContentOffset(.zero, animated: false) }
        }
        if was != (composing, suggesting, symbolic) { updateVisibility(animated: true) }
        setNeedsLayout()
    }

    /// `message` replaces the round buttons (setup problems); `suggestion` is text just
    /// copied on another device, offered as a one-tap paste.
    func setToolbar(t9: Bool, traditional: Bool, translating: Bool, editing: Bool, clipboardOpen: Bool,
                    message: String?, suggestion: String? = nil) {
        layoutButton.setSymbol(t9 ? "keyboard" : "square.grid.3x3")
        layoutButton.accessibilityLabel = t9 ? "切换到全键盘" : "切换到九键"
        traditionalButton.isOn = traditional
        traditionalButton.accessibilityValue = traditional ? "开" : "关"
        translateButton.isOn = translating
        translateButton.accessibilityValue = translating ? "开" : "关"
        editButton.isOn = editing
        clipboardButton.isOn = clipboardOpen
        messageLabel.text = message
        hasMessage = message != nil
        hasChip = false
        if message == nil, let suggestion, !suggestion.isEmpty, !editing {
            let flat = suggestion.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            chip.configuration?.title = String(flat.prefix(40))
            chip.accessibilityLabel = "粘贴另一台设备上复制的：\(flat.prefix(80))"
            hasChip = true
        }
        messageLabel.isHidden = !hasMessage
        chip.isHidden = !hasChip
        chipDismiss.isHidden = !hasChip
        for b in [layoutButton, traditionalButton, translateButton, clipboardButton, editButton] { b.isHidden = hasMessage || hasChip }
        setNeedsLayout()
    }

    private func applyStyle() {
        preeditLabel.font = style.preeditFont
        preeditLabel.textColor = style.secondaryText
        expandButton.tintColor = style.keyText
        expandSeparator.backgroundColor = style.separator
        for b in [logo, layoutButton, traditionalButton, translateButton, clipboardButton, editButton, dismissButton] {
            b.apply(style: style)
        }
        messageLabel.textColor = style.secondaryText
        chip.configuration?.baseBackgroundColor = style.highlightFill
        chip.configuration?.baseForegroundColor = style.keyText
        chipDismiss.tintColor = style.secondaryText
    }

    private func updateVisibility(animated: Bool) {
        let shows = showsCandidates
        let apply = {
            self.toolbar.alpha = shows ? 0 : 1
            self.collection.alpha = shows ? 1 : 0
            self.preeditLabel.alpha = self.composing && self.showPinyin ? 1 : 0
            self.expandButton.alpha = shows ? 1 : 0
            self.expandSeparator.alpha = shows ? 1 : 0
        }
        toolbar.isUserInteractionEnabled = !shows
        collection.isUserInteractionEnabled = shows
        expandButton.isUserInteractionEnabled = shows
        if shows {
            expandButton.setImage(UIImage(systemName: suggesting ? "xmark" : "chevron.down",
                                          withConfiguration: UIImage.SymbolConfiguration(pointSize: suggesting ? 13 : 15, weight: .medium)),
                                  for: .normal)
            expandButton.accessibilityLabel = symbolic ? "关闭标点" : (suggesting ? "关闭联想" : "展开候选")
        }
        if animated {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let expandWidth: CGFloat = 46
        // The keys begin a little below the bar: that space counts too, or a single row looks
        // pushed up, with more room below it than above.
        let below = style.topInset
        let top = (showPinyin && composing) ? Self.preeditHeight : below
        preeditLabel.frame = CGRect(x: 14, y: 1, width: max(0, b.width - 28), height: Self.preeditHeight - 1)
        let newCollectionFrame = CGRect(x: 0, y: top, width: max(0, b.width - expandWidth), height: max(0, b.height - top))
        collection.frame = newCollectionFrame
        expandButton.frame = CGRect(x: b.width - expandWidth, y: top, width: expandWidth, height: max(0, b.height - top))
        let hair = 1 / max(traitCollection.displayScale, 1)
        expandSeparator.frame = CGRect(x: b.width - expandWidth, y: top + 10, width: hair, height: max(0, b.height - top - 20))
        if newCollectionFrame.size != lastCollectionSize {
            lastCollectionSize = newCollectionFrame.size
            flow.invalidateLayout()
        }

        toolbar.frame = b.offsetBy(dx: 0, dy: below / 2)
        let edge: CGFloat = 10
        let buttons = [layoutButton, traditionalButton, translateButton, clipboardButton, editButton]
        let available = max(0, b.width - edge * 2 - 2 * Self.toolSize - 2 * 10)
        let size = min(Self.toolSize, max(28, floor((available - CGFloat(buttons.count - 1) * 4) / CGFloat(buttons.count))))
        let y = (b.height - Self.toolSize) / 2
        let btnY = (b.height - size) / 2
        logo.frame = CGRect(x: edge, y: y, width: Self.toolSize, height: Self.toolSize)
        dismissButton.frame = CGRect(x: b.width - edge - Self.toolSize, y: y, width: Self.toolSize, height: Self.toolSize)

        let start = logo.frame.maxX + 10
        let end = dismissButton.frame.minX - 10
        let rawSpacing = (end - start - CGFloat(buttons.count) * size) / CGFloat(max(buttons.count, 1))
        let spacing = min(12, max(4, rawSpacing))   // one group, wherever it stands
        let group = CGFloat(buttons.count) * size + CGFloat(buttons.count - 1) * spacing
        var x: CGFloat
        switch toolbarAlignment {
        case .leading: x = start
        case .center: x = (b.width - group) / 2
        case .trailing: x = end - group
        }
        x = max(start, min(x, end - group))
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: x + CGFloat(i) * (size + spacing), y: btnY, width: size, height: size)
        }
        let middle = CGRect(x: start, y: 0, width: max(0, end - start), height: b.height)
        messageLabel.frame = middle
        let dismissW: CGFloat = 28
        let maxChipW = max(0, middle.width - dismissW - 4)
        let chipSize = chip.sizeThatFits(CGSize(width: maxChipW, height: 34))
        let chipWidth = min(maxChipW, chipSize.width)
        chip.frame = CGRect(x: middle.minX, y: (b.height - 34) / 2, width: chipWidth, height: 34)
        chipDismiss.frame = CGRect(x: chip.frame.maxX + 2, y: (b.height - dismissW) / 2, width: dismissW, height: dismissW)
    }

    // MARK: collection

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CandidateCell.reuseID, for: indexPath) as! CandidateCell
        let c = candidates[indexPath.item]
        cell.configure(text: c.text, font: style.candidateFont, style: style,
                       highlighted: c.index == highlighted)
        cell.isPressed = indexPath.item == pressedItem
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if hasMoreCandidates && indexPath.item >= candidates.count - 8 {
            onLoadMore?()
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let text = candidates[indexPath.item].text as NSString
        let w = ceil(text.size(withAttributes: [.font: style.candidateFont]).width)
        return CGSize(width: symbolic ? max(41, w + 18) : max(42, w + 24), height: max(1, collectionView.bounds.height))
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { taps.scrolled() }

    // MARK: taps

    /// The candidate at a place in the bar; everything above and below it belongs to it, too.
    private func item(at p: CGPoint) -> Int? {
        guard showsCandidates, !candidates.isEmpty, bounds.contains(p) else { return nil }
        layoutIfNeeded()
        collection.layoutIfNeeded()
        guard p.x < collection.frame.maxX else { return nil }
        let place = CGPoint(x: max(convert(p, to: collection).x, flow.sectionInset.left + 1), y: collection.bounds.midY)
        guard let item = collection.indexPathForItem(at: place)?.item, item < candidates.count else { return nil }
        return item
    }

    /// Nothing lies at this place in the bar that a finger could press.
    func isFree(at p: CGPoint) -> Bool {
        if showsCandidates { return p.x < collection.frame.maxX && item(at: p) == nil }
        return !(toolbar.hitTest(convert(p, to: toolbar), with: nil) is UIControl)
    }

    /// A key was pressed: the word another finger still rests on comes first.
    func finishTap() { taps.finish() }

    private func showPressed(_ item: Int?) {
        guard item != pressedItem else { return }
        for (i, on) in [(pressedItem, false), (item, true)] {
            guard let i, let cell = collection.cellForItem(at: IndexPath(item: i, section: 0)) as? CandidateCell else { continue }
            cell.isPressed = on
        }
        pressedItem = item
    }

    private func select(_ item: Int) {
        guard item < candidates.count else { return }
        let c = candidates[item]
        if symbolic { onSelectSymbol?(c.text) } else if suggesting { onSelectNextWord?(c.text) } else { onSelect?(c.index) }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, composing else { return }
        let p = gesture.location(in: collection)
        guard let indexPath = collection.indexPathForItem(at: p), indexPath.item < candidates.count else { return }
        taps.drop()
        onDeleteCandidate?(candidates[indexPath.item].index)
    }

    @objc private func expandTapped() { if suggesting { onDismissNextWords?() } else { onExpand?() } }
    @objc private func logoTapped() { onToolbar?(.settings) }
    @objc private func layoutTapped() { onToolbar?(.toggleLayout) }
    @objc private func traditionalTapped() { onToolbar?(.traditional) }
    @objc private func dismissTapped() { onToolbar?(.dismiss) }
    @objc private func translateTapped() { onToolbar?(.translate) }
    @objc private func clipboardTapped() { onToolbar?(.clipboard) }
    @objc private func editTapped() { onToolbar?(.edit) }
    @objc private func chipTapped() { onToolbar?(.suggestion) }
    @objc private func chipDismissTapped() { onToolbar?(.dismissSuggestion) }
}

/// A circular toolbar button with an SF Symbol, a single character or the app's mark; filled
/// with the accent colour while its feature is on.
final class RoundToolButton: UIControl {
    private let icon = UIImageView()
    private let label = UILabel()
    private var mark: AppMark?
    private var style: KeyboardStyle?

    var isOn = false { didSet { if isOn != oldValue { refresh(animated: true) } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 16, weight: .medium)
        label.isUserInteractionEnabled = false
        addSubview(icon)
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setSymbol(_ name: String) {
        icon.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        label.text = nil
    }

    func setText(_ text: String) {
        label.text = text
        icon.image = nil
    }

    func setMark() {
        let mark = AppMark()
        self.mark = mark
        addSubview(mark)
    }

    func apply(style: KeyboardStyle) {
        self.style = style
        mark?.tint = style.isDark ? UIColor(white: 0.95, alpha: 1) : UIColor(white: 0.15, alpha: 1)
        refresh(animated: false)
    }

    private func refresh(animated: Bool) {
        guard let style else { return }
        let base = style.isDark ? UIColor(white: 1, alpha: 0.13) : UIColor(white: 0, alpha: 0.07)
        let pressed = style.isDark ? UIColor(white: 1, alpha: 0.24) : UIColor(white: 0, alpha: 0.15)
        let fill = isOn ? style.accent : (isHighlighted ? pressed : base)
        let tint = isOn ? style.accentForeground : style.keyText.withAlphaComponent(0.85)
        let change = {
            self.backgroundColor = fill
            self.icon.tintColor = tint
            self.label.textColor = tint
            self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
        }
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: change)
        } else {
            change()
        }
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { refresh(animated: true) } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        icon.frame = bounds
        label.frame = bounds
        mark?.frame = bounds.insetBy(dx: 5, dy: 5)
    }

    // A comfortable touch target around the circle.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -6, dy: -6).contains(point)
    }
}

/// The app's mark, an A with a ring that passes behind its top and in front of its legs, as in
/// the app icon (tools/icon/mark.py); at the leading edge of the toolbar in one colour, bolder.
final class AppMark: UIView {
    /// In a square of 1024.
    struct Shape {
        var top: CGFloat, foot: CGFloat, half: CGFloat, stroke: CGFloat
        var cy: CGFloat, rx: CGFloat, ry: CGFloat, ring: CGFloat, gap: CGFloat
        static let large = Shape(top: 286, foot: 752, half: 206, stroke: 96, cy: 580, rx: 318, ry: 104, ring: 54, gap: 20)
        static let small = Shape(top: 214, foot: 822, half: 268, stroke: 132, cy: 596, rx: 404, ry: 134, ring: 78, gap: 34)
    }

    var shape = Shape.small { didSet { setNeedsDisplay() } }
    var tint: UIColor = .label { didSet { setNeedsDisplay() } }
    var ringTint: UIColor? { didSet { setNeedsDisplay() } }   // nil: like the A

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let side = min(bounds.width, bounds.height), s = shape
        ctx.translateBy(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2)
        ctx.scaleBy(x: side / 1024, y: side / 1024)
        let a = CGMutablePath()
        a.addLines(between: [CGPoint(x: 512 - s.half, y: s.foot), CGPoint(x: 512, y: s.top), CGPoint(x: 512 + s.half, y: s.foot)])
        let ring = CGPath(ellipseIn: CGRect(x: 512 - s.rx, y: s.cy - s.ry, width: 2 * s.rx, height: 2 * s.ry), transform: nil)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // Each in its own layer, with a gap where the other one is in front.
        func paint(_ path: CGPath, _ width: CGFloat, _ color: UIColor, front: CGPath, _ frontWidth: CGFloat, in part: CGRect, fill: Bool) {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.clip(to: part)
            ctx.setBlendMode(.clear)
            ctx.setLineWidth(frontWidth + 2 * s.gap)
            ctx.addPath(front)
            ctx.drawPath(using: fill ? .fillStroke : .stroke)
            ctx.endTransparencyLayer()
        }
        ctx.saveGState()
        paint(ring, s.ring, ringTint ?? tint, front: a, s.stroke, in: CGRect(x: 0, y: 0, width: 1024, height: s.cy), fill: true)
        ctx.restoreGState()
        ctx.saveGState()
        paint(a, s.stroke, tint, front: ring, s.ring, in: CGRect(x: 0, y: s.cy, width: 1024, height: 1024 - s.cy), fill: false)
        ctx.restoreGState()
    }
}

/// When to click and tap for a candidate: as soon as a finger rests on it, but not when the finger
/// only came to scroll. A tap too short for that gets its feedback when it ends.
@MainActor
final class CandidatePress {
    var onPress: (() -> Void)?
    private var waiting: DispatchWorkItem?
    private var given = false

    func began() {
        waiting?.cancel()
        given = false
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.give() } }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    /// The finger is up or has begun to scroll; a tap is `selected()` right after this.
    func ended() {
        waiting?.cancel()
        waiting = nil
    }

    func selected() {
        waiting?.cancel()
        waiting = nil
        if !given { give() }
        given = false
    }

    private func give() {
        given = true
        onPress?()
    }
}

/// A single candidate. The first one lies on a soft rounded box in the accent colour; a pressed
/// one has a grey one.
final class CandidateCell: UICollectionViewCell {
    static let reuseID = "CandidateCell"
    private let label = InkLabel()
    private let box = UIView()
    private let fill = UIView()
    private var style: KeyboardStyle?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        fill.alpha = 0
        for v in [box, fill] {
            v.layer.cornerCurve = .continuous
            contentView.addSubview(v)
        }
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, font: UIFont, style: KeyboardStyle, highlighted: Bool) {
        self.style = style
        label.text = text
        label.font = font
        label.textColor = highlighted ? style.accentForeground : style.keyText
        box.backgroundColor = style.candidateFill
        box.isHidden = !highlighted
        fill.backgroundColor = highlighted ? UIColor(white: 0, alpha: 0.22) : style.pressedCandidate
        accessibilityLabel = text
        accessibilityTraits = highlighted ? [.button, .selected] : .button
    }

    var isPressed = false {
        didSet { if isPressed != oldValue { fill.showPressed(isPressed) } }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isPressed = false
        fill.layer.removeAllAnimations()
        fill.alpha = 0
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        let height = min(b.height - 2, CandidateBar.boxHeight(label.font))
        for v in [box, fill] {
            v.frame = CGRect(x: 2, y: (b.height - height) / 2, width: b.width - 4, height: height)
            v.layer.cornerRadius = min(height * 0.36, (b.width - 4) / 2)
        }
        label.frame = b
    }
}

extension UIView {
    /// The fill of a pressed candidate: there at once, gone softly.
    func showPressed(_ pressed: Bool) {
        if pressed {
            layer.removeAllAnimations()
            alpha = 1
        } else {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.alpha = 0 }
        }
    }
}
