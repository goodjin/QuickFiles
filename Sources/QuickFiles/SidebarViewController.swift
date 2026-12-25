import AppKit
import QuickFilesCore

final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private enum Section: Hashable { case favorite, recent, volume }

    private final class Node {
        enum Kind {
            case header(String, Section)
            case folder(URL, Section, isRoot: Bool)
        }

        let kind: Kind
        /// `nil` means this folder's children have not been loaded yet.
        var children: [Node]?
        var isLoading = false
        var loadGeneration = 0

        init(_ kind: Kind) { self.kind = kind }

        var url: URL? {
            if case .folder(let url, _, _) = kind { return url }
            return nil
        }

        var section: Section {
            switch kind {
            case .header(_, let section), .folder(_, let section, _): return section
            }
        }

        var isHeader: Bool {
            if case .header = kind { return true }
            return false
        }

        var isRootFolder: Bool {
            if case .folder(_, _, let isRoot) = kind { return isRoot }
            return false
        }

        var canExpand: Bool {
            switch kind {
            case .header: return true
            case .folder(_, let section, _):
                guard section != .recent else { return false }
                return children.map { !$0.isEmpty } ?? true
            }
        }
    }

    var onOpen: (URL, _ inNewTab: Bool) -> Void = { _, _ in }
    var onDrop: (_ sources: [URL], _ target: URL, TransferKind) -> Void = { _, _, _ in }
    var onNewFolder: (URL) -> Void = { _ in }
    var onTrash: (URL) -> Void = { _ in }

    var showHidden = false {
        didSet { if showHidden != oldValue, isViewLoaded { refreshExpanded() } }
    }

    private var dropTarget: URL?
    private let outline = NSOutlineView()
    private let favoriteHeader = Node(.header("收藏", .favorite))
    private let recentHeader = Node(.header("最近访问", .recent))
    private let volumeHeader = Node(.header("位置", .volume))
    private var sections: [Node] = []
    private var collapsedHeaders: Set<Section> = []
    private var current: URL?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let queue = DispatchQueue(label: "QuickFiles.sidebar", qos: .userInitiated)

    override func loadView() {
        let column = NSTableColumn(identifier: .init("folder"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.refusesFirstResponder = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        outline.setDraggingSourceOperationMask([.copy, .link], forLocal: false)
        outline.setAccessibilityLabel("边栏")
        outline.menu = NSMenu()
        outline.menu?.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        view = scroll

        observe(.default, FolderStore.didChange)
        observe(.default, NSApplication.didBecomeActiveNotification) { [weak self] in
            self?.reload()
            self?.refreshExpanded()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observe(workspace, name)
        }
        reload()
    }

    deinit { observers.forEach { $0.removeObserver($1) } }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, action: (() -> Void)? = nil) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let action { action() } else { self?.reload() }
        }))
    }

    func highlight(_ folder: URL) {
        current = folder
        let hasDeletedRecent = (recentHeader.children ?? []).contains {
            $0.url.map { !FileSystem.isDirectory($0) } ?? false
        }
        if hasDeletedRecent { return reload() }
        var match: Int?
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? Node,
                  let url = node.url, node.section != .recent,
                  url.path == folder.path else { continue }
            match = row
            if node.section == .favorite { break }
        }
        outline.selectRowIndexes(match.map { [$0] } ?? [], byExtendingSelection: false)
    }

    /// Reloads the subfolders of every currently expanded tree node.
    func refreshExpanded() {
        for header in sections {
            refreshExpanded(in: header)
        }
    }

    /// Expands any visible node matching `folder` and refreshes its subfolders.
    func expand(_ folder: URL) {
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? Node,
                  let url = node.url, node.section != .recent,
                  url.path == folder.path else { continue }
            if !outline.isItemExpanded(node) {
                node.children = nil
                outline.reloadItem(node, reloadChildren: false)
                outline.expandItem(node)
            } else {
                loadChildren(for: node)
            }
        }
    }

    private func refreshExpanded(in parent: Node) {
        guard let children = parent.children else { return }
        for child in children where child.section != .recent {
            if outline.isItemExpanded(child) {
                loadChildren(for: child)
                refreshExpanded(in: child)
            } else if child.children != nil {
                child.children = nil
                outline.reloadItem(child, reloadChildren: false)
            }
        }
    }

    private func reload() {
        let store = AppDelegate.folders
        favoriteHeader.children = reuseNodes(in: favoriteHeader, urls: store.favorites, section: .favorite)
        let recents = Array(store.recents.filter { !store.isFavorite($0) }.prefix(6))
        recentHeader.children = reuseNodes(in: recentHeader, urls: recents, section: .recent)
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        volumeHeader.children = reuseNodes(in: volumeHeader, urls: volumes, section: .volume)

        sections = [favoriteHeader] + (recents.isEmpty ? [] : [recentHeader]) + [volumeHeader]
        outline.reloadData()
        for header in sections where !collapsedHeaders.contains(header.section) {
            outline.expandItem(header)
        }
        if let current { highlight(current) }
    }

    private func reuseNodes(in header: Node, urls: [URL], section: Section) -> [Node] {
        let existing = Dictionary(
            (header.children ?? []).compactMap { node in node.url.map { ($0.path, node) } },
            uniquingKeysWith: { first, _ in first }
        )
        return urls.map { existing[$0.path] ?? Node(.folder($0, section, isRoot: true)) }
    }

    private func loadChildren(for node: Node) {
        guard let url = node.url, node.section != .recent else { return }
        node.loadGeneration += 1
        let generation = node.loadGeneration
        let section = node.section
        let showHidden = self.showHidden
        node.isLoading = true

        queue.async {
            let folders = Self.childFolders(of: url, showHidden: showHidden)
            DispatchQueue.main.async { [weak self, weak node] in
                guard let self, let node, node.loadGeneration == generation else { return }
                node.isLoading = false
                let existing = Dictionary(
                    (node.children ?? []).compactMap { child in child.url.map { ($0.path, child) } },
                    uniquingKeysWith: { first, _ in first }
                )
                node.children = folders.map { existing[$0.path] ?? Node(.folder($0, section, isRoot: false)) }
                self.outline.reloadItem(node, reloadChildren: true)
                if let current = self.current { self.highlight(current) }
            }
        }
    }

    static func childFolders(of url: URL, showHidden: Bool) -> [URL] {
        let items = (try? DirectoryLister.items(in: url, showHidden: showHidden)) ?? []
        let folders = items.filter(\.isFolder)
        return DirectoryLister.sorted(folders, by: SortOrder(key: .name, ascending: true)).map(\.url)
    }

    @objc private func clicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? Node, let url = node.url else { return }
        // The first click reorders the recents, so the second of a double-click would open another folder.
        let isRepeat = NSApp.currentEvent.map { $0.type == .leftMouseUp && $0.clickCount > 1 } ?? false
        if !isRepeat { onOpen(url, NSEvent.modifierFlags.contains(.command)) }
        if let current { highlight(current) }
    }

    // MARK: Outline data source & delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return sections.count }
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return sections[index] }
        return node.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Node)?.canExpand ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? Node)?.isHeader ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Node)?.url != nil
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node else { return }
        if node.isHeader {
            collapsedHeaders.remove(node.section)
        } else if node.children == nil && !node.isLoading {
            loadChildren(for: node)
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.isHeader else { return }
        collapsedHeaders.insert(node.section)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        switch node.kind {
        case .header(let title, _):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .tertiaryLabelColor
            return label
        case .folder(let url, let section, let isRoot):
            let cell = IconCellView.make(in: outlineView, iconSize: 18)
            let symbol = isRoot ? (section == .volume ? "internaldrive" : url.sidebarSymbol) : "folder"
            cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            cell.imageView?.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            cell.imageView?.contentTintColor = .controlAccentColor
            cell.textField?.stringValue = url.displayName
            cell.toolTip = url.path + (favoriteShortcut(for: node).map { "（\($0)）" } ?? "")
            return cell
        }
    }

    /// The keys that open the favorite in `node`.
    private func favoriteShortcut(for node: Node) -> String? {
        guard node.isRootFolder, node.section == .favorite, let url = node.url,
              let index = AppDelegate.folders.favorites.firstIndex(where: { $0.path == url.path }), index < 9 else { return nil }
        return "⌥⌘\(index + 1)"
    }

    // MARK: Dragging and dropping

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? Node, let url = node.url, url.path != "/" else { return nil }
        return url as NSURL
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        dropTarget = nil
        if index == NSOutlineViewDropOnItemIndex, let node = item as? Node, let url = node.url {
            guard let kind = FileDrop.kind(of: info, into: url) else { return [] }
            dropTarget = url
            return kind.dragOperation
        }
        guard FileClipboard.urls(on: info.draggingPasteboard).contains(where: FileSystem.isDirectory) else { return [] }
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .link
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        if index == NSOutlineViewDropOnItemIndex, let node = item as? Node, let url = node.url {
            // The tree may have changed since the drop was validated.
            guard url == dropTarget, let kind = FileDrop.kind(of: info, into: url) else { return false }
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
        guard let node = outline.item(atRow: outline.clickedRow) as? Node, let url = node.url else { return }
        menu.add("在新标签页中打开", #selector(openInNewTab(_:)))
        menu.add("新建文件夹", #selector(newFolder(_:)))
        menu.addItem(.separator())
        if AppDelegate.folders.isFavorite(url) {
            menu.add("取消收藏", #selector(removeFavorite(_:)))
        } else {
            menu.add("添加到收藏", #selector(addFavorite(_:)))
        }
        menu.add("拷贝路径", #selector(copyPath(_:)))
        menu.add("在访达中显示", #selector(revealInFinder(_:)))
        if node.section == .volume && node.isRootFolder {
            let values = try? url.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsInternalKey])
            if values?.volumeIsEjectable == true || values?.volumeIsInternal != true, url.path != "/" {
                menu.addItem(.separator())
                menu.add("推出“\(url.displayName)”", #selector(eject(_:)))
            }
        } else if !node.isRootFolder && url.path != "/" {
            menu.addItem(.separator())
            menu.add("移到废纸篓", #selector(moveToTrash(_:)))
        }
        for item in menu.items {
            item.target = self
            item.representedObject = url
        }
    }

    @objc private func openInNewTab(_ item: NSMenuItem) { withFolder(item) { onOpen($0, true) } }
    @objc private func newFolder(_ item: NSMenuItem) { withFolder(item, onNewFolder) }
    @objc private func removeFavorite(_ item: NSMenuItem) { withFolder(item, AppDelegate.folders.removeFavorite) }
    @objc private func addFavorite(_ item: NSMenuItem) { withFolder(item, AppDelegate.folders.addFavorite) }
    @objc private func moveToTrash(_ item: NSMenuItem) { withFolder(item, onTrash) }

    @objc private func copyPath(_ item: NSMenuItem) {
        withFolder(item) { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
            NotificationCenter.default.post(name: FileClipboard.didChange, object: nil)
        }
    }

    @objc private func revealInFinder(_ item: NSMenuItem) {
        withFolder(item) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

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
