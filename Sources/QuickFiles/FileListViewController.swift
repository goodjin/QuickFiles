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
    /// `next` is the file to rename after this one, when Tab was pressed.
    var onRename: (FileItem, String, _ next: FileItem?) -> Void = { _, _, _ in }
    var onDrop: (_ sources: [URL], _ target: URL, TransferKind) -> Void = { _, _, _ in }
    /// False while the list is waiting for its folder's contents.
    var acceptsDrops: () -> Bool = { true }
    private var dropTarget: URL?

    let table = FileTableView()
    private let messageIcon = NSImageView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let settingsButton = NSButton(title: "打开隐私设置…", target: nil, action: nil)

    private(set) var folder = FileManager.default.homeDirectoryForCurrentUser
    private(set) var items: [FileItem] = [] {
        // Freeing a very large list takes long enough to drop frames.
        didSet { DispatchQueue.global(qos: .utility).async { [oldValue] in _ = oldValue } }
    }
    private(set) var isLoading = false
    /// Set before the view loads to start with another order.
    var sortOrder = SortOrder()
    /// Where the arrow keys carry on after the selected files have been moved away.
    private var resumeRow: Int?
    private var loadingMessage: Timer?
    private var privacyPane = ""
    private var editingRow: Int?
    private var renameWasCancelled = false
    private var isNamingNew = false
    /// The user typed the end of the name themselves, so an extension there is meant.
    private var hasTypedExtension = false
    /// What the field held while the suggested extension was untouched, which undo can bring back.
    private var namesBeforeExtension: Set<String> = []
    private var pendingItems: [FileItem]?
    private var lastTyped: TimeInterval = 0
    private var fittedWidth: CGFloat = 0
    private let dateText = ModifiedDateText()
    private var clipboardObserver: NSObjectProtocol?

    /// Narrower lists drop these columns one by one so that names stay readable and nothing is cut off.
    private static let widthsNeeded: [String: CGFloat] = ["kind": 540, "size": 370, "modified": 290]

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    override func loadView() {
        for (id, title, width, minimum) in [
            ("name", "名称", 320, 120), ("modified", "修改日期", 118, 90), ("size", "大小", 68, 60), ("kind", "种类", 120, 60),
        ] as [(String, String, CGFloat, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            column.headerCell = QuietHeaderCell(textCell: title)
            column.width = width
            column.minWidth = minimum
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "name" || id == "kind")
            if id == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.sortDescriptors = [NSSortDescriptor(key: sortOrder.key.rawValue, ascending: sortOrder.ascending)]
        table.style = .inset
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.headerView = QuietHeaderView(frame: table.headerView?.frame ?? .zero)
        updateSortIndicator()
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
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
        message.textColor = .secondaryLabelColor
        settingsButton.target = self
        settingsButton.action = #selector(openPrivacySettings)
        messageIcon.contentTintColor = .tertiaryLabelColor
        messageIcon.symbolConfiguration = .init(pointSize: 34, weight: .light)
        let overlay = NSStackView(views: [messageIcon, message, settingsButton])
        overlay.orientation = .vertical
        overlay.spacing = 12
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
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(typingUndone), name: name, object: nil)
        }
    }

    deinit { clipboardObserver.map(NotificationCenter.default.removeObserver) }

    /// The name column takes whatever width the others leave.
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let width = table.enclosingScrollView?.contentSize.width, width != fittedWidth else { return }
        fittedWidth = width
        for column in table.tableColumns {
            column.isHidden = width < Self.widthsNeeded[column.identifier.rawValue, default: 0]
        }
        // Columns can be reordered, so the name is not always first.
        guard let name = table.tableColumn(withIdentifier: .init("name")),
              let first = table.tableColumns.firstIndex(where: { !$0.isHidden }) else { return }
        let visible = table.tableColumns.filter { !$0.isHidden }
        let others = visible.reduce(0) { $1 === name ? $0 : $0 + $1.width }
        let spacing = table.intercellSpacing.width * CGFloat(visible.count)
        let insets = (table.rect(ofColumn: first).minX) * 2
        name.width = max(name.minWidth, width - others - spacing - insets)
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
        showMessage(items.isEmpty ? "空文件夹" : nil, symbol: "folder")
        reload(selecting: names, scroll: selection != nil && offset == nil)
        if let offset { scrollOffset = offset }
        resumeRow = isSameFolder && table.selectedRow < 0 ? firstSelected : nil
    }

    func show(_ problem: Problem, in newFolder: URL) {
        cancelRename()
        folder = newFolder
        items = []
        if case .loading = problem { isLoading = true } else { isLoading = false }
        resumeRow = nil
        reload(selecting: [], scroll: false)
        switch problem {
        case .loading:
            showMessage(nil)
            // Most folders are read before a message could be noticed; it would only flash.
            loadingMessage = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                self?.showMessage("正在读取…")
            }
        case .access(.filesAndFolders):
            showMessage("没有权限查看这个文件夹。\n请在“隐私与安全性 → 文件与文件夹”里打开 QuickFiles 的开关。", symbol: "lock")
            showSettingsButton(for: "Privacy_FilesAndFolders")
        case .access(.fullDiskAccess):
            showMessage("没有权限查看这个文件夹。\n请在“隐私与安全性 → 完全磁盘访问权限”里打开 QuickFiles；列表里没有时，点“+”添加。", symbol: "lock")
            showSettingsButton(for: "Privacy_AllFiles")
        case .access(.ownership):
            showMessage("你的账户没有权限查看这个文件夹。", symbol: "lock")
        case .other(let text):
            showMessage(text, symbol: "exclamationmark.triangle")
        }
    }

    private func reload(selecting names: Set<String>, scroll: Bool) {
        table.reloadData()
        let rows = names.isEmpty ? IndexSet() : IndexSet(items.indices.filter { names.contains(items[$0].name) })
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

    private func showMessage(_ text: String?, symbol: String = "folder") {
        loadingMessage?.invalidate()
        messageIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        messageIcon.isHidden = text == nil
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

    /// `isNew` means the item was just created and still has its default name.
    func renameSelected(isNew: Bool = false) {
        guard table.selectedRowIndexes.count == 1, !isRenaming else { return }
        let row = table.selectedRow
        table.scrollRowToVisible(row)
        guard let field = nameField(row) else { return }
        editingRow = row
        renameWasCancelled = false
        isNamingNew = isNew
        hasTypedExtension = false
        namesBeforeExtension = [items[row].name]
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
        // While a name is being typed, a space is part of it.
        if event.keyCode == 49, isTypingName(at: event.timestamp) { return false }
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

    func controlTextDidChange(_ notification: Notification) {
        guard isNamingNew, let row = editingRow, let field = notification.object as? NSTextField,
              let editor = field.currentEditor() else { return }
        let typed = field.stringValue
        if let undoManager = editor.undoManager, undoManager.isUndoing || undoManager.isRedoing { return }
        let ext = "." + FileNaming.split(items[row].name, isFolder: items[row].isFolder).ext
        // Typing before the suggested extension leaves the cursor in front of it.
        let start = (typed as NSString).length - (ext as NSString).length
        if !typed.hasSuffix(ext) || editor.selectedRange.location > start { hasTypedExtension = true }
        if !hasTypedExtension { namesBeforeExtension.insert(typed) }
    }

    @objc private func typingUndone(_ notification: Notification) {
        guard isNamingNew, let row = editingRow, let editor = nameField(row)?.currentEditor(),
              notification.object as? UndoManager === editor.undoManager else { return }
        hasTypedExtension = !namesBeforeExtension.contains(editor.string)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let row = editingRow, let field = notification.object as? NSTextField else { return }
        let isNew = isNamingNew
        isNamingNew = false
        editingRow = nil
        field.isEditable = false
        let item = items[row]
        let typed = field.stringValue
        var name = typed == item.name ? typed : FileNaming.singleLine(typed)
        if isNew, !item.isFolder, !hasTypedExtension { name = FileNaming.newFileName(name) }
        field.stringValue = item.name
        let newItems = pendingItems
        pendingItems = nil

        // Return and Tab leave focus nowhere useful; a click elsewhere has already chosen its own target.
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        if movement == NSReturnTextMovement || movement == NSTabTextMovement || movement == NSBacktabTextMovement {
            DispatchQueue.main.async { [self] in view.window?.makeFirstResponder(table) }
        }
        var next: FileItem?
        if !renameWasCancelled, !isNew {
            let step = movement == NSTabTextMovement ? 1 : movement == NSBacktabTextMovement ? -1 : 0
            if step != 0, items.indices.contains(row + step) { next = items[row + step] }
        }
        let isChanged = !renameWasCancelled && !name.isEmpty && name != item.name
        if isChanged { onRename(item, name, next) }
        if let newItems {
            DispatchQueue.main.async { [self, renamedIn = folder] in
                // Another folder may have been opened since.
                guard folder.path == renamedIn.path, !isLoading else { return }
                // The sort order may have changed while the name was being edited.
                show(DirectoryLister.sorted(newItems, by: sortOrder), sortedBy: sortOrder, in: folder, selection: nil)
            }
        }
        if let next, !isChanged {
            DispatchQueue.main.async { [self] in
                guard let row = items.firstIndex(where: { $0.url.path == next.url.path }) else { return }
                table.selectRowIndexes([row], byExtendingSelection: false)
                renameSelected()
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
            let cell = IconCellView.make(in: tableView, iconSize: 20)
            cell.imageView?.image = item.url.icon(size: 20)
            cell.textField?.stringValue = item.name
            cell.textField?.isEditable = false
            cell.textField?.delegate = self
            let isDimmed = item.isHidden || FileClipboard.isCut && cutPaths.contains(item.url.path)
            cell.alphaValue = isDimmed ? 0.5 : 1
            return cell
        }
        let identifier = NSUserInterfaceItemIdentifier("detail-\(column.identifier.rawValue)")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
            ?? makeDetailCell(identifier, alignment: column.identifier.rawValue == "size" ? .right : .left)
        switch column.identifier.rawValue {
        case "modified": cell.textField?.stringValue = item.modified.map(dateText.string) ?? "—"
        case "size": cell.textField?.stringValue = item.size.map { Self.sizeFormatter.string(fromByteCount: $0) } ?? "—"
        default: cell.textField?.stringValue = item.kind
        }
        return cell
    }

    private var cutPaths: Set<String> { Set(FileClipboard.urls.map(\.path)) }

    private func makeDetailCell(_ identifier: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = alignment
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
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

    func tableView(_ tableView: NSTableView, shouldTypeSelectFor event: NSEvent, withCurrentSearch search: String?) -> Bool {
        lastTyped = event.timestamp
        return true
    }

    func tableView(_ tableView: NSTableView, nextTypeSelectMatchFromRow start: Int, toRow end: Int, for text: String) -> Int {
        guard !items.isEmpty else { return -1 }
        var row = start
        repeat {
            if items.indices.contains(row), Pinyin.hasPrefix(items[row].name, text) { return row }
            row = (row + 1) % items.count
        } while row != end
        return -1
    }

    private func isTypingName(at time: TimeInterval) -> Bool { time - lastTyped < 0.8 }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key.flatMap(SortKey.init) else { return }
        sortOrder = SortOrder(key: key, ascending: descriptor.ascending)
        updateSortIndicator()
        cancelRename()
        let names = Set(selectedItems.map(\.name))
        items = DirectoryLister.sorted(items, by: sortOrder)
        reload(selecting: names, scroll: false)
        resumeRow = nil
        onSort()
    }

    private func updateSortIndicator() {
        for column in table.tableColumns {
            let isSorted = column.identifier.rawValue == sortOrder.key.rawValue
            (column.headerCell as? QuietHeaderCell)?.sortAscending = isSorted ? sortOrder.ascending : nil
        }
        table.headerView?.needsDisplay = true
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
