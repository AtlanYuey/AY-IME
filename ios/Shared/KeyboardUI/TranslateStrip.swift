import UIKit

/// What the strip above the toolbar shows while translation is on.
struct TranslateContent: Equatable {
    enum Phase: Equatable { case empty, typing, translating, ready, failed }
    var language = "英语"
    var source = ""
    var translation = ""        // or what went wrong
    var phase: Phase = .empty
    var sending = false         // return was pressed; the text goes in as soon as it is there
}

/// The words typed so far and their translation. Tapping the translation (or return) puts it in
/// the text, tapping the words above it puts them in unchanged; the language opens the choices.
final class TranslateStrip: UIView {
    enum Action { case choose, insert, insertOriginal, retry }

    var onAction: ((Action) -> Void)?

    private var style: KeyboardStyle
    private var content = TranslateContent()
    private let card = UIView()
    private let language = UIButton(type: .system)
    private let source = UILabel()
    private let result = UILabel()
    private let insert = RoundToolButton()
    private let spinner = UIActivityIndicatorView(style: .medium)

    static func height(isLandscape: Bool) -> CGFloat { isLandscape ? 50 : 66 }

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        card.layer.cornerCurve = .continuous
        addSubview(card)

        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 9)
        config.image = UIImage(systemName: "chevron.up.chevron.down",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 14, weight: .medium)
            return a
        }
        language.configuration = config
        language.addTarget(self, action: #selector(languageTapped), for: .touchUpInside)
        card.addSubview(language)

        source.lineBreakMode = .byTruncatingHead
        source.isUserInteractionEnabled = true
        source.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(sourceTapped)))
        card.addSubview(source)
        result.isUserInteractionEnabled = true
        result.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(resultTapped)))
        card.addSubview(result)

        insert.setSymbol("arrow.up")
        insert.accessibilityLabel = "上屏译文"
        insert.addTarget(self, action: #selector(insertTapped), for: .touchUpInside)
        card.addSubview(insert)
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        card.addSubview(spinner)
        applyStyle()
        applyContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(style: KeyboardStyle) {
        guard style != self.style else { return }
        self.style = style
        applyStyle()
        applyContent()
    }

    func update(content: TranslateContent) {
        guard content != self.content else { return }
        self.content = content
        applyContent()
    }

    private func applyStyle() {
        card.backgroundColor = style.isDark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 1, alpha: 0.72)
        language.configuration?.baseBackgroundColor = style.highlightFill
        language.configuration?.baseForegroundColor = style.accentText
        source.font = .systemFont(ofSize: 12)
        source.textColor = style.secondaryText
        insert.apply(style: style)
        spinner.color = style.secondaryText
        setNeedsLayout()
    }

    private func applyContent() {
        let c = content
        language.configuration?.title = c.language
        language.accessibilityLabel = "翻译成\(c.language)，点按更改"
        source.text = c.source
        source.isHidden = c.phase == .empty
        source.accessibilityLabel = "原文：\(c.source)"
        source.accessibilityHint = "轻点两下上屏原文"
        result.font = .systemFont(ofSize: 15, weight: c.phase == .ready ? .medium : .regular)
        switch c.phase {
        case .empty:
            result.text = "正常打字，停一下就会翻译"
            result.textColor = style.secondaryText
        case .typing, .translating:
            // The previous translation stays in place until the new one is there.
            result.text = c.translation.isEmpty ? (c.phase == .translating ? "正在翻译…" : "…") : c.translation
            result.textColor = style.secondaryText
        case .ready:
            result.text = c.translation
            result.textColor = style.keyText
        case .failed:
            result.text = "\(c.translation) · 点此重试"
            result.textColor = .systemOrange
        }
        let busy = c.phase == .translating || c.sending
        insert.isHidden = c.phase == .empty || busy
        insert.isOn = c.phase == .ready
        insert.setSymbol(c.phase == .failed ? "arrow.clockwise" : "arrow.up")
        insert.accessibilityLabel = c.phase == .failed ? "重试" : "上屏译文"
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        card.frame = bounds.inset(by: UIEdgeInsets(top: 5, left: 8, bottom: 1, right: 8))
        card.layer.cornerRadius = 14
        let b = card.bounds
        let fit = language.sizeThatFits(CGSize(width: b.width * 0.4, height: 32))
        let languageWidth = min(ceil(fit.width), b.width * 0.36)
        language.frame = CGRect(x: 8, y: (b.height - 32) / 2, width: languageWidth, height: 32)
        let size: CGFloat = 32
        insert.frame = CGRect(x: b.width - size - 8, y: (b.height - size) / 2, width: size, height: size)
        spinner.center = insert.center
        let x = language.frame.maxX + 10
        let width = max(0, (content.phase == .empty ? b.width - 10 : insert.frame.minX - 8) - x)
        let compact = b.height < 50
        result.numberOfLines = compact || content.phase == .empty ? 1 : 2
        if content.phase == .empty {
            result.frame = CGRect(x: x, y: 0, width: width, height: b.height)
            return
        }
        let sourceHeight: CGFloat = 15
        let lines = min(result.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height,
                        b.height - sourceHeight - 4)
        let top = (b.height - sourceHeight - lines) / 2
        source.frame = CGRect(x: x, y: top, width: width, height: sourceHeight)
        result.frame = CGRect(x: x, y: top + sourceHeight, width: width, height: lines)
    }

    @objc private func languageTapped() { onAction?(.choose) }
    @objc private func sourceTapped() { onAction?(.insertOriginal) }
    @objc private func resultTapped() {
        switch content.phase {
        case .empty: break
        case .failed: onAction?(.retry)
        default: onAction?(.insert)
        }
    }
    @objc private func insertTapped() { onAction?(content.phase == .failed ? .retry : .insert) }
}

