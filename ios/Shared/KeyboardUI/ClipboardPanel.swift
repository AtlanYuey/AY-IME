import UIKit

/// Clipboard overview covering the keys: text copied on this device and, once
/// paired, the computer's recent clipboard (LAN sync). Tapping an item types it.
final class ClipboardPanel: UIView, UITableViewDataSource, UITableViewDelegate {
    enum State: Equatable {
        case loading
        case ready
        case message(String)
    }
    enum Source: Int { case local, computer }

    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onSend: (() -> Void)?
    var onCaptureLocal: (() -> Void)?
    var onRemoveLocal: ((ClipItem) -> Void)?
    var onClearLocal: (() -> Void)?

    var headerHeight: CGFloat = 52 { didSet { setNeedsLayout() } }

    private var style: KeyboardStyle
    private var source: Source = .local
    private var localItems: [ClipItem] = []
    private var computerItems: [ClipItem] = []
    private var computerName = ""
    private var computerAvailable = false
    private var fullAccess = true
    private var state: State = .loading
    private var clearArmed = false
    private var clearArmToken = 0
    private let backdrop = UIVisualEffectView(effect: nil)
    private let header = UIView()
    private let tabs = UISegmentedControl(items: ["本机", "电脑"])
    private let titleLabel = UILabel()
    private let captureButton = UIButton(type: .system)
    private let actionButton = UIButton(type: .system)
    private let closeButton = RoundToolButton()
    private let headerLine = UIView()
    private let bannerLabel = UILabel()
    private let table = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let toast = UILabel()
    private var toastToken = 0

