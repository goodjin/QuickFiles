import AppKit
import QuickFilesCore

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Section { case favorite, recent, volume }
    private enum Row {
        case header(String)
        case folder(URL, Section)
    }

    var onOpen: (URL, _ inNewTab: Bool) -> Void = { _, _ in }

    private let table = NSTableView()
    private var rows: [Row] = []
    private var current: URL?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("folder")))
        table.headerView = nil
        table.style = .plain
        table.rowSizeStyle = .custom
        table.rowHeight = Theme.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = Theme.sidebar
        table.floatsGroupRows = false
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.registerForDraggedTypes([.fileURL])
        table.setAccessibilityLabel("边栏")
        table.menu = NSMenu()
        table.menu?.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.backgroundColor = Theme.sidebar
        scroll.automaticallyAdjustsContentInsets = false
        // The window buttons float over the top of the list.
        scroll.contentInsets.top = Theme.barHeight
        let cover = FillView(Theme.sidebar)
        let container = NSView()
        for child in [scroll, cover] {
            child.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: container.topAnchor),
                child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
        }
        scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor).isActive = true
        cover.heightAnchor.constraint(equalToConstant: Theme.barHeight).isActive = true
        view = container

        observe(.default, FolderStore.didChange)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observe(workspace, name)
        }
        reload()
    }

    deinit { observers.forEach { $0.removeObserver($1) } }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }))
    }

    func highlight(_ folder: URL) {
        current = folder
        let index = rows.firstIndex {
            if case .folder(let url, let section) = $0 { return section != .recent && url.path == folder.path }
            return false
        }
        table.selectRowIndexes(index.map { [$0] } ?? [], byExtendingSelection: false)
    }

    private func reload() {
        let store = AppDelegate.folders
        rows = [.header("收藏")] + store.favorites.map { .folder($0, .favorite) }
        let recents = store.recents.filter { !store.isFavorite($0) }.prefix(6)
        if !recents.isEmpty { rows += [.header("最近访问")] + recents.map { .folder($0, .recent) } }
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        rows += [.header("位置")] + volumes.map { .folder($0, .volume) }
        table.reloadData()
        if let current { highlight(current) }
    }

    private func folder(at row: Int) -> (url: URL, section: Section)? {
        guard rows.indices.contains(row), case .folder(let url, let section) = rows[row] else { return nil }
        return (url, section)
    }

    @objc private func clicked() {
        guard let (url, _) = folder(at: table.clickedRow) else { return }
        onOpen(url, NSEvent.modifierFlags.contains(.command))
        if let current { highlight(current) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { folder(at: row) == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { folder(at: row) != nil }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let label = NSTextField(labelWithString: title)
            label.font = Theme.strongLabel
            label.textColor = Theme.dim
            label.translatesAutoresizingMaskIntoConstraints = false
            let cell = NSTableCellView()
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Theme.inset),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -3),
            ])
            return cell
        case .folder(let url, let section):
            let cell = IconCellView.make(in: tableView)
            cell.imageView?.image = symbol(for: url, section)
            cell.imageView?.contentTintColor = section == .recent ? Theme.dim : Theme.accent
            cell.textField?.font = .systemFont(ofSize: 12)
            cell.textField?.textColor = Theme.text
            cell.textField?.stringValue = url.displayName
            cell.toolTip = url.path
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ThemedRowView.make(in: tableView)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        folder(at: row) == nil ? (row == 0 ? 20 : 28) : Theme.rowHeight
    }

    private static let symbols: [String: NSImage] = {
        let manager = FileManager.default
        var symbols = [
            manager.homeDirectoryForCurrentUser.path: Theme.symbol("house.fill"),
            "/Applications": Theme.symbol("square.grid.2x2.fill"),
        ]
        for (directory, name) in [
            (.desktopDirectory, "menubar.dock.rectangle"), (.documentDirectory, "doc.fill"), (.downloadsDirectory, "arrow.down.circle.fill"),
        ] as [(FileManager.SearchPathDirectory, String)] {
            if let url = manager.urls(for: directory, in: .userDomainMask).first { symbols[url.path] = Theme.symbol(name) }
        }
        return symbols
    }()
    private static let volumeSymbol = Theme.symbol("internaldrive.fill")

    private func symbol(for url: URL, _ section: Section) -> NSImage {
        section == .volume ? Self.volumeSymbol : Self.symbols[url.path] ?? FileCategory.folder.image
    }

    // MARK: Adding favorites by dropping folders

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard FileClipboard.urls(on: info.draggingPasteboard).contains(where: FileSystem.isDirectory) else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .link
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        FileClipboard.urls(on: info.draggingPasteboard)
            .filter(FileSystem.isDirectory)
            .forEach(AppDelegate.folders.addFavorite)
        return true
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let (url, section) = folder(at: table.clickedRow) else { return }
        menu.add("在新标签页中打开", #selector(openInNewTab(_:)))
        switch section {
        case .favorite:
            menu.add("取消收藏", #selector(removeFavorite(_:)))
        case .recent:
            menu.add("添加到收藏", #selector(addFavorite(_:)))
        case .volume:
            let values = try? url.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsInternalKey])
            if values?.volumeIsEjectable == true || values?.volumeIsInternal != true, url.path != "/" {
                menu.add("推出“\(url.displayName)”", #selector(eject(_:)))
            }
        }
        for item in menu.items {
            item.target = self
            item.representedObject = url
        }
    }

    @objc private func openInNewTab(_ item: NSMenuItem) { withFolder(item) { onOpen($0, true) } }
    @objc private func removeFavorite(_ item: NSMenuItem) { withFolder(item, AppDelegate.folders.removeFavorite) }
    @objc private func addFavorite(_ item: NSMenuItem) { withFolder(item, AppDelegate.folders.addFavorite) }

    @objc private func eject(_ item: NSMenuItem) {
        withFolder(item) { url in
            let window = view.window
            FileManager.default.unmountVolume(at: url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { error in
                guard let error else { return }
                DispatchQueue.main.async {
                    OperationRunner.shared.showAlert("无法推出“\(url.displayName)”。", error.localizedDescription, in: window)
                }
            }
        }
    }

    private func withFolder(_ item: NSMenuItem, _ body: (URL) -> Void) {
        if let url = item.representedObject as? URL { body(url) }
    }
}
