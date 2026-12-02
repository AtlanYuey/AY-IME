import UIKit

/// Covers the keys with the paired computer's recent clipboard (LAN sync).
/// Tapping an item types it; the header can send this device's clipboard over.
final class ClipboardPanel: UIView, UITableViewDataSource, UITableViewDelegate {
    enum State: Equatable {
        case loading
        case ready
        case message(String)
    }

    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onSend: (() -> Void)?

    var headerHeight: CGFloat = 50 { didSet { setNeedsLayout() } }

    private var style: KeyboardStyle
    private var items: [ClipItem] = []
    private var state: State = .loading
    private let header = UIView()
    private let titleLabel = UILabel()
    private let sendButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let headerLine = UIView()
    private let table = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let toast = UILabel()
    private var toastToken = 0

    init(style: KeyboardStyle) {
        self.style = style
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        header.addSubview(titleLabel)

        var send = UIButton.Configuration.filled()
        send.cornerStyle = .capsule
        send.image = UIImage(systemName: "arrow.up.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        send.imagePadding = 4
        send.title = "发送本机剪贴板"
        send.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = .systemFont(ofSize: 13, weight: .medium)
            return a
        }
        send.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 11)
        sendButton.configuration = send
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        header.addSubview(sendButton)

        closeButton.setImage(UIImage(systemName: "chevron.up",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityLabel = "收起剪贴板"
        header.addSubview(closeButton)
        header.addSubview(headerLine)
        addSubview(header)

        table.backgroundColor = .clear
        table.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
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
    }

    /// Short status message near the bottom of the panel.
    func flash(_ text: String) {
        toast.text = text
        let width = min(bounds.width - 32, toast.intrinsicContentSize.width + 28)
        toast.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - 48, width: width, height: 32)
        toast.layer.cornerRadius = 16
        toastToken += 1
        let token = toastToken
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.toastToken == token else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(style: KeyboardStyle) {
        guard style != self.style else { return }
        self.style = style
        applyStyle()
        table.reloadData()
    }

    func update(computerName: String, items: [ClipItem], state: State) {
        titleLabel.text = computerName.isEmpty ? "电脑剪贴板" : "来自「\(computerName)」"
        let changed = items != self.items
        self.items = items
        self.state = state
        if changed { table.reloadData() }
        switch state {
        case .loading:
            items.isEmpty ? spinner.startAnimating() : spinner.stopAnimating()
            statusLabel.text = nil
        case .ready:
            spinner.stopAnimating()
            statusLabel.text = items.isEmpty ? "在电脑上复制的文字会出现在这里" : nil
        case .message(let text):
            spinner.stopAnimating()
            statusLabel.text = items.isEmpty ? text : nil
        }
        table.isHidden = items.isEmpty
        setNeedsLayout()
    }

    private func applyStyle() {
        backgroundColor = style.panelBackground
        titleLabel.textColor = style.keyText
        closeButton.tintColor = style.keyText
        headerLine.backgroundColor = style.separator
        sendButton.configuration?.baseBackgroundColor = style.functionKey
        sendButton.configuration?.baseForegroundColor = style.keyText
        table.separatorColor = style.separator
        statusLabel.textColor = style.secondaryText
        spinner.color = style.secondaryText
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        header.frame = CGRect(x: 0, y: 0, width: b.width, height: headerHeight)
        let close: CGFloat = 44
        closeButton.frame = CGRect(x: b.width - close, y: 0, width: close, height: headerHeight)
        let sendSize = sendButton.sizeThatFits(CGSize(width: 220, height: 32))
        sendButton.frame = CGRect(x: closeButton.frame.minX - sendSize.width - 4, y: (headerHeight - 30) / 2,
                                  width: sendSize.width, height: 30)
        titleLabel.frame = CGRect(x: 16, y: 0, width: max(0, sendButton.frame.minX - 24), height: headerHeight)
        let hair = 1 / max(traitCollection.displayScale, 1)
        headerLine.frame = CGRect(x: 0, y: headerHeight - hair, width: b.width, height: hair)
        let body = CGRect(x: 0, y: headerHeight, width: b.width, height: max(0, b.height - headerHeight))
        table.frame = body
        statusLabel.frame = body.insetBy(dx: 28, dy: 12)
        spinner.center = CGPoint(x: body.midX, y: body.midY)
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

    @objc private func sendTapped() { onSend?() }
    @objc private func closeTapped() { onClose?() }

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
