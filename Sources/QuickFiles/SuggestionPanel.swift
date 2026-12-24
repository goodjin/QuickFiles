import AppKit
import QuickFilesCore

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
        table.rowHeight = Theme.rowHeight
        table.style = .plain
        table.intercellSpacing = .zero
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
        let background = FillView(Theme.accent)
        background.frame.size = NSSize(width: 280, height: 100)
        let content = FillView(Theme.background)
        for view in [content, scroll] {
            view.frame = background.bounds.insetBy(dx: 1, dy: 1)
            view.autoresizingMask = [.width, .height]
        }
        background.addSubview(content)
        background.addSubview(scroll)
        emptyLabel.textColor = Theme.dim
        emptyLabel.frame.origin = NSPoint(x: Theme.inset, y: 3)
        background.addSubview(emptyLabel)
        panel.contentView = background
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
    }

    func show(_ urls: [URL], below view: NSView) {
        self.urls = urls
        wasNavigated = false
        table.reloadData()
        guard let window = view.window else { return }
        emptyLabel.isHidden = !urls.isEmpty
        if !urls.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }

        let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
        let height = min(CGFloat(max(urls.count, 1)) * (table.rowHeight + table.intercellSpacing.height) + 2, 322)
        panel.setFrame(NSRect(x: anchor.minX, y: anchor.minY - height - 6, width: max(anchor.width, 280), height: height),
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
        let row = (table.selectedRow + offset + urls.count) % urls.count
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func clicked() {
        if urls.indices.contains(table.clickedRow) { onPick(urls[table.clickedRow]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { urls.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = ThemedRowView.make(in: tableView)
        view.alwaysEmphasized = true
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let url = urls[row]
        let text = NSMutableAttributedString(
            string: url.lastPathComponent,
            attributes: [.font: Theme.name, .foregroundColor: Theme.text]
        )
        text.append(NSAttributedString(
            string: "   " + url.deletingLastPathComponent().abbreviatedPath,
            attributes: [.font: Theme.detail, .foregroundColor: Theme.dim]
        ))
        let cell = IconCellView.make(in: tableView)
        cell.imageView?.image = FileCategory.folder.image
        cell.imageView?.contentTintColor = FileCategory.folder.color
        cell.textField?.attributedStringValue = text
        return cell
    }
}

/// An icon followed by one line of text.
final class IconCellView: NSTableCellView {
    static func make(in table: NSTableView) -> IconCellView {
        let identifier = NSUserInterfaceItemIdentifier("icon")
        if let cell = table.makeView(withIdentifier: identifier, owner: nil) as? IconCellView { return cell }
        let cell = IconCellView()
        cell.identifier = identifier
        return cell
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView(), label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.inset),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = icon
        textField = label
    }

    required init?(coder: NSCoder) { fatalError() }
}