/// Takes the place of the keys to choose the language, and the service if there are several.
final class TranslateChoices: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    struct Item: Equatable {
        var id: String
        var title: String
        var selected: Bool
    }

    var onLanguage: ((String) -> Void)?
    var onService: ((String) -> Void)?

    private var style: KeyboardStyle
    private var services: [Item] = []
    private var languages: [Item] = []
    private let flow = UICollectionViewFlowLayout()
    private let collection: UICollectionView
    private var lastWidth: CGFloat = 0

    init(style: KeyboardStyle) {
        self.style = style
        flow.minimumInteritemSpacing = 6
        flow.minimumLineSpacing = 6
        collection = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: .zero)
        collection.keepEdgesSharp()
        collection.backgroundColor = .clear
        collection.alwaysBounceVertical = true
        collection.dataSource = self
        collection.delegate = self
        collection.register(ChoiceCell.self, forCellWithReuseIdentifier: ChoiceCell.reuseID)
        addSubview(collection)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(style: KeyboardStyle) {
        guard style != self.style else { return }
        self.style = style
        collection.reloadData()
    }

    func update(services: [Item], languages: [Item]) {
        self.services = services.count > 1 ? services : []
        self.languages = languages
        collection.reloadData()
    }

    func scrollToTop() { collection.setContentOffset(.zero, animated: false) }

    override func layoutSubviews() {
        super.layoutSubviews()
        collection.frame = bounds
        if bounds.width != lastWidth {
            lastWidth = bounds.width
            flow.invalidateLayout()
        }
    }

    private func item(_ path: IndexPath) -> Item { path.section == 0 ? services[path.item] : languages[path.item] }

    func numberOfSections(in collectionView: UICollectionView) -> Int { 2 }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        section == 0 ? services.count : languages.count
    }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChoiceCell.reuseID, for: indexPath) as! ChoiceCell
        cell.configure(item(indexPath), style: style)
        return cell
    }
    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt section: Int) -> UIEdgeInsets {
        if section == 0, services.isEmpty { return .zero }
        return UIEdgeInsets(top: 8, left: 8, bottom: section == 0 ? 6 : 10, right: 8)
    }
    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let columns = max(3, floor((bounds.width - 10) / 112))
        return CGSize(width: max(1, floor((bounds.width - 16 - 6 * (columns - 1)) / columns)), height: 40)
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let chosen = item(indexPath)
        if indexPath.section == 0 { onService?(chosen.id) } else { onLanguage?(chosen.id) }
    }
}

private final class ChoiceCell: UICollectionViewCell {
    static let reuseID = "ChoiceCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        contentView.addSubview(label)
        contentView.layer.cornerCurve = .continuous
        contentView.layer.cornerRadius = 10
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: TranslateChoices.Item, style: KeyboardStyle) {
        label.text = item.title
        label.font = .systemFont(ofSize: 15, weight: item.selected ? .semibold : .regular)
        label.textColor = item.selected ? style.accentForeground : style.keyText
        contentView.backgroundColor = item.selected ? style.accent : style.letterKey
        accessibilityLabel = item.title
        accessibilityTraits = item.selected ? [.button, .selected] : .button
    }

    override var isHighlighted: Bool { didSet { contentView.alpha = isHighlighted ? 0.6 : 1 } }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds.insetBy(dx: 6, dy: 0)
    }
}
