import UIKit

/// Top strip of the keyboard. While typing it shows the pinyin being composed
/// and a horizontally scrolling candidate row; otherwise a small toolbar.
final class CandidateBar: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    enum ToolbarItem { case toggleLayout, dismiss, clipboard, suggestion }

    var onSelect: ((Int) -> Void)?
    var onExpand: (() -> Void)?
    var onToolbar: ((ToolbarItem) -> Void)?

    private var style: KeyboardStyle
    private var showPinyin = true
    private(set) var candidates: [RimeCandidateItem] = []
    private var highlighted = 0
    private var composing = false

    private let preeditLabel = UILabel()
    private let flow: UICollectionViewFlowLayout
    private let collection: UICollectionView
    private let expandButton = UIButton(type: .system)
    private let expandSeparator = UIView()
    private let toolbar = UIView()
    private let layoutButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)
    private let messageLabel = UILabel()
    private let clipboardButton = UIButton(type: .system)
    private let chip = UIButton(type: .system)
    private var showsClipboard = false

    static let preeditHeight: CGFloat = 16

    init(style: KeyboardStyle) {
        self.style = style
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        flow = layout
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)

        preeditLabel.lineBreakMode = .byTruncatingHead
        addSubview(preeditLabel)

        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.alwaysBounceHorizontal = true
        collection.dataSource = self
        collection.delegate = self
        collection.register(CandidateCell.self, forCellWithReuseIdentifier: CandidateCell.reuseID)
        addSubview(collection)

        expandButton.setImage(UIImage(systemName: "chevron.down",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        expandButton.accessibilityLabel = "展开候选"
        addSubview(expandSeparator)
        addSubview(expandButton)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        layoutButton.setImage(UIImage(systemName: "square.grid.3x3", withConfiguration: symbolConfig), for: .normal)
        layoutButton.addTarget(self, action: #selector(layoutTapped), for: .touchUpInside)
        layoutButton.accessibilityLabel = "切换九键或全键盘"
        dismissButton.setImage(UIImage(systemName: "keyboard.chevron.compact.down", withConfiguration: symbolConfig), for: .normal)
        dismissButton.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)
        dismissButton.accessibilityLabel = "收起键盘"
        messageLabel.font = .systemFont(ofSize: 13, weight: .regular)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 2
        messageLabel.adjustsFontSizeToFitWidth = true
        messageLabel.minimumScaleFactor = 0.8
        clipboardButton.setImage(UIImage(systemName: "doc.on.clipboard", withConfiguration: symbolConfig), for: .normal)
        clipboardButton.addTarget(self, action: #selector(clipboardTapped), for: .touchUpInside)
        clipboardButton.accessibilityLabel = "电脑剪贴板"
        clipboardButton.isHidden = true

        var chipConfig = UIButton.Configuration.filled()
        chipConfig.cornerStyle = .capsule
        chipConfig.image = UIImage(systemName: "desktopcomputer", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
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

        toolbar.addSubview(layoutButton)
        toolbar.addSubview(clipboardButton)
        toolbar.addSubview(messageLabel)
        toolbar.addSubview(chip)
        toolbar.addSubview(dismissButton)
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
            collection.reloadData()
            setNeedsLayout()
        }
    }

    func update(snapshot: RimeSnapshot) {
        let wasComposing = composing
        composing = snapshot.isComposing
        preeditLabel.text = snapshot.preedit
        if snapshot.candidates != candidates || snapshot.highlighted != highlighted {
            let listChanged = snapshot.candidates != candidates
            candidates = snapshot.candidates
            highlighted = snapshot.highlighted
            collection.reloadData()
            if listChanged { collection.setContentOffset(.zero, animated: false) }
        }
        if wasComposing != composing { updateVisibility(animated: true) }
        setNeedsLayout()
    }

    /// `clipboard`: show the computer-clipboard button. `suggestion`: text just copied
    /// on the computer, offered as a one-tap paste while no message is shown.
    func setToolbar(t9: Bool, message: String?, clipboard: Bool = false, suggestion: String? = nil) {
        let name = t9 ? "keyboard" : "square.grid.3x3"
        layoutButton.setImage(UIImage(systemName: name,
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)), for: .normal)
        messageLabel.text = message
        showsClipboard = clipboard
        clipboardButton.isHidden = !clipboard
        if message == nil, let suggestion, !suggestion.isEmpty {
            let flat = suggestion.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            chip.configuration?.title = String(flat.prefix(40))
            chip.accessibilityLabel = "粘贴电脑上复制的：\(flat.prefix(80))"
            chip.isHidden = false
            messageLabel.isHidden = true
        } else {
            chip.isHidden = true
            messageLabel.isHidden = false
        }
        setNeedsLayout()
    }

    private func applyStyle() {
        preeditLabel.font = style.preeditFont
        preeditLabel.textColor = style.secondaryText
        expandButton.tintColor = style.keyText
        expandSeparator.backgroundColor = style.separator
        layoutButton.tintColor = style.secondaryText
        dismissButton.tintColor = style.secondaryText
        clipboardButton.tintColor = style.secondaryText
        messageLabel.textColor = style.secondaryText
        chip.configuration?.baseBackgroundColor = style.highlightFill
        chip.configuration?.baseForegroundColor = style.keyText
    }

    private func updateVisibility(animated: Bool) {
        let apply = {
            self.toolbar.alpha = self.composing ? 0 : 1
            self.collection.alpha = self.composing ? 1 : 0
            self.preeditLabel.alpha = self.composing ? 1 : 0
            self.expandButton.alpha = self.composing ? 1 : 0
            self.expandSeparator.alpha = self.composing ? 1 : 0
        }
        toolbar.isUserInteractionEnabled = !composing
        collection.isUserInteractionEnabled = composing
        expandButton.isUserInteractionEnabled = composing
        if animated {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let expandWidth: CGFloat = 44
        let top = (showPinyin && composing) ? Self.preeditHeight : 0
        preeditLabel.frame = CGRect(x: 10, y: 2, width: b.width - 20, height: Self.preeditHeight - 2)
        collection.frame = CGRect(x: 0, y: top, width: b.width - expandWidth, height: b.height - top)
        expandButton.frame = CGRect(x: b.width - expandWidth, y: top, width: expandWidth, height: b.height - top)
        let hair = 1 / max(traitCollection.displayScale, 1)
        expandSeparator.frame = CGRect(x: b.width - expandWidth, y: top + 9, width: hair, height: max(0, b.height - top - 18))
        flow.invalidateLayout()

        toolbar.frame = b
        let side: CGFloat = 48
        layoutButton.frame = CGRect(x: 4, y: 0, width: side, height: b.height)
        clipboardButton.frame = CGRect(x: 4 + side, y: 0, width: side, height: b.height)
        dismissButton.frame = CGRect(x: b.width - side - 4, y: 0, width: side, height: b.height)
        // Keep the message centred: reserve the same width on both sides.
        let leftEdge = showsClipboard ? 2 * side + 8 : side + 8
        let rightEdge = showsClipboard ? b.width - 2 * side - 8 : b.width - side - 8
        let inset = max(leftEdge, b.width - rightEdge)
        messageLabel.frame = CGRect(x: inset, y: 0, width: max(0, b.width - 2 * inset), height: b.height)
        let chipMax = max(0, b.width - 2 * inset)
        let chipSize = chip.sizeThatFits(CGSize(width: chipMax, height: 34))
        let chipWidth = min(chipMax, chipSize.width)
        chip.frame = CGRect(x: (b.width - chipWidth) / 2, y: (b.height - 34) / 2, width: chipWidth, height: 34)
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
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let text = candidates[indexPath.item].text as NSString
        let w = ceil(text.size(withAttributes: [.font: style.candidateFont]).width)
        return CGSize(width: max(36, w + 22), height: max(1, collectionView.bounds.height))
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item < candidates.count else { return }
        onSelect?(candidates[indexPath.item].index)
    }

    @objc private func expandTapped() { onExpand?() }
    @objc private func layoutTapped() { onToolbar?(.toggleLayout) }
    @objc private func dismissTapped() { onToolbar?(.dismiss) }
    @objc private func clipboardTapped() { onToolbar?(.clipboard) }
    @objc private func chipTapped() { onToolbar?(.suggestion) }
}

/// A single candidate: text on a rounded highlight when it is the current one.
final class CandidateCell: UICollectionViewCell {
    static let reuseID = "CandidateCell"
    private let label = UILabel()
    private let pill = UIView()
    private var style: KeyboardStyle?

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.layer.cornerCurve = .continuous
        pill.layer.cornerRadius = 8
        contentView.addSubview(pill)
        label.textAlignment = .center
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
        label.textColor = highlighted ? style.accent : style.keyText
        pill.backgroundColor = highlighted ? style.highlightFill : .clear
        accessibilityLabel = text
    }

    override var isHighlighted: Bool {
        didSet {
            guard let style else { return }
            contentView.backgroundColor = isHighlighted ? style.separator : .clear
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layer.cornerRadius = 8
        label.frame = contentView.bounds
        pill.frame = contentView.bounds.insetBy(dx: 2, dy: 5)
    }
}
