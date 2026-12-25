import AppKit
import QuickFilesCore

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Section { case favorite, recent, volume }
    private enum Row {
        case header(String)
        case folder(URL, Section)
    }

    var onOpen: (URL, _ inNewTab: Bool) -> Void = { _, _ in }

    var onDrop: (_ sources: [URL], _ target: URL, TransferKind) -> Void = { _, _, _ in }
    private var dropTarget: URL?

    private let table = NSTableView()
    private var rows: [Row] = []
    private var current: URL?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("folder")))
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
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
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        view = scroll

        observe(.default, FolderStore.didChange)
        observe(.default, NSApplication.didBecomeActiveNotification)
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
        let hasDeletedRecent = rows.contains {
            if case .folder(let url, .recent) = $0 { return !FileSystem.isDirectory(url) }
            return false
        }
        if hasDeletedRecent { return reload() }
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
        // The first click reorders the recents, so the second of a double-click would open another folder.
        let isRepeat = NSApp.currentEvent.map { $0.type == .leftMouseUp && $0.clickCount > 1 } ?? false
        if !isRepeat { onOpen(url, NSEvent.modifierFlags.contains(.command)) }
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
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .tertiaryLabelColor
            return label
        case .folder(let url, let section):
            let cell = IconCellView.make(in: tableView, iconSize: 18)
            cell.imageView?.image = NSImage(systemSymbolName: section == .volume ? "internaldrive" : url.sidebarSymbol,
                                            accessibilityDescription: nil)
            cell.imageView?.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            cell.imageView?.contentTintColor = .controlAccentColor
            cell.textField?.stringValue = url.displayName
            cell.toolTip = url.path + (favoriteShortcut(row).map { "（\($0)）" } ?? "")
            return cell
        }
    }

    /// The keys that open the favorite in `row`.
    private func favoriteShortcut(_ row: Int) -> String? {
        guard let (url, section) = folder(at: row), section == .favorite,
              let index = AppDelegate.folders.favorites.firstIndex(where: { $0.path == url.path }), index < 9 else { return nil }
        return "⌥⌘\(index + 1)"
    }

    // MARK: Dropping: files on a folder go into it, folders anywhere else become favorites

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        dropTarget = nil
        if operation == .on, let (url, _) = folder(at: row) {
            guard let kind = FileDrop.kind(of: info, into: url) else { return [] }
            dropTarget = url
            return kind.dragOperation
        }
        guard FileClipboard.urls(on: info.draggingPasteboard).contains(where: FileSystem.isDirectory) else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .link
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        if row >= 0 {
            // The rows may have changed since the drop was validated.
            guard let url = folder(at: row)?.url, url == dropTarget, let kind = FileDrop.kind(of: info, into: url) else { return false }
            let sources = FileClipboard.urls(on: info.draggingPasteboard)
            DispatchQueue.main.async { [self] in onDrop(sources, url, kind) }
            return true
        }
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
