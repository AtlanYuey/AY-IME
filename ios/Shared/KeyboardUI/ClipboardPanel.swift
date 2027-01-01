import UIKit

/// Clipboard overview covering the keys: the texts copied on this device and on the others of the
/// group, newest first. Tapping an item types it.
final class ClipboardPanel: UIView, UITableViewDataSource, UITableViewDelegate {
    struct Item: Equatable {
        var clip: Clip
        var origin: String?     // name of the device; nil: this one
    }

    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onRead: (() -> Void)?
    var onRemove: ((Clip) -> Void)?
    var onClear: (() -> Void)?
    /// The user does not want to be asked about pasting any more.
    var onAccess: (() -> Void)?

    var headerHeight: CGFloat = 52 { didSet { setNeedsLayout() } }

    private var style: KeyboardStyle
    private var items: [Item] = []
    private var summary: String?
    private var fullAccess = true
    private var clearArmed = false
    private var clearArmToken = 0
    private let header = UIView()
    private let titleLabel = UILabel()
    private let summaryLabel = UILabel()
    private let readButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let closeButton = RoundToolButton()
    private let headerLine = UIView()
    private let table = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    /// Above the first text until the user has been there, then below the last one; below the status while
    /// there are no texts.
    private let accessButton = UIButton(type: .system)
    private let toast = UILabel()
    private var toastToken = 0

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.text = "剪贴板"
        header.addSubview(titleLabel)
        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.lineBreakMode = .byTruncatingTail
        header.addSubview(summaryLabel)

