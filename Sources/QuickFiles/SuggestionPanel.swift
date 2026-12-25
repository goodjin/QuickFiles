import AppKit

/// The list of matching folders under the path field. Never takes keyboard focus.
final class SuggestionPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let onPick: (URL) -> Void
    private let table = NSTableView()
    private let panel: NSPanel
    private let emptyLabel = NSTextField(labelWithString: "没有匹配的文件夹")
    private var urls: [URL] = []

    private(set) var wasNavigated = false

    var selected: URL? { urls.indices.contains(table.selectedRow) ? urls[table.selectedRow] : nil }

    init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()

        table.addTableColumn(NSTableColumn(identifier: .init("folder")))
        table.headerView = nil
        table.rowHeight = 28
        table.style = .inset
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        scroll.autoresizingMask = [.width, .height]
        background.addSubview(scroll)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.frame.origin = NSPoint(x: 16, y: 12)
        background.addSubview(emptyLabel)
        panel.contentView = background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
    }

    func show(_ urls: [URL], below view: NSView, selectsFirst: Bool = true) {
        self.urls = urls
        wasNavigated = false
        table.reloadData()
        guard let window = view.window else { return }
        emptyLabel.isHidden = !urls.isEmpty
        if !urls.isEmpty, selectsFirst {
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }

        let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
        let height = min(CGFloat(max(urls.count, 1)) * (table.rowHeight + table.intercellSpacing.height) + 20, 340)
        panel.setFrame(NSRect(x: anchor.minX, y: anchor.minY - height - 4, width: max(anchor.width, 280), height: height),
                       display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
    }

    func hide() {
        urls = []
        table.reloadData()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func moveSelection(by offset: Int) {
        guard !urls.isEmpty else { return }
        wasNavigated = true
        let current = table.selectedRow < 0 && offset < 0 ? 0 : table.selectedRow
        let row = (current + offset + urls.count) % urls.count
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        if urls.indices.contains(table.clickedRow) { onPick(urls[table.clickedRow]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { urls.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let url = urls[row]
        let text = NSMutableAttributedString(
            string: url.lastPathComponent,
            attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        )
        text.append(NSAttributedString(
            string: "   " + url.deletingLastPathComponent().abbreviatedPath,
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        ))
        let cell = IconCellView.make(in: tableView)
        cell.imageView?.image = url.icon(size: 16)
        cell.textField?.attributedStringValue = text
        return cell
    }
}

/// An icon followed by one line of text.
final class IconCellView: NSTableCellView {
    static func make(in table: NSTableView, iconSize: CGFloat = 16) -> IconCellView {
        let identifier = NSUserInterfaceItemIdentifier("icon-\(Int(iconSize))")
        if let cell = table.makeView(withIdentifier: identifier, owner: nil) as? IconCellView { return cell }
        let cell = IconCellView(iconSize: iconSize)
        cell.identifier = identifier
        return cell
    }

    init(iconSize: CGFloat) {
        super.init(frame: .zero)
        let icon = NSImageView(), label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: iconSize),
            icon.heightAnchor.constraint(equalToConstant: iconSize),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = icon
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }
}
