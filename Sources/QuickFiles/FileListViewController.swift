import AppKit
import QuickFilesCore

/// The sortable file table of one pane.
final class FileListViewController: NSViewController {
    enum Problem {
        case loading, access(AccessProblem), other(String)
    }

    var onFocus: () -> Void = {}
    var onOpen: ([FileItem], _ inNewTab: Bool) -> Void = { _, _ in }
    var onUp: () -> Void = {}
    var onSwitchPane: () -> Void = {}
    var onQuickLook: () -> Void = {}
    var onSelectionChange: () -> Void = {}
    var onSort: () -> Void = {}
    var onRename: (FileItem, String) -> Void = { _, _ in }
    var onDrop: (_ sources: [URL], _ target: URL, TransferKind) -> Void = { _, _, _ in }
    /// False while the list still shows the folder just left.
    var acceptsDrops: () -> Bool = { true }
    private var dropTarget: URL?

    let table = FileTableView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let settingsButton = NSButton(title: "打开隐私设置…", target: nil, action: nil)

    private(set) var folder = FileManager.default.homeDirectoryForCurrentUser
    private(set) var items: [FileItem] = []
    private(set) var isLoading = false
    /// Set before the view loads to start with another order.
    var sortOrder = SortOrder()
    /// Where the arrow keys carry on after the selected files have been moved away.
    private var resumeRow: Int?
    private var privacyPane = ""
    private var editingRow: Int?
    private var renameWasCancelled = false
    private var pendingItems: [FileItem]?
    private var fittedWidth: CGFloat = 0
    private var largestSize: Int64 = 0
    private var clipboardObserver: NSObjectProtocol?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    override func loadView() {
        for (id, title, width, minimum) in [
            ("name", "名称", 320, 120), ("modified", "修改日期", 122, 90), ("size", "大小", 76, 60), ("kind", "种类", 110, 60),
        ] as [(String, String, CGFloat, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            column.headerCell = ThemedHeaderCell(textCell: title)
            column.width = width
            column.minWidth = minimum
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "name" || id == "kind")
            if id == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.sortDescriptors = [NSSortDescriptor(key: sortOrder.key.rawValue, ascending: sortOrder.ascending)]
        table.style = .plain
        table.rowHeight = Theme.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = Theme.background
        table.headerView?.frame.size.height = Theme.rowHeight
        table.cornerView = nil
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        table.setAccessibilityLabel("文件列表")
        table.controller = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true

        message.alignment = .center
        message.textColor = Theme.dim
        settingsButton.target = self
        settingsButton.action = #selector(openPrivacySettings)
        let overlay = NSStackView(views: [message, settingsButton])
        overlay.orientation = .vertical
        let container = NSView()
        for child in [scroll, overlay] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            overlay.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            overlay.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            overlay.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -40),
        ])
        view = container
        showMessage(nil)

        clipboardObserver = NotificationCenter.default.addObserver(
            forName: FileClipboard.didChange, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshVisibleCells() }
    }

    deinit { clipboardObserver.map(NotificationCenter.default.removeObserver) }

    /// The name column takes whatever width the others leave.
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let width = table.enclosingScrollView?.contentSize.width, width != fittedWidth else { return }
        fittedWidth = width
        // In a narrow pane the name needs the room more; the icon already tells the type.
        table.tableColumn(withIdentifier: .init("kind"))?.isHidden = width < 520
        table.tableColumn(withIdentifier: .init("modified"))?.isHidden = width < 340
        let others = table.tableColumns.dropFirst().filter { !$0.isHidden }.reduce(0) { $0 + $1.width }
        table.tableColumns[0].width = max(table.tableColumns[0].minWidth, width - others)
    }

    // MARK: Content

    var selectedItems: [FileItem] {
        table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    var isRenaming: Bool { editingRow != nil }

    var scrollOffset: CGFloat {
        get { table.enclosingScrollView?.contentView.bounds.minY ?? 0 }
        set {
            guard let scroll = table.enclosingScrollView else { return }
            view.layoutSubtreeIfNeeded()
            var bounds = scroll.contentView.bounds
            bounds.origin.y = newValue
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// Shows a folder's contents. `selection` holds names; nil keeps what is selected now.
    /// Scrolls to `offset`, or without one to a given selection. `order` is how `newItems` are already sorted.
    func show(
        _ newItems: [FileItem], sortedBy order: QuickFilesCore.SortOrder, in newFolder: URL,
        selection: [String]?, offset: CGFloat? = nil
    ) {
        if isRenaming {
            if newFolder.path == folder.path, selection == nil {
                pendingItems = newItems
                return
            }
            cancelRename()
        }
        let names = Set(selection ?? selectedItems.map(\.name))
        let firstSelected = table.selectedRowIndexes.first ?? resumeRow
        let isSameFolder = newFolder.path == folder.path
        folder = newFolder
        isLoading = false
        items = order == sortOrder ? newItems : DirectoryLister.sorted(newItems, by: sortOrder)
        showMessage(items.isEmpty ? "空文件夹" : nil)
        reload(selecting: names, scroll: selection != nil && offset == nil)
        if let offset { scrollOffset = offset }
        resumeRow = isSameFolder && table.selectedRow < 0 ? firstSelected : nil
    }

    func show(_ problem: Problem, in newFolder: URL) {
        cancelRename()
        folder = newFolder
        items = []
        isLoading = false
        reload(selecting: [], scroll: false)
        switch problem {
        case .loading:
            isLoading = true
            showMessage("正在读取…")
        case .access(.filesAndFolders):
            showMessage("没有权限查看这个文件夹。\n请在“隐私与安全性 → 文件与文件夹”里打开 QuickFiles 的开关。")
            showSettingsButton(for: "Privacy_FilesAndFolders")
        case .access(.fullDiskAccess):
            showMessage("没有权限查看这个文件夹。\n请在“隐私与安全性 → 完全磁盘访问权限”里打开 QuickFiles；列表里没有时，点“+”添加。")
            showSettingsButton(for: "Privacy_AllFiles")
        case .access(.ownership):
            showMessage("你的账户没有权限查看这个文件夹。")
        case .other(let text):
            showMessage(text)
        }
    }

    private func reload(selecting names: Set<String>, scroll: Bool) {
        largestSize = items.lazy.compactMap(\.size).max() ?? 0
        table.reloadData()
        let rows = IndexSet(items.indices.filter { names.contains(items[$0].name) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        if scroll { table.scrollRowToVisible(rows.first ?? 0) }
        onSelectionChange()
    }

    private func refreshVisibleCells() {
        guard !isRenaming, !items.isEmpty else { return }
        let rows = table.rows(in: table.visibleRect)
        guard let range = Range(rows) else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: range), columnIndexes: [0])
    }

    private func showMessage(_ text: String?) {
        message.stringValue = text ?? ""
        message.isHidden = text == nil
        settingsButton.isHidden = true
    }

    private func showSettingsButton(for pane: String) {
        privacyPane = pane
        settingsButton.isHidden = false
    }

    @objc private func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(privacyPane)")!)
    }

    @objc private func doubleClicked() {
        guard items.indices.contains(table.clickedRow) else { return }
        onOpen([items[table.clickedRow]], NSEvent.modifierFlags.contains(.command))
    }

    // MARK: Renaming

    func renameSelected() {
        guard table.selectedRowIndexes.count == 1, !isRenaming else { return }
        let row = table.selectedRow
        table.scrollRowToVisible(row)
        guard let field = nameField(row) else { return }
        editingRow = row
        renameWasCancelled = false
        field.isEditable = true
        // Labels are created with this off, which leaves typing without undo.
        field.cell?.allowsUndo = true
        field.stringValue = items[row].name
        guard view.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() else {
            field.isEditable = false
            editingRow = nil
            return
        }
        let stem = FileNaming.split(items[row].name, isFolder: items[row].isFolder).stem
        editor.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
    }

    private func nameField(_ row: Int) -> NSTextField? {
        (table.view(atColumn: table.column(withIdentifier: .init("name")), row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
    }

    private func cancelRename() {
        guard isRenaming else { return }
        renameWasCancelled = true
        view.window?.makeFirstResponder(table)
    }

    fileprivate func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 125, 126:
            guard let row = resumeRow, table.selectedRow < 0, !items.isEmpty else { return false }
            let target = min(max(event.keyCode == 125 ? row : row - 1, 0), items.count - 1)
            table.selectRowIndexes([target], byExtendingSelection: false)
            table.scrollRowToVisible(target)
        case 36, 76: renameSelected()
        case 48: onSwitchPane()
        case 49: onQuickLook()
        case 51: onUp()
        case 53 where OperationRunner.shared.isBusy: OperationRunner.shared.cancel()
        default: return false
        }
        return true
    }
}

extension FileListViewController: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        cancelRename()
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let row = editingRow, let field = notification.object as? NSTextField else { return }
        editingRow = nil
        field.isEditable = false
        let item = items[row]
        let name = field.stringValue
        field.attributedStringValue = styledName(item)
        let newItems = pendingItems
        pendingItems = nil

        // Return and Tab leave focus nowhere useful; a click elsewhere has already chosen its own target.
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        if movement == NSReturnTextMovement || movement == NSTabTextMovement || movement == NSBacktabTextMovement {
            DispatchQueue.main.async { [self] in view.window?.makeFirstResponder(table) }
        }
        if !renameWasCancelled, !name.isEmpty, name != item.name { onRename(item, name) }
        if let newItems {
            DispatchQueue.main.async { [self] in
                // The sort order may have changed while the name was being edited.
                show(DirectoryLister.sorted(newItems, by: sortOrder), sortedBy: sortOrder, in: folder, selection: nil)
            }
        }
    }
}