    private var items: [ClipItem] { source == .local ? localItems : computerItems }

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)
        addSubview(backdrop)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.text = "剪贴板"
        header.addSubview(titleLabel)
        tabs.selectedSegmentIndex = 0
        tabs.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        header.addSubview(tabs)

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
        captureButton.configuration = capCfg
        captureButton.accessibilityLabel = "读取当前剪贴板"
        captureButton.addTarget(self, action: #selector(captureTapped), for: .touchUpInside)
        header.addSubview(captureButton)

        actionButton.configuration = makePillConfig()
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        header.addSubview(actionButton)

        closeButton.setSymbol("chevron.up")
        closeButton.accessibilityLabel = "收起剪贴板"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        header.addSubview(closeButton)
        header.addSubview(headerLine)
        addSubview(header)

        bannerLabel.font = .systemFont(ofSize: 12, weight: .regular)
        bannerLabel.textAlignment = .center
        bannerLabel.numberOfLines = 1
        bannerLabel.lineBreakMode = .byTruncatingTail
        bannerLabel.isHidden = true
        addSubview(bannerLabel)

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
        spinner.hidesWhenStopped = true
        addSubview(spinner)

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

    func update(local: [ClipItem], fullAccess: Bool) {
        self.fullAccess = fullAccess
        let changed = local != localItems
        localItems = local
        if local.isEmpty { disarmClear() }
        if changed && source == .local { table.reloadData() }
        refresh()
    }

    func setComputer(available: Bool) {
        computerAvailable = available
        if !available && source == .computer {
            source = .local
            tabs.selectedSegmentIndex = 0
            table.reloadData()
        }
        refresh()
    }

    func update(computerName: String, items: [ClipItem], state: State) {
        self.computerName = computerName
        let changed = items != computerItems
        computerItems = items
        self.state = state
        if changed && source == .computer { table.reloadData() }
        refresh()
    }

    private func disarmClear() {
        clearArmed = false
        clearArmToken += 1
    }

    private func refresh() {
        tabs.isHidden = !computerAvailable
        titleLabel.isHidden = computerAvailable
        if computerAvailable {
            tabs.setTitle(computerName.isEmpty ? "电脑" : computerName, forSegmentAt: 1)
        }
        bannerLabel.isHidden = true
        bannerLabel.text = nil
        switch source {
        case .local:
            captureButton.isHidden = !fullAccess
            actionButton.configuration?.title = clearArmed ? "确认清空" : "清空"
            actionButton.configuration?.image = UIImage(systemName: "trash",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            actionButton.configuration?.baseForegroundColor = clearArmed ? .systemRed : style.keyText
            actionButton.isHidden = localItems.isEmpty
            spinner.stopAnimating()
            statusLabel.text = !fullAccess ? "开启「完全访问」后，可读取并保存本机剪贴板文字"
                : (localItems.isEmpty ? "点击右上角「读取」可记录当前剪贴板文字" : nil)
        case .computer:
            captureButton.isHidden = true
            actionButton.configuration?.title = "发送"
            actionButton.configuration?.image = UIImage(systemName: "arrow.up.doc",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            actionButton.configuration?.baseForegroundColor = style.keyText
            actionButton.accessibilityLabel = "发送本机剪贴板到电脑"
            actionButton.isHidden = false
            switch state {
            case .loading:
                computerItems.isEmpty ? spinner.startAnimating() : spinner.stopAnimating()
                statusLabel.text = nil
            case .ready:
                spinner.stopAnimating()
                statusLabel.text = computerItems.isEmpty ? "在电脑上复制的文字会出现在这里" : nil
            case .message(let text):
                spinner.stopAnimating()
                if computerItems.isEmpty {
                    statusLabel.text = text
                } else {
                    statusLabel.text = nil
                    bannerLabel.text = "离线缓存 · \(text)"
                    bannerLabel.isHidden = false
                }
            }
        }
        table.isHidden = items.isEmpty
        setNeedsLayout()
    }

    private func applyStyle() {
        backdrop.effect = UIBlurEffect(style: style.isDark ? .systemChromeMaterialDark : .systemChromeMaterialLight)
        backgroundColor = style.panelBackground.withAlphaComponent(0.55)
        titleLabel.textColor = style.keyText
        closeButton.apply(style: style)
        headerLine.backgroundColor = style.separator
        let pillBg = style.isDark ? UIColor(white: 1, alpha: 0.13) : UIColor(white: 0, alpha: 0.07)
        captureButton.configuration?.baseBackgroundColor = pillBg
        captureButton.configuration?.baseForegroundColor = style.keyText
        actionButton.configuration?.baseBackgroundColor = pillBg
        actionButton.configuration?.baseForegroundColor = (source == .local && clearArmed) ? .systemRed : style.keyText
        bannerLabel.textColor = style.secondaryText
        bannerLabel.backgroundColor = style.isDark ? UIColor(white: 1, alpha: 0.06) : UIColor(white: 0, alpha: 0.04)
        table.separatorColor = style.separator
        statusLabel.textColor = style.secondaryText
        spinner.color = style.secondaryText
        overrideUserInterfaceStyle = style.isDark ? .dark : .light
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        backdrop.frame = b
        header.frame = CGRect(x: 0, y: 0, width: b.width, height: headerHeight)
        let size = CandidateBar.toolSize
        closeButton.frame = CGRect(x: b.width - 12 - size, y: (headerHeight - size) / 2, width: size, height: size)
        var rightEdge = closeButton.frame.minX - 8
        if !actionButton.isHidden {
            let actionSize = actionButton.sizeThatFits(CGSize(width: 140, height: 30))
            actionButton.frame = CGRect(x: rightEdge - actionSize.width, y: (headerHeight - 30) / 2,
                                        width: actionSize.width, height: 30)
            rightEdge = actionButton.frame.minX - 6
        }
        if !captureButton.isHidden {
            let capSize = captureButton.sizeThatFits(CGSize(width: 100, height: 30))
            captureButton.frame = CGRect(x: rightEdge - capSize.width, y: (headerHeight - 30) / 2,
                                         width: capSize.width, height: 30)
            rightEdge = captureButton.frame.minX - 8
        }
        let leftWidth = max(0, rightEdge - 16)
        tabs.frame = CGRect(x: 16, y: (headerHeight - 32) / 2, width: min(210, leftWidth), height: 32)
        titleLabel.frame = CGRect(x: 18, y: 0, width: leftWidth, height: headerHeight)
        let hair = 1 / max(traitCollection.displayScale, 1)
        headerLine.frame = CGRect(x: 0, y: headerHeight - hair, width: b.width, height: hair)

        let bannerH: CGFloat = bannerLabel.isHidden ? 0 : 26
        bannerLabel.frame = CGRect(x: 0, y: headerHeight, width: b.width, height: bannerH)
        let bodyY = headerHeight + bannerH
        let body = CGRect(x: 0, y: bodyY, width: b.width, height: max(0, b.height - bodyY))
        table.frame = body
        statusLabel.frame = body.insetBy(dx: 28, dy: 12)
        spinner.center = CGPoint(x: body.midX, y: body.midY)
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
        onPick?(items[indexPath.row].text)
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard source == .local, indexPath.row < localItems.count else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            guard let self, indexPath.row < self.localItems.count else { done(false); return }
            let item = self.localItems.remove(at: indexPath.row)
            self.onRemoveLocal?(item)
            tableView.deleteRows(at: [indexPath], with: .automatic)
            self.refresh()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    @objc private func tabChanged() {
        disarmClear()
        source = Source(rawValue: tabs.selectedSegmentIndex) ?? .local
        table.reloadData()
        refresh()
    }

    @objc private func captureTapped() {
        disarmClear()
        onCaptureLocal?()
    }

    @objc private func actionTapped() {
        if source == .local {
            if clearArmed {
                disarmClear()
                onClearLocal?()
            } else {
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
        } else {
            onSend?()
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

    func configure(_ item: ClipItem, style: KeyboardStyle) {
        // Collapse runs of whitespace so multi-line copies stay readable in two lines.
        body.text = item.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        body.textColor = style.keyText
        meta.text = ClipboardPanel.relativeTime(item.time)
        meta.textColor = style.secondaryText
        let selected = UIView()
        selected.backgroundColor = style.separator
        selectedBackgroundView = selected
        accessibilityLabel = item.text
        accessibilityHint = "输入这段文字"
    }
}