        func makePillConfig() -> UIButton.Configuration {
            var cfg = UIButton.Configuration.filled()
            cfg.cornerStyle = .capsule
            cfg.imagePadding = 4
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = .systemFont(ofSize: 12.5, weight: .medium)
                return a
            }
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
            return cfg
        }

        var capCfg = makePillConfig()
        capCfg.title = "读取"
        capCfg.image = UIImage(systemName: "doc.on.clipboard",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        readButton.configuration = capCfg
        readButton.accessibilityLabel = "读取当前剪贴板"
        readButton.addTarget(self, action: #selector(readTapped), for: .touchUpInside)
        header.addSubview(readButton)

        var clearCfg = makePillConfig()
        clearCfg.image = UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        clearButton.configuration = clearCfg
        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        header.addSubview(clearButton)

        closeButton.setSymbol("chevron.up")
        closeButton.accessibilityLabel = "收起剪贴板"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        header.addSubview(closeButton)
        header.addSubview(headerLine)
        addSubview(header)

        table.keepEdgesSharp()
        table.backgroundColor = .clear
        table.separatorInset = UIEdgeInsets(top: 0, left: 18, bottom: 0, right: 18)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 58
        table.register(ClipCell.self, forCellReuseIdentifier: ClipCell.reuseID)
        addSubview(table)

        statusLabel.font = .systemFont(ofSize: 14)
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        addSubview(statusLabel)

        var accessCfg = UIButton.Configuration.plain()
        accessCfg.title = "不想每次都询问？设置粘贴权限"
        accessCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 12.5, weight: .medium)
            return a
        }
        accessButton.configuration = accessCfg
        accessButton.accessibilityLabel = "设置粘贴权限"
        accessButton.addTarget(self, action: #selector(accessTapped), for: .touchUpInside)

        toast.font = .systemFont(ofSize: 13, weight: .medium)
        toast.textAlignment = .center
        toast.textColor = .white
        toast.backgroundColor = UIColor(white: 0.12, alpha: 0.88)
        toast.layer.cornerCurve = .continuous
        toast.layer.masksToBounds = true
        toast.alpha = 0
        addSubview(toast)
        applyStyle()
        refresh()
    }

    /// Short status message near the bottom of the panel.
    func flash(_ text: String) {
        toast.text = text
        positionToast()
        toastToken += 1
        let token = toastToken
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.toastToken == token else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }

    private func positionToast() {
        let width = max(0, min(bounds.width - 32, toast.intrinsicContentSize.width + 28))
        toast.frame = CGRect(x: (bounds.width - width) / 2, y: max(headerHeight + 8, bounds.height - 48), width: width, height: 32)
        toast.layer.cornerRadius = 16
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(style: KeyboardStyle) {
        guard style != self.style else { return }
        self.style = style
        applyStyle()
        table.reloadData()
    }

    /// `summary`: which devices are connected; nil if there are no others.
    func update(_ items: [Item], summary: String?, fullAccess: Bool) {
        self.fullAccess = fullAccess
        self.summary = summary
        if items.isEmpty { disarmClear() }
        if items != self.items {
            self.items = items
            table.reloadData()
        }
        refresh()
    }

    private func disarmClear() {
        clearArmed = false
        clearArmToken += 1
    }

    private func refresh() {
        summaryLabel.text = summary
        summaryLabel.isHidden = summary == nil
        readButton.isHidden = !fullAccess
        clearButton.configuration?.title = clearArmed ? "确认清空" : "清空"
        clearButton.configuration?.baseForegroundColor = clearArmed ? .systemRed : style.keyText
        clearButton.isHidden = items.isEmpty
        statusLabel.text = !fullAccess ? "开启「完全访问」后，可以看到在各台设备上复制的文字"
            : !items.isEmpty ? nil
            : summary == nil ? "点击右上角「读取」可记录当前剪贴板文字" : "在任何一台设备上复制的文字都会出现在这里"
        table.isHidden = items.isEmpty
        placeAccessButton()
        setNeedsLayout()
    }

    private func placeAccessButton() {
        accessButton.isHidden = !fullAccess
        let inList = !items.isEmpty && fullAccess, first = !PasteAccess.visited
        if inList {
            guard (first ? table.tableHeaderView : table.tableFooterView) !== accessButton else { return }
        } else {
            guard accessButton.superview !== self else { return }
        }
        table.tableHeaderView = nil
        table.tableFooterView = nil
        accessButton.removeFromSuperview()
        guard inList else { return addSubview(accessButton) }
        accessButton.frame = CGRect(x: 0, y: 0, width: table.bounds.width, height: first ? 38 : 46)
        if first { table.tableHeaderView = accessButton } else { table.tableFooterView = accessButton }
    }

    private func applyStyle() {
        titleLabel.textColor = style.keyText
        closeButton.apply(style: style)
        headerLine.backgroundColor = style.separator
        let pillBg = style.isDark ? UIColor(white: 1, alpha: 0.13) : UIColor(white: 0, alpha: 0.07)
        readButton.configuration?.baseBackgroundColor = pillBg
        readButton.configuration?.baseForegroundColor = style.keyText
        clearButton.configuration?.baseBackgroundColor = pillBg
        clearButton.configuration?.baseForegroundColor = clearArmed ? .systemRed : style.keyText
        summaryLabel.textColor = style.secondaryText
        table.separatorColor = style.separator
        statusLabel.textColor = style.secondaryText
        accessButton.configuration?.baseForegroundColor = style.accentText
        overrideUserInterfaceStyle = style.isDark ? .dark : .light
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        header.frame = CGRect(x: 0, y: 0, width: b.width, height: headerHeight)
        let size = CandidateBar.toolSize
        closeButton.frame = CGRect(x: b.width - 12 - size, y: (headerHeight - size) / 2, width: size, height: size)
        var rightEdge = closeButton.frame.minX - 8
        if !clearButton.isHidden {
            let actionSize = clearButton.sizeThatFits(CGSize(width: 140, height: 30))
            clearButton.frame = CGRect(x: rightEdge - actionSize.width, y: (headerHeight - 30) / 2,
                                        width: actionSize.width, height: 30)
            rightEdge = clearButton.frame.minX - 6
        }
        if !readButton.isHidden {
            let capSize = readButton.sizeThatFits(CGSize(width: 100, height: 30))
            readButton.frame = CGRect(x: rightEdge - capSize.width, y: (headerHeight - 30) / 2,
                                         width: capSize.width, height: 30)
            rightEdge = readButton.frame.minX - 8
        }
        let leftWidth = max(0, rightEdge - 16)
        if summaryLabel.isHidden {
            titleLabel.frame = CGRect(x: 18, y: 0, width: leftWidth, height: headerHeight)
        } else {
            titleLabel.frame = CGRect(x: 18, y: headerHeight / 2 - 18, width: leftWidth, height: 20)
            summaryLabel.frame = CGRect(x: 18, y: headerHeight / 2 + 3, width: leftWidth, height: 15)
        }
        let hair = 1 / max(traitCollection.displayScale, 1)
        headerLine.frame = CGRect(x: 0, y: headerHeight - hair, width: b.width, height: hair)

        let body = CGRect(x: 0, y: headerHeight, width: b.width, height: max(0, b.height - headerHeight))
        table.frame = body
        statusLabel.frame = body.insetBy(dx: 28, dy: 12)
        if accessButton.superview === self {
            let text = statusLabel.sizeThatFits(CGSize(width: statusLabel.bounds.width, height: .greatestFiniteMagnitude)).height
            let size = accessButton.sizeThatFits(CGSize(width: b.width, height: 32))
            accessButton.frame = CGRect(x: (b.width - size.width) / 2, y: body.midY + text / 2 + 4, width: size.width, height: 32)
        }
        if toast.alpha > 0 { positionToast() }
    }

    // MARK: table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ClipCell.reuseID, for: indexPath) as! ClipCell
        cell.configure(items[indexPath.row], style: style)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < items.count else { return }
        onPick?(items[indexPath.row].clip.text)
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard indexPath.row < items.count else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            guard let self, indexPath.row < self.items.count else { done(false); return }
            let item = self.items.remove(at: indexPath.row)
            tableView.deleteRows(at: [indexPath], with: .automatic)
            self.onRemove?(item.clip)
            self.refresh()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    @objc private func readTapped() {
        disarmClear()
        onRead?()
    }

    @objc private func accessTapped() {
        disarmClear()
        onAccess?()
    }

    @objc private func clearTapped() {
        guard !clearArmed else {
            disarmClear()
            onClear?()
            return
        }
        clearArmed = true
        clearArmToken += 1
        let token = clearArmToken
        refresh()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.clearArmToken == token, self.clearArmed else { return }
            self.clearArmed = false
            self.refresh()
        }
    }

    @objc private func closeTapped() {
        disarmClear()
        onClose?()
    }

    static func relativeTime(_ seconds: Double) -> String {
        let diff = Date().timeIntervalSince1970 - seconds
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60)) 分钟前" }
        if diff < 86400 { return "\(Int(diff / 3600)) 小时前" }
        return "\(Int(diff / 86400)) 天前"
    }
}

private final class ClipCell: UITableViewCell {
    static let reuseID = "ClipCell"
    private let body = UILabel()
    private let meta = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        body.numberOfLines = 2
        body.font = .systemFont(ofSize: 16)
        meta.font = .systemFont(ofSize: 12)
        let stack = UIStackView(arrangedSubviews: [body, meta])
        stack.axis = .vertical
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: ClipboardPanel.Item, style: KeyboardStyle) {
        // Collapse runs of whitespace so multi-line copies stay readable in two lines.
        body.text = item.clip.text.prefix(400).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        body.textColor = style.keyText
        meta.text = [item.origin, ClipboardPanel.relativeTime(item.clip.time / 1000)].compactMap { $0 }.joined(separator: " · ")
        meta.textColor = style.secondaryText
        let selected = UIView()
        selected.backgroundColor = style.separator
        selectedBackgroundView = selected
        accessibilityLabel = item.clip.text
        accessibilityHint = "输入这段文字"
    }
}