extension FileListViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, items.indices.contains(row) else { return nil }
        let item = items[row]
        if column.identifier.rawValue == "name" {
            let cell = IconCellView.make(in: tableView)
            let category = FileCategory(item)
            cell.imageView?.image = category.image
            cell.imageView?.contentTintColor = category.color
            cell.textField?.font = item.isFolder ? Theme.folderName : Theme.name
            cell.textField?.textColor = Theme.text
            cell.textField?.attributedStringValue = styledName(item)
            cell.textField?.isEditable = false
            cell.textField?.delegate = self
            let isDimmed = item.isHidden || FileClipboard.isCut && cutPaths.contains(item.url.path)
            cell.alphaValue = isDimmed ? 0.5 : 1
            return cell
        }
        let identifier = NSUserInterfaceItemIdentifier("detail-\(column.identifier.rawValue)")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
            ?? makeDetailCell(identifier, isSize: column.identifier.rawValue == "size")
        switch column.identifier.rawValue {
        case "modified": cell.textField?.stringValue = item.modified.map(Self.dateFormatter.string) ?? "—"
        case "size": cell.textField?.stringValue = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
            (cell as? SizeCellView)?.fraction = largestSize > 0 ? CGFloat(item.size ?? 0) / CGFloat(largestSize) : 0
        default: cell.textField?.stringValue = item.kind
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ThemedRowView.make(in: tableView, striped: row % 2 == 1)
    }

    /// The extension is dimmed so that the names themselves are quick to scan.
    private func styledName(_ item: FileItem) -> NSAttributedString {
        let text = NSMutableAttributedString(string: item.name, attributes: [
            .font: item.isFolder ? Theme.folderName : Theme.name, .foregroundColor: Theme.text,
            .paragraphStyle: Self.nameStyle,
        ])
        let stem = (FileNaming.split(item.name, isFolder: item.isFolder).stem as NSString).length
        text.addAttribute(.foregroundColor, value: Theme.dim, range: NSRange(location: stem, length: text.length - stem))
        return text
    }

    private static let nameStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()

    private var cutPaths: Set<String> { Set(FileClipboard.urls.map(\.path)) }

    private func makeDetailCell(_ identifier: NSUserInterfaceItemIdentifier, isSize: Bool) -> NSTableCellView {
        let cell = isSize ? SizeCellView() : NSTableCellView()
        cell.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.font = Theme.detail
        label.textColor = Theme.dim
        label.alignment = isSize ? .right : .left
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if table.selectedRow >= 0 { resumeRow = nil }
        onSelectionChange()
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        column?.identifier.rawValue == "name" && items.indices.contains(row) ? items[row].name : nil
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key.flatMap(SortKey.init) else { return }
        sortOrder = SortOrder(key: key, ascending: descriptor.ascending)
        cancelRename()
        let names = Set(selectedItems.map(\.name))
        items = DirectoryLister.sorted(items, by: sortOrder)
        reload(selecting: names, scroll: false)
        resumeRow = nil
        onSort()
    }

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        items[row].url as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        dropTarget = nil
        guard acceptsDrops() else { return [] }
        let onFolder = operation == .on && items.indices.contains(row) && items[row].isFolder
        if !onFolder { tableView.setDropRow(-1, dropOperation: .on) }
        let target = onFolder ? items[row].url : folder
        guard let kind = FileDrop.kind(of: info, into: target) else { return [] }
        dropTarget = target
        return kind.dragOperation
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let target = items.indices.contains(row) ? items[row].url : folder
        // The list may have changed since the drop was validated, so the row can mean something else by now.
        guard acceptsDrops(), target == dropTarget, let kind = FileDrop.kind(of: info, into: target) else { return false }
        let sources = FileClipboard.urls(on: info.draggingPasteboard)
        DispatchQueue.main.async { [self] in onDrop(sources, target, kind) }
        return true
    }
}

/// A size with a bar behind it, relative to the largest file in the folder.
private final class SizeCellView: NSTableCellView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let width = (bounds.width - 4) * fraction
        guard width >= 2 else { return }
        Theme.sizeBar.setFill()
        NSRect(x: bounds.maxX - 2 - width, y: 3, width: width, height: bounds.height - 6).fill()
    }
}

final class FileTableView: NSTableView {
    weak var controller: FileListViewController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { controller?.onFocus() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        controller?.onFocus()
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row < 0 {
            deselectAll(nil)
        } else if !isRowSelected(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return MainMenu.contextMenu(hasSelection: row >= 0)
    }
}
