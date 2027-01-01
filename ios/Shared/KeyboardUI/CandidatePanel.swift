import UIKit

/// Expanded candidate grid that covers the keys. Candidates snap to quarter
/// widths so the grid lines up, like the system keyboard's expanded list.
final class CandidatePanel: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onSelect: ((Int) -> Void)?
    var onPress: (() -> Void)?
    var showPinyin = true { didSet { preeditLabel.isHidden = !showPinyin } }
    var onCollapse: (() -> Void)?
    var onBackspace: (() -> Void)?
    var onReinput: (() -> Void)?
    var onLoadMore: (() -> Void)?
    var onDeleteCandidate: ((Int) -> Void)?

    private var style: KeyboardStyle
    private var candidates: [RimeCandidateItem] = []
    private var highlighted = 0
    private var lastInput = ""
    private var hasMoreCandidates = false
    private var taps: TapTracker!
    private var pressedItem: Int?
    private var lastCollectionSize = CGSize.zero
    private let header = UIView()
    private let preeditLabel = UILabel()
    private let collapseButton = RoundToolButton()
    private let headerLine = UIView()
    private let flow: LeftAlignedFlowLayout
    private let collection: UICollectionView
    private let sideColumn = UIStackView()
    private let backspaceButton = UIButton(type: .system)
    private let reinputButton = UIButton(type: .system)

    var headerHeight: CGFloat = 52 { didSet { setNeedsLayout() } }
    private let sideWidth: CGFloat = 58
    private let rowHeight: CGFloat = 50

    init(style: KeyboardStyle) {
        self.style = style
        let layout = LeftAlignedFlowLayout()
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        flow = layout
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        collection.keepEdgesSharp()

        preeditLabel.lineBreakMode = .byTruncatingHead
        header.addSubview(preeditLabel)
        collapseButton.setSymbol("chevron.up")
        collapseButton.addTarget(self, action: #selector(collapseTapped), for: .touchUpInside)
        collapseButton.accessibilityLabel = "收起候选"
        header.addSubview(collapseButton)
        header.addSubview(headerLine)
        addSubview(header)

        collection.backgroundColor = .clear
        collection.dataSource = self
        collection.delegate = self
        collection.alwaysBounceVertical = true
        collection.allowsSelection = false   // see TapTracker
        taps = TapTracker(on: collection, scroll: collection, vertical: true)
        taps.item = { [weak self] p in
            guard let self, let item = self.collection.indexPathForItem(at: p)?.item, item < self.candidates.count else { return nil }
            return item
        }
        taps.onHighlight = { [weak self] item in self?.showPressed(item) }
        taps.onPress = { [weak self] in self?.onPress?() }
        taps.onSelect = { [weak self] item in
            guard let self, item < self.candidates.count else { return }
            self.onSelect?(self.candidates[item].index)
        }
        collection.register(PanelCell.self, forCellWithReuseIdentifier: PanelCell.reuseID)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.6
        collection.addGestureRecognizer(longPress)
        addSubview(collection)

        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        backspaceButton.setImage(UIImage(systemName: "delete.left", withConfiguration: config), for: .normal)
        backspaceButton.addTarget(self, action: #selector(backspaceTapped), for: .touchUpInside)
        backspaceButton.accessibilityLabel = "删除"
        reinputButton.setTitle("重输", for: .normal)
        reinputButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .regular)
        reinputButton.addTarget(self, action: #selector(reinputTapped), for: .touchUpInside)
        for b in [backspaceButton, reinputButton] {
            b.layer.cornerCurve = .continuous
            sideColumn.addArrangedSubview(b)
        }
        sideColumn.axis = .vertical
        sideColumn.spacing = 8
        sideColumn.distribution = .fillEqually
        addSubview(sideColumn)
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(style: KeyboardStyle) {
        guard style != self.style else { return }
        self.style = style
        applyStyle()
        collection.reloadData()
    }

    func update(snapshot: RimeSnapshot) {
        preeditLabel.text = snapshot.preedit
        hasMoreCandidates = snapshot.hasMoreCandidates
        let isAppend = snapshot.input == lastInput
            && !candidates.isEmpty
            && snapshot.candidates.count > candidates.count
            && snapshot.candidates.prefix(candidates.count).elementsEqual(candidates)
        lastInput = snapshot.input
        if snapshot.candidates != candidates || snapshot.highlighted != highlighted {
            let changed = snapshot.candidates != candidates
            candidates = snapshot.candidates
            highlighted = snapshot.highlighted
            if changed && !isAppend { taps.listChanged() }
            collection.reloadData()
            if changed && !isAppend { collection.setContentOffset(.zero, animated: false) }
        }
    }

    private func applyStyle() {
        preeditLabel.font = style.preeditFont
        preeditLabel.textColor = style.secondaryText
        collapseButton.apply(style: style)
        headerLine.backgroundColor = style.separator
        for b in [backspaceButton, reinputButton] {
            b.backgroundColor = style.functionKey
            b.tintColor = style.keyText
            b.setTitleColor(style.keyText, for: .normal)
            b.layer.cornerRadius = style.keyCornerRadius
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        header.frame = CGRect(x: 0, y: 0, width: b.width, height: headerHeight)
        let size = CandidateBar.toolSize
        collapseButton.frame = CGRect(x: b.width - 12 - size, y: (headerHeight - size) / 2, width: size, height: size)
        preeditLabel.frame = CGRect(x: 14, y: 0, width: max(0, collapseButton.frame.minX - 24), height: headerHeight)
        let hair = 1 / max(traitCollection.displayScale, 1)
        headerLine.frame = CGRect(x: 0, y: headerHeight - hair, width: b.width, height: hair)
        let newCollectionFrame = CGRect(x: 0, y: headerHeight, width: max(0, b.width - sideWidth), height: max(0, b.height - headerHeight))
        collection.frame = newCollectionFrame
        sideColumn.frame = CGRect(x: b.width - sideWidth + 6, y: headerHeight + 6,
                                  width: sideWidth - 12, height: max(0, min(2 * 48 + 8, b.height - headerHeight - 12)))
        if newCollectionFrame.size != lastCollectionSize {
            lastCollectionSize = newCollectionFrame.size
            flow.invalidateLayout()
        }
    }

    private var unit: CGFloat { max(1, collection.bounds.width / 4) }

    // MARK: collection

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        candidates.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PanelCell.reuseID, for: indexPath) as! PanelCell
        let c = candidates[indexPath.item]
        cell.configure(text: c.text, comment: c.comment, style: style, highlighted: c.index == highlighted)
        cell.isPressed = indexPath.item == pressedItem
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if hasMoreCandidates && indexPath.item >= candidates.count - 12 {
            onLoadMore?()
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let text = candidates[indexPath.item].text as NSString
        let w = ceil(text.size(withAttributes: [.font: style.candidateFont]).width) + 24
        let units = min(4, max(1, ceil(w / unit)))
        return CGSize(width: floor(units * unit), height: rowHeight)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { taps.scrolled() }

    private func showPressed(_ item: Int?) {
        guard item != pressedItem else { return }
        for (i, on) in [(pressedItem, false), (item, true)] {
            guard let i, let cell = collection.cellForItem(at: IndexPath(item: i, section: 0)) as? PanelCell else { continue }
            cell.isPressed = on
        }
        pressedItem = item
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let p = gesture.location(in: collection)
        guard let indexPath = collection.indexPathForItem(at: p), indexPath.item < candidates.count else { return }
        taps.drop()
        onDeleteCandidate?(candidates[indexPath.item].index)
    }

    @objc private func collapseTapped() { onCollapse?() }
    @objc private func backspaceTapped() { onBackspace?() }
    @objc private func reinputTapped() { onReinput?() }
}

final class PanelCell: UICollectionViewCell {
    static let reuseID = "PanelCell"
    private let label = UILabel()
    private let box = UIView()
    private let fill = UIView()
    private let right = UIView()
    private let bottom = UIView()
    private var style: KeyboardStyle?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        fill.alpha = 0
        for v in [box, fill] {
            v.layer.cornerCurve = .continuous
            v.layer.cornerRadius = 12
            contentView.addSubview(v)
        }
        contentView.addSubview(label)
        contentView.addSubview(right)
        contentView.addSubview(bottom)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, comment: String, style: KeyboardStyle, highlighted: Bool) {
        self.style = style
        label.text = text
        label.font = style.candidateFont
        label.textColor = highlighted ? style.accentForeground : style.keyText
        box.backgroundColor = style.candidateFill
        box.isHidden = !highlighted
        fill.backgroundColor = highlighted ? UIColor(white: 0, alpha: 0.22) : style.pressedCandidate
        right.backgroundColor = style.separator
        bottom.backgroundColor = style.separator
        accessibilityLabel = text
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
        let hair = 1 / max(traitCollection.displayScale, 1)
        let b = contentView.bounds
        fill.frame = b.insetBy(dx: 5, dy: 7)
        box.frame = fill.frame
        label.frame = b.insetBy(dx: 8, dy: 0)
        right.frame = CGRect(x: b.width - hair, y: 10, width: hair, height: b.height - 20)
        bottom.frame = CGRect(x: 0, y: b.height - hair, width: b.width, height: hair)
    }
}

/// Flow layout that keeps every row left-aligned instead of justified.
final class LeftAlignedFlowLayout: UICollectionViewFlowLayout {
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let original = super.layoutAttributesForElements(in: rect) else { return nil }
        let attributes = original.compactMap { $0.copy() as? UICollectionViewLayoutAttributes }
        var x = sectionInset.left
        var rowY: CGFloat = -.greatestFiniteMagnitude
        for a in attributes where a.representedElementCategory == .cell {
            if abs(a.frame.minY - rowY) > 1 {
                x = sectionInset.left
                rowY = a.frame.minY
            }
            a.frame.origin.x = x
            x += a.frame.width + minimumInteritemSpacing
        }
        return attributes
    }
}
